import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

import org.apache.maven.repository.internal.MavenRepositorySystemUtils;
import org.eclipse.aether.DefaultRepositorySystemSession;
import org.eclipse.aether.RepositorySystem;
import org.eclipse.aether.artifact.Artifact;
import org.eclipse.aether.artifact.DefaultArtifact;
import org.eclipse.aether.connector.basic.BasicRepositoryConnectorFactory;
import org.eclipse.aether.deployment.DeployRequest;
import org.eclipse.aether.repository.LocalRepository;
import org.eclipse.aether.repository.RemoteRepository;
import org.eclipse.aether.resolution.ArtifactRequest;
import org.eclipse.aether.resolution.ArtifactResolutionException;
import org.eclipse.aether.resolution.ArtifactResult;
import org.eclipse.aether.spi.connector.RepositoryConnectorFactory;
import org.eclipse.aether.spi.connector.transport.TransporterFactory;
import org.eclipse.aether.transport.file.FileTransporterFactory;
import org.eclipse.aether.transport.http.HttpTransporterFactory;
import org.eclipse.aether.util.repository.AuthenticationBuilder;

final class Publish {
    private static final String REPOSITORY_ID = "library-ci";

    record Entry(Artifact artifact, String sha256) {}

    public static void main(String[] args) throws Exception {
        if (args.length != 3) {
            throw new IllegalArgumentException("Usage: Publish.java <staging> <manifest.tsv> <repository>");
        }
        var url = URI.create(args[2]);
        var remote = new RemoteRepository.Builder(REPOSITORY_ID, "default", args[2]);
        if (!"file".equals(url.getScheme())) {
            validateGitLabRepository(url);
            remote.setAuthentication(new AuthenticationBuilder()
                    .addUsername(requiredEnv("GITLAB_MAVEN_USERNAME"))
                    .addPassword(requiredEnv("GITLAB_MAVEN_TOKEN"))
                    .build());
        }
        var repository = remote.build();
        var locator = MavenRepositorySystemUtils.newServiceLocator();
        locator.addService(RepositoryConnectorFactory.class, BasicRepositoryConnectorFactory.class);
        locator.addService(TransporterFactory.class, FileTransporterFactory.class);
        locator.addService(TransporterFactory.class, HttpTransporterFactory.class);
        var system = locator.getService(RepositorySystem.class);
        var publications = readEntries(Path.of(args[0]), Path.of(args[1]));
        var preflight = session(system);
        var pending = new ArrayList<List<Entry>>();
        for (var entries : publications.values()) {
            if (entries.getFirst().artifact().isSnapshot() || !alreadyPublished(system, preflight, repository, entries)) {
                pending.add(entries);
            }
        }
        for (var entries : pending) {
            var deploy = new DeployRequest().setRepository(repository);
            entries.forEach(entry -> deploy.addArtifact(entry.artifact()));
            String coordinate = entries.getFirst().artifact().getGroupId() + ":"
                    + entries.getFirst().artifact().getArtifactId() + ":" + entries.getFirst().artifact().getVersion();
            try {
                system.deploy(session(system), deploy);
                if (!alreadyPublished(system, session(system), repository, entries)) {
                    throw new IOException("Published artifacts cannot be resolved");
                }
                System.out.println("Verified publication " + coordinate);
            } catch (Exception failure) {
                throw new IOException("Publication may be partial for " + coordinate, failure);
            }
        }
    }

    private static void validateGitLabRepository(URI url) {
        var base = URI.create(System.getenv().getOrDefault("GITLAB_MAVEN_BASE_URL", "https://gitlab.com"));
        if (!isHttpsEndpoint(base) || !(base.getRawPath().isEmpty() || "/".equals(base.getRawPath()))) {
            throw new IllegalArgumentException("GITLAB_MAVEN_BASE_URL must be an HTTPS origin");
        }
        if (!isHttpsEndpoint(url) || !base.getHost().equalsIgnoreCase(url.getHost())
                || base.getPort() != url.getPort()
                || !url.getRawPath().matches("/api/v4/projects/[1-9][0-9]*/packages/maven")) {
            throw new IllegalArgumentException("Expected the configured GitLab project Maven endpoint");
        }
    }

    private static boolean isHttpsEndpoint(URI url) {
        return "https".equals(url.getScheme()) && url.getHost() != null
                && url.getRawUserInfo() == null && url.getRawQuery() == null && url.getRawFragment() == null;
    }

    private static Map<String, List<Entry>> readEntries(Path staging, Path manifest) throws Exception {
        var root = staging.toRealPath();
        var result = new LinkedHashMap<String, List<Entry>>();
        var seen = new java.util.HashSet<String>();
        for (var line : Files.readAllLines(manifest)) {
            String[] fields = line.split("\t", -1);
            if (fields.length != 7 || !fields[0].equals("com.ardent") ||
                    !fields[1].matches("[a-z0-9][a-z0-9._-]*") ||
                    !fields[2].matches("[0-9][A-Za-z0-9._-]*") ||
                    !fields[3].matches("[A-Za-z0-9._-]*") ||
                    !Set.of("pom", "jar", "module").contains(fields[4])) {
                throw new IllegalArgumentException("Invalid publication manifest entry");
            }
            var artifact = new DefaultArtifact(fields[0], fields[1], fields[3], fields[4], fields[2]);
            var path = root.resolve(fields[5]).toRealPath();
            var directory = root.resolve("com/ardent").resolve(fields[1]).resolve(fields[2]);
            if (!path.getParent().equals(directory) || !hash(path).equals(fields[6])
                    || !seen.add(artifact.toString())) {
                throw new IOException("Invalid staged file for " + artifact);
            }
            String key = fields[0] + ":" + fields[1] + ":" + fields[2];
            result.computeIfAbsent(key, ignored -> new ArrayList<>())
                    .add(new Entry(artifact.setFile(path.toFile()), fields[6]));
        }
        if (result.isEmpty()) {
            throw new IllegalArgumentException("No artifacts to publish");
        }
        return result;
    }

    private static DefaultRepositorySystemSession session(RepositorySystem system) throws IOException {
        var session = MavenRepositorySystemUtils.newSession();
        // GitLab may return 404 for private packages when a request arrives without credentials.
        session.setConfigProperty("aether.connector.http.preemptiveAuth." + REPOSITORY_ID, true);
        var local = new LocalRepository(Files.createTempDirectory("library-ci-maven-").toFile());
        session.setLocalRepositoryManager(system.newLocalRepositoryManager(session, local));
        return session;
    }

    private static boolean alreadyPublished(RepositorySystem system, DefaultRepositorySystemSession session,
                                            RemoteRepository repository, List<Entry> entries) throws Exception {
        int found = 0;
        for (var entry : entries) {
            var request = new ArtifactRequest(entry.artifact().setFile(null), List.of(repository), null);
            Artifact downloaded;
            try {
                downloaded = system.resolveArtifact(session, request).getArtifact();
            } catch (ArtifactResolutionException failure) {
                if (failure.getResults().isEmpty() || !failure.getResults().stream().allMatch(ArtifactResult::isMissing)) {
                    throw failure;
                }
                continue;
            }
            if (!hash(downloaded.getFile().toPath()).equals(entry.sha256())) {
                throw new IOException("Registry checksum differs for " + downloaded);
            }
            found++;
        }
        if (found > 0 && found != entries.size()) {
            throw new IOException("Some files already exist for " + entries.getFirst().artifact());
        }
        return found == entries.size();
    }

    private static String hash(Path path) throws Exception {
        var digest = MessageDigest.getInstance("SHA-256");
        try (InputStream input = Files.newInputStream(path);
             var checked = new java.security.DigestInputStream(input, digest)) {
            checked.transferTo(java.io.OutputStream.nullOutputStream());
        }
        return HexFormat.of().formatHex(digest.digest());
    }

    private static String requiredEnv(String name) {
        String value = System.getenv(name);
        if (value == null || value.isBlank()) {
            throw new IllegalArgumentException("Missing " + name);
        }
        return value;
    }
}

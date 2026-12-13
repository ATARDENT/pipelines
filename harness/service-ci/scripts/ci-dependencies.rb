#!/usr/bin/env ruby
require "fileutils"
require "json"
require "open3"
require "pathname"
require "shellwords"
require "yaml"

ENV_NAME = /\A[A-Za-z_][A-Za-z0-9_]*\z/
SERVICE_NAME = /\A[a-z][a-z0-9-]{0,62}\z/
$stdout.sync = true

SERVICE_HOST = /\{\{([a-z][a-z0-9-]*)\.host\}\}/

def docker(*arguments)
  output, error, status = Open3.capture3("docker", *arguments)
  raise "docker #{arguments.first} failed: #{error.strip}" unless status.success?
  output.strip
end

def mapping(value, description)
  return value if value.is_a?(Hash)
  raise "#{description} must be a mapping."
end

def environment(value, description)
  mapping(value, description).each do |name, entry|
    unless name.is_a?(String) && ENV_NAME.match?(name) && entry.is_a?(String) && !entry.include?("\0")
      raise "#{description} must contain environment variable names and string values."
    end
  end
end

def command(value, description)
  unless value.is_a?(Array) && !value.empty? && value.all? { |entry| entry.is_a?(String) && !entry.empty? }
    raise "#{description} must be a nonempty list of strings."
  end
  value
end

def services_from(config)
  mapping(config.fetch("services", {}), "services").each do |name, service|
    raise "Invalid CI service name: #{name.inspect}." unless name.is_a?(String) && SERVICE_NAME.match?(name)
    mapping(service, "Service #{name}")
    unknown = service.keys - %w[image environment command healthcheck]
    raise "Unsupported fields for service #{name}: #{unknown.join(', ')}." unless unknown.empty?
    image = service["image"]
    unless image.is_a?(String) && image.match?(/\A[[:alnum:]][[:alnum:]_.\/:@-]*\z/)
      raise "Service #{name} requires a Docker image reference."
    end
    environment(service.fetch("environment", {}), "Service #{name} environment")
    %w[command healthcheck].each do |key|
      command(service[key], "Service #{name} #{key}") if service.key?(key)
    end
  end
end

def stage_network(stage_id)
  ids = docker("ps", "--all", "--quiet", "--filter", "label=harness-to-cleanup=#{stage_id}").split
  raise "Could not find a Docker container for this Harness stage." if ids.empty?

  containers = JSON.parse(docker("inspect", "--type", "container", *ids))
  networks = containers.flat_map { |container| container.fetch("NetworkSettings").fetch("Networks").keys }.uniq
  return networks.first if networks.one?
  expected = stage_id.tr("-", "_")
  return expected if networks.include?(expected)

  raise "Could not identify a single Docker network for this Harness stage."
end

def start_service(stage_id, network, name, service)
  arguments = [
    "--detach", "--rm", "--name", "service-ci-#{stage_id}-#{name}",
    "--network", network, "--network-alias", name,
    "--label", "harness-to-cleanup=#{stage_id}"
  ]
  service.fetch("environment", {}).each { |key, value| arguments.concat(["--env", "#{key}=#{value}"]) }
  if service.key?("healthcheck")
    arguments.concat([
      "--health-cmd", Shellwords.join(service.fetch("healthcheck")),
      "--health-interval", "2s", "--health-timeout", "4s", "--health-retries", "30"
    ])
  end
  docker("run", *arguments, "--", service.fetch("image"), *service.fetch("command", []))
end

def follow_service_logs(id, path)
  File.open(path, "w", 0o600) do |log|
    pid = Process.spawn("docker", "logs", "--follow", "--timestamps", id,
                        in: File::NULL, out: log, err: log, pgroup: true)
    Process.detach(pid)
  end
end

def wait_for_services(containers, network)
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 120
  pending = containers.dup
  addresses = {}
  until pending.empty?
    pending.delete_if do |name, id|
      container = JSON.parse(docker("inspect", "--type", "container", id)).first
      state = container.fetch("State")
      health = state.fetch("Health", {}).fetch("Status", nil)
      unless state.fetch("Running") && health != "unhealthy"
        raise "CI service #{name} stopped or failed its health check."
      end
      next false if health == "starting"

      address = container.fetch("NetworkSettings").fetch("Networks").fetch(network).fetch("IPAddress")
      raise "CI service #{name} has no IPv4 address on the Harness network." if address.empty?
      addresses[name] = address
      puts "CI service #{name} is ready."
      true
    end
    break if pending.empty?
    if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      raise "Timed out waiting for CI services: #{pending.keys.join(', ')}."
    end
    sleep 2
  end
  addresses
end

workspace = Pathname.new(ARGV.fetch(0)).expand_path
manifest = workspace.join("source", "manifest.yaml")
exit 0 unless manifest.file?

containers = {}
log_directory = workspace.join("reports", "test-dependencies")
begin
  config = mapping(YAML.safe_load(manifest.read) || {}, manifest.to_s)
  unknown = config.keys - %w[services testEnvironment]
  raise "Unsupported fields in CI manifest: #{unknown.join(', ')}." unless unknown.empty?
  services = services_from(config)
  test_environment = environment(config.fetch("testEnvironment", {}), "testEnvironment")
  test_environment.each_value do |value|
    value.scan(SERVICE_HOST).flatten.each do |name|
      raise "testEnvironment references an unknown CI service: #{name}." unless services.key?(name)
    end
  end

  addresses = {}
  unless services.empty?
    stage_id = workspace.parent.basename.to_s
    network = stage_network(stage_id)
    FileUtils.mkdir_p(log_directory)
    services.each do |name, service|
      puts "Starting CI service #{name}."
      containers[name] = start_service(stage_id, network, name, service)
      follow_service_logs(containers.fetch(name), log_directory.join("#{name}.log"))
    end
    addresses = wait_for_services(containers, network)
  end

  File.open(workspace.join("test-dependencies.env"), "w", 0o600) do |file|
    test_environment.each do |key, value|
      expanded = value.gsub(SERVICE_HOST) { addresses.fetch(Regexp.last_match(1)) }
      file.puts "export #{key}=#{Shellwords.escape(expanded)}"
    end
  end
rescue StandardError, Interrupt => error
  unless containers.empty?
    containers.each_key do |name|
      path = log_directory.join("#{name}.log")
      next unless path.file?

      warn "Last Docker logs for CI service #{name}:"
      system("tail", "-n", "50", path.to_s, out: $stderr)
    end
    _output, cleanup_error, status = Open3.capture3("docker", "rm", "--force", "--volumes", *containers.values)
    warn cleanup_error.strip unless status.success?
  end
  abort "CI dependencies: #{error.message}"
end

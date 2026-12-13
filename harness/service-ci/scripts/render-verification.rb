#!/usr/bin/env ruby
require "base64"
require "json"
require "pathname"
require "yaml"

source = Pathname.new(ARGV.fetch(0)).expand_path
pipeline = YAML.safe_load(File.read(File.expand_path("../verify-pipeline.yaml", __dir__)), aliases: true).fetch("pipeline")
manifest = source.join("manifest.yaml")
config = manifest.file? ? YAML.safe_load(manifest.read) : nil
abort "CI manifest must be a mapping." unless config.nil? || config.is_a?(Hash)
services = (config || {}).fetch("services", {})
abort "CI manifest services must be a mapping." unless services.is_a?(Hash)
services.each_key do |name|
  unless name.is_a?(String) && /\A[a-z][a-z0-9-]{0,62}\z/.match?(name)
    abort "Invalid CI service name: #{name.inspect}."
  end
end

pipeline.fetch("variables").each do |variable|
  name = variable.fetch("name")
  value = ENV.fetch(name) do
    default = variable.fetch("value")
    abort "Missing Service CI input: #{name}." if default.empty?
    default
  end
  if value.include?("<" + "+") || value.include?("$" + "{{")
    abort "Service CI inputs must resolve to literal values."
  end
  variable["value"] = value
end

service_uuid = ENV.fetch("serviceUuid")
unless /\A[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/.match?(service_uuid)
  abort "Service CI image UUID is missing or invalid."
end
docker_hub_username = ENV.fetch("dockerHubUsername")
unless /\A[a-z0-9][a-z0-9_-]*\z/.match?(docker_hub_username)
  abort "Docker Hub username is missing or invalid."
end

workspace, verify_entry, package_entry = pipeline.fetch("stages")
commit = ENV.fetch("SERVICE_COMMIT")
workspace.fetch("stage").dig("spec", "execution", "steps").first.fetch("step")
         .fetch("spec").fetch("envVariables")["SERVICE_COMMIT"] = commit

verify = verify_entry.fetch("stage")
package = package_entry.fetch("stage")
verification_steps = verify.dig("spec", "execution", "steps")
package_steps = package.dig("spec", "execution", "steps")
package_jvm_steps = package_steps.find { |entry| entry.dig("stepGroup", "identifier") == "PackageJvm" }
                           .fetch("stepGroup").fetch("steps")
publish = package_jvm_steps.find { |entry| entry.dig("step", "identifier") == "PublishJvmImage" }.fetch("step")
publish.fetch("spec").fetch("envVariables")["SERVICE_UUID"] = service_uuid
publish.fetch("spec").fetch("envVariables")["DOCKERHUB_USERNAME"] = docker_hub_username
register = package_jvm_steps.find { |entry| entry.dig("step", "identifier") == "RegisterServiceImage" }.fetch("step")
register.fetch("spec").fetch("envVariables")["SERVICE_UUID"] = service_uuid
trivy_cache_script = File.read(File.expand_path("trivy-cache.sh", __dir__))
[[verification_steps, ["RestoreTrivyCache", "SaveTrivyCache"]],
 [package_jvm_steps, ["RestoreTrivyCache", "SaveTrivyCache"]]].each do |steps, identifiers|
  identifiers.each do |identifier|
    step = steps.find { |entry| entry.dig("step", "identifier") == identifier }.fetch("step")
    step.fetch("spec")["command"] = trivy_cache_script
  end
end
[verification_steps, package_steps].each do |steps|
  ["PrepareServiceCheckout", "CheckServiceCommit"].each do |identifier|
    step = steps.find { |entry| entry.dig("step", "identifier") == identifier }.fetch("step")
    step.fetch("spec").fetch("envVariables")["EXPECTED_SERVICE_COMMIT"] = commit
  end
end
log_index = verification_steps.index { |entry| entry.dig("step", "identifier") == "FollowTestDependencyLogs" }
log_template = verification_steps.fetch(log_index).fetch("step")
log_steps = services.keys.map do |name|
  spec = log_template.fetch("spec").merge(
    "command" => "set -eu\nexec tail -n +1 -F -- service-ci/reports/test-dependencies/#{name}.log\n"
  )
  { "step" => log_template.merge(
    "name" => "Follow #{name} logs",
    "identifier" => "DependencyLog_#{name.tr('-', '_')}",
    "spec" => spec
  ) }
end
if log_steps.empty?
  verification_steps.delete_at(log_index)
else
  verification_steps[log_index] = { "stepGroup" => {
    "name" => "Dependency logs",
    "identifier" => "DependencyLogs",
    "steps" => log_steps
  } }
end

warn "Generated dependency log steps: #{services.empty? ? 'none' : services.keys.join(', ')}"
# JSON is valid YAML and keeps the encoded stage source compact.
puts Base64.strict_encode64(JSON.generate({ "pipeline" => pipeline }))

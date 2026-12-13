#!/usr/bin/env ruby
require "digest"
require "yaml"

command, file, repo, commit = ARGV
abort "usage: service-index.rb lookup|register FILE REPO COMMIT" unless
  %w[lookup register].include?(command) && file && repo && commit
abort "invalid repository" unless /\A[a-z0-9][a-z0-9._-]*\z/.match?(repo)
abort "invalid commit" unless /\A[0-9a-f]{40,64}\z/.match?(commit)

# UUIDv5 under the URL namespace: the same service commit keeps its tag on retries.
namespace = ["6ba7b8119dad11d180b400c04fd430c8"].pack("H*")
bytes = Digest::SHA1.digest(namespace + "ATARDENT/#{repo}@#{commit}").bytes.first(16)
bytes[6] = (bytes[6] & 0x0f) | 0x50
bytes[8] = (bytes[8] & 0x3f) | 0x80
hex = bytes.pack("C*").unpack1("H*")
uuid = [hex[0, 8], hex[8, 4], hex[12, 4], hex[16, 4], hex[20, 12]].join("-")
key = "#{repo}@#{commit}"

index = if File.file?(file)
  YAML.safe_load(File.read(file), permitted_classes: [], permitted_symbols: [], aliases: false) || {}
else
  {}
end
abort "service index must be a mapping" unless index.is_a?(Hash)
entry = { "deputy" => uuid, "commit" => commit, "repo" => repo }
existing = index[key]
abort "registration conflict for #{key}" if existing && existing != entry

if command == "lookup"
  puts "#{existing ? 'true' : 'false'} #{uuid}"
else
  if existing
    puts "Already registered #{key} as s-#{uuid}"
  else
    index[key] = entry
    File.write(file, YAML.dump(index))
    puts "Registered #{key} as s-#{uuid}"
  end
end

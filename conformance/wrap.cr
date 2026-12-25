# Wraps the components of a file of the Component Model test suite in composed
# components with the same imports and exports. Composing must not change how they
# behave, so the suite has to pass with these too.
#
#     wrap COMMANDS DIRECTORY
#
# Used with `run.cr --transform` of awsm-component-runtime.
require "json"
require "../src/awsm-compose"

commands, directory = ARGV
status = 0
JSON.parse(File.read(commands))["commands"].as_a.each do |command|
  next if !command["filename"]? || command["type"].as_s.in?("assert_malformed", "assert_invalid")
  name = command["filename"].as_s
  bytes = File.open(File.join(File.dirname(commands), name), &.getb_to_end)
  graph = Awsm::Compose::Graph.new.add_component("component", bytes)
  graph.instantiate("component", "component").export_all("component")
  File.write(File.join(directory, name), graph.compose_bytes)
rescue ex
  STDERR.puts "line #{command["line"]}: #{ex.class}: #{ex.message}"
  status = 1
end
exit status

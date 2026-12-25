require "awsm-component-ast"
require "awsm-component-wasm"
require "awsm-component-validator"
require "./awsm/compose/errors"
require "./awsm/compose/graph"
require "./awsm/compose/type_space"
require "./awsm/compose/import_set"
require "./awsm/compose/composer"

# WebAssembly in pure Crystal, made of the shards at https://github.com/awsm-cr.
module Awsm
end

# Combines WebAssembly components into one.
#
# `Awsm::Compose.plug` connects components by the names of their imports and
# exports; `Awsm::Compose::Graph` leaves the connections to the caller.
module Awsm::Compose
  # Version of the `awsm-compose` shard.
  VERSION = "0.1.0"

  # Satisfies the imports of `socket`, and of the plugs used for that, with
  # exports of `plugs`. The result exports what the socket exports and imports
  # what no plug provides. See `Graph#plug`.
  #
  # ```
  # composed = Awsm::Compose.plug(app_bytes, [greeter_bytes, formatter_bytes])
  # ```
  def self.plug(socket : Bytes, plugs : Array(Bytes)) : Bytes
    graph = Graph.new.add_component("socket", socket)
    names = plugs.map_with_index do |plug, i|
      "plug #{i}".tap { |name| graph.add_component(name, plug) }
    end
    graph.plug("socket", names).compose_bytes
  end
end

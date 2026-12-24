require "awsm-component-ast"
require "awsm-component-wasm"
require "awsm-component-validator"
require "./awsm/compose/errors"
require "./awsm/compose/refs"
require "./awsm/compose/graph"
require "./awsm/compose/composer"

# Root namespace for the `awsm` pure-Crystal WebAssembly toolkit.
module Awsm
end

# Pure-Crystal WebAssembly Component Model composer.
#
# `Awsm::Compose` wires multiple WebAssembly components together into a single
# self-contained composed component binary — similar to `wac` and
# `wasm-tools compose`.
#
# ## Features
#
# - **Composition Graph (`Graph`)**: Explicitly register components (from
#   `.wasm` `Bytes` or `ComponentAST::Component`), schedule instantiations with
#   `ExportRef` / `ImportRef` wiring, and re-export selected or all exports.
# - **Auto-Wiring (`plug` / `Graph#auto_wire`)**: Automatically satisfies a
#   "socket" component's imports from matching "plug" component exports,
#   lifting any remaining unsatisfied imports to the composed component.
# - **Validation & Cycle Detection**: Topologically sorts instantiations with
#   explicit cycle paths (`CycleError`), verifies all component/instance/import/export
#   references, and optionally validates the output via `awsm-component-validator`.
#
# ## Quick Start (`plug`)
#
# ```
# require "awsm-compose"
#
# composed_bytes = Awsm::Compose.plug(socket_bytes, [greeter_bytes, formatter_bytes])
# ```
#
# ## Explicit Graph Wiring
#
# ```
# require "awsm-compose"
#
# graph = Awsm::Compose::Graph.new
# graph.add_component("greeter", greeter_bytes)
# graph.add_component("app", app_bytes)
#
# graph.instantiate("greeter", "greeter")
# graph.instantiate("app", "app", {
#   "greet"  => Awsm::Compose::ExportRef.new("greeter", "greet"),
#   "logger" => Awsm::Compose::ImportRef.new("host-logger"),
# })
# graph.export("app", "run")
#
# composed_bytes = graph.compose_bytes
# ```
module Awsm::Compose
  # Semantic version of the `awsm-compose` shard.
  VERSION = "0.1.0"

  # Auto-wires a binary "socket" component against one or more binary "plug"
  # components and returns the composed component as encoded `.wasm` `Bytes`.
  #
  # Unsatisfied imports of the socket (and any transitively used plugs) are
  # matched against compatible exports of the plugs by name; any remaining
  # unsatisfied imports become top-level imports of the composed component.
  # All exports of `socket` are re-exported on the composed component.
  #
  # When `validate` is `true` (default), validates the composed component via
  # `Awsm::Component::Validator` before encoding.
  #
  # ```
  # composed = Awsm::Compose.plug(socket_bytes, [plug_a_bytes, plug_b_bytes])
  # ```
  def self.plug(socket : Bytes, plugs : Array(Bytes), validate : Bool = true) : Bytes
    graph = Graph.new
    graph.add_component("socket", socket)

    plug_names = Array(String).new(plugs.size)
    plugs.each_with_index do |plug_bytes, idx|
      plug_name = "plug_#{idx}"
      graph.add_component(plug_name, plug_bytes)
      plug_names << plug_name
    end

    graph.auto_wire("socket", plug_names)
    graph.compose_bytes(validate: validate)
  end

  # Auto-wires a `ComponentAST::Component` "socket" against one or more
  # `ComponentAST::Component` "plugs" and returns the composed
  # `ComponentAST::Component`.
  #
  # When `validate` is `true` (default), validates the composed component via
  # `Awsm::Component::Validator`.
  #
  # ```
  # composed = Awsm::Compose.plug(socket_ast, [plug_ast])
  # ```
  def self.plug(
    socket : Awsm::Component::ComponentAST::Component,
    plugs : Array(Awsm::Component::ComponentAST::Component),
    validate : Bool = true,
  ) : Awsm::Component::ComponentAST::Component
    graph = Graph.new
    graph.add_component("socket", socket)

    plug_names = Array(String).new(plugs.size)
    plugs.each_with_index do |plug_comp, idx|
      plug_name = "plug_#{idx}"
      graph.add_component(plug_name, plug_comp)
      plug_names << plug_name
    end

    graph.auto_wire("socket", plug_names)
    graph.compose(validate: validate)
  end

  # Compiles `graph` into a composed `ComponentAST::Component`.
  #
  # ```
  # composed = Awsm::Compose.compose(graph)
  # ```
  def self.compose(graph : Graph, validate : Bool = true) : Awsm::Component::ComponentAST::Component
    Composer.new(graph).compose(validate: validate)
  end

  # Compiles `graph` and encodes the composed component into `.wasm` `Bytes`.
  #
  # ```
  # bytes = Awsm::Compose.compose_bytes(graph)
  # ```
  def self.compose_bytes(graph : Graph, validate : Bool = true) : Bytes
    Composer.new(graph).compose_bytes(validate: validate)
  end
end

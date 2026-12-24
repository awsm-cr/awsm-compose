# awsm-compose

> [!WARNING]
> **Experimental.** It does **not** yet handle real Component Model binaries or run components end to end. It is being rebuilt against the official test corpus.

[![CI](https://github.com/awsm-cr/awsm-compose/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-compose/actions/workflows/ci.yml)

Combines several **WebAssembly components** into one, in pure Crystal.

```yaml
dependencies:
  awsm-compose:
    github: awsm-cr/awsm-compose
```

## Usage

`plug` connects components by the names of their imports and exports:

```crystal
require "awsm-compose"

app = File.read("app.wasm").to_slice
greeter = File.read("greeter.wasm").to_slice
File.write("composed.wasm", Awsm::Compose.plug(app, [greeter]))
```

The result exports what the first component exports and imports what no plug provides. Versions of interfaces only need to be semver-compatible. Components usually import only the functions of an interface that they use; an import that several of them share gets all the functions any of them needs.

A graph leaves the connections to you:

```crystal
graph = Awsm::Compose::Graph.new
graph.add_component("greeter", greeter)
graph.add_component("app", app)
graph.instantiate("greeter", "greeter", {
  "wasi:logging/logging" => Awsm::Compose::ImportRef.new("example:host/logging"),
})
graph.instantiate("app", "app", {
  "example:greeter/greet@1.0.0" => Awsm::Compose::ExportRef.new("greeter", "example:greeter/greet@1.0.0"),
})
graph.export("app", "wasi:cli/run@0.2.0")
File.write("composed.wasm", graph.compose_bytes)
```

Errors are `Awsm::Compose::Error`s, or `Awsm::Error::Base` for components that are themselves malformed or invalid. The composed component is always validated.

Core modules cannot be connected or passed on as imports. Components cannot share an import whose types refer to a resource that another of the components provides.

## Development

```bash
crystal spec
crystal spec -Dmt
crystal tool format --check
```

The components used by the specs are built from the `.wat` files next to them with `wasm-tools parse`.

## License

MIT, see [LICENSE](LICENSE).

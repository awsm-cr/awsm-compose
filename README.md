# awsm-compose

> [!WARNING]
> **Experimental.** It does **not** yet handle real Component Model binaries or run components end to end. It is being rebuilt against the official test corpus.

[![CI](https://github.com/awsm-cr/awsm-compose/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-compose/actions/workflows/ci.yml)

Pure-Crystal **WebAssembly Component Model composer** (similar to `wac` / `wasm-tools compose`) that wires multiple WebAssembly components into a single self-contained composed component binary, built on [`awsm-component-ast`](https://github.com/awsm-cr/awsm-component-ast), [`awsm-component-wasm`](https://github.com/awsm-cr/awsm-component-wasm), and [`awsm-component-validator`](https://github.com/awsm-cr/awsm-component-validator).

## Features

- **Composition Graph (`Awsm::Compose::Graph`)**:
  - Register named components from raw `.wasm` `Bytes` (decoded via `awsm-component-wasm`) or directly from `Awsm::Component::ComponentAST::Component` objects
  - Schedule instantiations with explicit import wiring from another instance's export (`ExportRef`) or a top-level composed-component import (`ImportRef`)
  - Re-export selected exports with optional renaming (`export(inst, name, as: ...)`) or re-export all exports of a primary instance (`export_all`)
- **Auto-Wiring (`Awsm::Compose.plug` & `Graph#auto_wire`)**:
  - Automatically matches unsatisfied imports of a "socket" component (and transitively of any used plugs) against compatible exports of "plug" components
  - Lifts any remaining unsatisfied imports to top-level imports of the composed component and omits unused plugs
- **Validation & Diagnostics**:
  - Deterministic topological sort with explicit cycle path reporting (`CycleError`)
  - Typed diagnostics for missing components (`MissingComponentError`), instances (`MissingInstanceError`), imports (`MissingImportError`), exports (`MissingExportError`), duplicate names (`DuplicateNameError`), and validator failures (`ValidationError`)
  - Optional post-composition validation via `awsm-component-validator` (`validate: true` by default)
- **Self-Contained Binary Output (`Awsm::Compose::Composer`)**:
  - Emits outer `Import` sections, embedded `Component` sections, topologically ordered `Instance` sections, `InstanceExportAlias` entries, and top-level `Export` sections
  - Encodes directly to `.wasm` `Bytes` via `awsm-component-wasm` with zero `Mutex` usage

## Installation

Add `awsm-compose` to your `shard.yml`:

```yaml
dependencies:
  awsm-compose:
    github: awsm-cr/awsm-compose
```

Run `shards install`.

## Usage

### Quick Auto-Wiring (`plug`)

```crystal
require "awsm-compose"

socket_bytes = File.read("app.wasm").to_slice
greeter_bytes = File.read("greeter.wasm").to_slice
formatter_bytes = File.read("formatter.wasm").to_slice

# Wire app's imports to greeter & formatter exports; remaining imports stay top-level
composed_bytes = Awsm::Compose.plug(socket_bytes, [greeter_bytes, formatter_bytes])
File.write("composed.wasm", composed_bytes)
```

### Explicit Composition Graph (`Graph`)

```crystal
require "awsm-compose"

graph = Awsm::Compose::Graph.new
graph.add_component("greeter", File.read("greeter.wasm").to_slice)
graph.add_component("app", File.read("app.wasm").to_slice)

graph.instantiate("greeter-inst", "greeter", {
  "logger" => Awsm::Compose::ImportRef.new("host-logger"),
})
graph.instantiate("app-inst", "app", {
  "greet"  => Awsm::Compose::ExportRef.new("greeter-inst", "greet"),
  "logger" => Awsm::Compose::ImportRef.new("host-logger"),
})

graph.export("app-inst", "run", as: "main")

composed_bytes = graph.compose_bytes(validate: true)
File.write("composed.wasm", composed_bytes)
```

## Development & Testing

```bash
crystal spec
crystal spec -Dmt
crystal tool format --check
crystal docs
```

## License

MIT — see [LICENSE](LICENSE).

require "../../spec_helper"

describe Awsm::Compose::Composer do
  describe "#compose and #compose_bytes" do
    it "composes two components, round-trips through awsm-component-wasm, and passes awsm-component-validator" do
      greeter = SpecHelpers.make_func_component(imports: ["logger"], exports: ["greet"])
      app = SpecHelpers.make_func_component(imports: ["greet", "logger"], exports: ["run"])

      graph = Awsm::Compose::Graph.new
      graph.add_component("greeter", SpecHelpers.encode(greeter))
      graph.add_component("app", SpecHelpers.encode(app))

      graph.instantiate("greeter-inst", "greeter", {
        "logger" => Awsm::Compose::ImportRef.new("host-logger"),
      })
      graph.instantiate("app-inst", "app", {
        "greet"  => Awsm::Compose::ExportRef.new("greeter-inst", "greet"),
        "logger" => Awsm::Compose::ImportRef.new("host-logger"),
      })
      graph.export("app-inst", "run", as: "main")

      bytes = graph.compose_bytes(validate: true)
      bytes.size.should be > 12

      # Decode with awsm-component-wasm
      decoded = SpecHelpers.decode(bytes)

      # Deduplicated outer import
      decoded.imports.map(&.name).should eq(["host-logger"])
      # Both nested components embedded
      decoded.components.size.should eq(2)
      # Two instances in topological order (greeter-inst then app-inst)
      decoded.instances.size.should eq(2)
      app_inst = decoded.instances[1].instantiation.as(Awsm::Component::ComponentAST::ComponentInstantiation)
      app_inst.args.map(&.name).should eq(["greet", "logger"])
      # Aliases recorded for instance exports ("greet" from inst 0, "run" from inst 1)
      decoded.aliases.size.should eq(2)
      alias0 = decoded.aliases[0].target.as(Awsm::Component::ComponentAST::InstanceExportAlias)
      alias0.instance_index.should eq(0_u32)
      alias0.name.should eq("greet")
      alias1 = decoded.aliases[1].target.as(Awsm::Component::ComponentAST::InstanceExportAlias)
      alias1.instance_index.should eq(1_u32)
      alias1.name.should eq("run")
      # Renamed top-level export
      decoded.exports.map(&.name).should eq(["main"])

      # Pass awsm-component-validator on the decoded binary
      validator = Awsm::Component::Validator.new(decoded)
      validator.validate.should be_true
      validator.errors.should be_empty
    end

    it "embeds a reused component only once when instantiated multiple times" do
      worker = SpecHelpers.make_func_component(imports: ["cfg"], exports: ["work"])
      coordinator = SpecHelpers.make_func_component(imports: ["w1", "w2"], exports: ["run"])

      graph = Awsm::Compose::Graph.new
      graph.add_component("worker", worker)
      graph.add_component("coordinator", coordinator)

      graph.instantiate("worker-1", "worker", {"cfg" => Awsm::Compose::ImportRef.new("cfg-1")})
      graph.instantiate("worker-2", "worker", {"cfg" => Awsm::Compose::ImportRef.new("cfg-2")})
      graph.instantiate("coord", "coordinator", {
        "w1" => Awsm::Compose::ExportRef.new("worker-1", "work"),
        "w2" => Awsm::Compose::ExportRef.new("worker-2", "work"),
      })
      graph.export("coord", "run")

      composed = graph.compose
      # Only 2 unique components embedded for 3 instances
      composed.components.size.should eq(2)
      composed.instances.size.should eq(3)
      composed.imports.map(&.name).should eq(["cfg-1", "cfg-2"])

      bytes = Awsm::Component::Binary::Encoder.encode(composed)
      decoded = SpecHelpers.decode(bytes)
      Awsm::Component::Validator.new(decoded).validate.should be_true
    end

    it "automatically lifts unwired imports to top-level composed imports" do
      app = SpecHelpers.make_func_component(imports: ["env-a", "env-b"], exports: ["start"])

      graph = Awsm::Compose::Graph.new
      graph.add_component("app", app)
      graph.instantiate("app", "app")
      graph.export("app", "start")

      bytes = graph.compose_bytes
      decoded = SpecHelpers.decode(bytes)
      decoded.imports.map(&.name).should eq(["env-a", "env-b"])
      decoded.exports.map(&.name).should eq(["start"])
      Awsm::Component::Validator.new(decoded).validate.should be_true
    end

    it "supports all export descriptor kinds (func, type, instance, component, core module, value)" do
      comp = Awsm::Component::ComponentAST::Component.new
      # Type 0: DefinedType(U32)
      comp.types << Awsm::Component::ComponentAST::Type.new(
        Awsm::Component::ComponentAST::DefinedType.new(Awsm::Component::Binary::PrimitiveType::U32)
      )
      # Type 1: FunctionType
      comp.types << Awsm::Component::ComponentAST::Type.new(
        Awsm::Component::ComponentAST::FunctionType.new(
          [] of Awsm::Component::ComponentAST::FunctionParam,
          [] of Awsm::Component::Binary::ComponentType
        )
      )
      # Canonical 0: Lift
      comp.canonicals << Awsm::Component::ComponentAST::Canonical.new(
        Awsm::Component::ComponentAST::CanonicalLift.new(0_u32, [] of Awsm::Component::ComponentAST::CanonicalOption, 1_u32)
      )
      # Nested component 0
      comp.components << Awsm::Component::ComponentAST::Component.new
      # Instance 0
      comp.instances << Awsm::Component::ComponentAST::Instance.new(
        Awsm::Component::ComponentAST::ComponentInstantiation.new(0_u32)
      )
      # Core module 0 (minimal valid wasm header)
      comp.core_modules << Bytes[0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00]

      comp.exports << Awsm::Component::ComponentAST::Export.new("fn", Awsm::Component::ComponentAST::ExportFunc.new(0_u32))
      comp.exports << Awsm::Component::ComponentAST::Export.new("ty", Awsm::Component::ComponentAST::ExportType.new(0_u32))
      comp.exports << Awsm::Component::ComponentAST::Export.new("inst", Awsm::Component::ComponentAST::ExportInstance.new(0_u32))
      comp.exports << Awsm::Component::ComponentAST::Export.new("sub", Awsm::Component::ComponentAST::ExportComponent.new(0_u32))
      comp.exports << Awsm::Component::ComponentAST::Export.new("mod", Awsm::Component::ComponentAST::ExportCoreModule.new(0_u32))
      comp.exports << Awsm::Component::ComponentAST::Export.new("val", Awsm::Component::ComponentAST::ExportValue.new(0_u32))

      graph = Awsm::Compose::Graph.new
      graph.add_component("all", comp)
      graph.instantiate("all", "all")
      graph.export_all("all")

      bytes = graph.compose_bytes(validate: true)
      decoded = SpecHelpers.decode(bytes)
      decoded.exports.map(&.name).should eq(["fn", "ty", "inst", "sub", "mod", "val"])
      validator = Awsm::Component::Validator.new(decoded)
      validator.validate.should be_true
      validator.errors.should be_empty
    end
  end

  describe "Awsm::Compose.plug" do
    it "auto-wires binary socket and plugs and produces a valid composed binary" do
      socket_bytes = SpecHelpers.encode(
        SpecHelpers.make_func_component(imports: ["math", "host-log"], exports: ["compute"])
      )
      plug_bytes = SpecHelpers.encode(
        SpecHelpers.make_func_component(imports: ["helper"], exports: ["math"])
      )
      helper_bytes = SpecHelpers.encode(
        SpecHelpers.make_func_component(exports: ["helper"])
      )

      composed_bytes = Awsm::Compose.plug(socket_bytes, [plug_bytes, helper_bytes])
      decoded = SpecHelpers.decode(composed_bytes)

      decoded.imports.map(&.name).should eq(["host-log"])
      decoded.exports.map(&.name).should eq(["compute"])
      decoded.components.size.should eq(3)
      decoded.instances.size.should eq(3)

      validator = Awsm::Component::Validator.new(decoded)
      validator.validate.should be_true
      validator.errors.should be_empty
    end

    it "auto-wires ComponentAST socket and plugs directly" do
      socket = SpecHelpers.make_func_component(imports: ["greeter"], exports: ["run"])
      plug = SpecHelpers.make_func_component(exports: ["greeter"])

      composed = Awsm::Compose.plug(socket, [plug])
      composed.imports.should be_empty
      composed.exports.map(&.name).should eq(["run"])
      Awsm::Component::Validator.new(composed).validate.should be_true
    end
  end

  describe "concurrency safety" do
    it "composes independent graphs safely across concurrent fibers" do
      socket_bytes = SpecHelpers.encode(SpecHelpers.make_func_component(imports: ["dep"], exports: ["run"]))
      plug_bytes = SpecHelpers.encode(SpecHelpers.make_func_component(exports: ["dep"]))

      channel = Channel(Bool).new(8)
      8.times do
        spawn do
          bytes = Awsm::Compose.plug(socket_bytes, [plug_bytes])
          decoded = SpecHelpers.decode(bytes)
          channel.send(Awsm::Component::Validator.new(decoded).validate && decoded.exports.map(&.name) == ["run"])
        end
      end

      8.times do
        channel.receive.should be_true
      end
    end
  end
end

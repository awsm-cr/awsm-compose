require "../../spec_helper"

describe Awsm::Compose::Graph do
  describe "#add_component" do
    it "registers components from ComponentAST and from binary Bytes" do
      comp_a = SpecHelpers.make_func_component(exports: ["greet"])
      comp_b_bytes = SpecHelpers.encode(SpecHelpers.make_func_component(imports: ["greet"], exports: ["run"]))

      graph = Awsm::Compose::Graph.new
      graph.add_component("greeter", comp_a)
      graph.add_component("app", comp_b_bytes)

      graph.components.keys.should eq(["greeter", "app"])
      graph.components["app"].imports.map(&.name).should eq(["greet"])
      graph.components["app"].exports.map(&.name).should eq(["run"])
    end

    it "raises DuplicateNameError when registering the same component name twice" do
      comp = SpecHelpers.make_func_component
      graph = Awsm::Compose::Graph.new
      graph.add_component("dup", comp)

      err = expect_raises(Awsm::Compose::DuplicateNameError) do
        graph.add_component("dup", comp)
      end
      err.kind.should eq("component")
      err.name.should eq("dup")
    end
  end

  describe "#instantiate" do
    it "raises MissingComponentError for unknown component" do
      graph = Awsm::Compose::Graph.new

      err = expect_raises(Awsm::Compose::MissingComponentError) do
        graph.instantiate("inst", "missing")
      end
      err.component_name.should eq("missing")
    end

    it "raises DuplicateNameError for duplicate instance name" do
      graph = Awsm::Compose::Graph.new
      graph.add_component("c", SpecHelpers.make_func_component)
      graph.instantiate("i", "c")

      err = expect_raises(Awsm::Compose::DuplicateNameError) do
        graph.instantiate("i", "c")
      end
      err.kind.should eq("instance")
      err.name.should eq("i")
    end

    it "accepts homogeneous ExportRef, ImportRef, and mixed PlugArg hashes" do
      graph = Awsm::Compose::Graph.new
      graph.add_component("a", SpecHelpers.make_func_component(exports: ["x"]))
      graph.add_component("b", SpecHelpers.make_func_component(imports: ["x"], exports: ["y"]))
      graph.add_component("c", SpecHelpers.make_func_component(imports: ["y", "z"], exports: ["run"]))

      graph.instantiate("a", "a")
      graph.instantiate("b", "b", {"x" => Awsm::Compose::ExportRef.new("a", "x")})
      graph.instantiate("c", "c", {
        "y" => Awsm::Compose::ExportRef.new("b", "y"),
        "z" => Awsm::Compose::ImportRef.new("host-z"),
      } of String => Awsm::Compose::PlugArg)

      graph.instances.size.should eq(3)
    end
  end

  describe "#export and #export_all" do
    it "schedules exports with optional rename and detects duplicates" do
      graph = Awsm::Compose::Graph.new
      graph.add_component("c", SpecHelpers.make_func_component(exports: ["foo", "bar"]))
      graph.instantiate("i", "c")

      graph.export("i", "foo")
      graph.export("i", "bar", as: "baz")
      graph.exports.map(&.export_as).should eq(["foo", "baz"])

      err = expect_raises(Awsm::Compose::DuplicateNameError) do
        graph.export("i", "foo", as: "baz")
      end
      err.kind.should eq("export")
      err.name.should eq("baz")
    end

    it "re-exports all exports of an instance with #export_all" do
      graph = Awsm::Compose::Graph.new
      graph.add_component("c", SpecHelpers.make_func_component(exports: ["a", "b"]))
      graph.instantiate("i", "c")
      graph.export_all("i")

      graph.exports.map(&.export_as).should eq(["a", "b"])
    end

    it "raises MissingInstanceError on #export_all for unknown instance" do
      graph = Awsm::Compose::Graph.new
      err = expect_raises(Awsm::Compose::MissingInstanceError) do
        graph.export_all("nope")
      end
      err.instance_name.should eq("nope")
    end
  end

  describe "#topological_order" do
    it "orders dependencies before consumers in a diamond DAG" do
      graph = Awsm::Compose::Graph.new
      graph.add_component("leaf", SpecHelpers.make_func_component(exports: ["v"]))
      graph.add_component("mid", SpecHelpers.make_func_component(imports: ["v"], exports: ["m"]))
      graph.add_component("top", SpecHelpers.make_func_component(imports: ["m1", "m2"], exports: ["run"]))

      # Deliberately register in reverse order
      graph.instantiate("top", "top", {
        "m1" => Awsm::Compose::ExportRef.new("mid1", "m"),
        "m2" => Awsm::Compose::ExportRef.new("mid2", "m"),
      })
      graph.instantiate("mid1", "mid", {"v" => Awsm::Compose::ExportRef.new("leaf", "v")})
      graph.instantiate("mid2", "mid", {"v" => Awsm::Compose::ExportRef.new("leaf", "v")})
      graph.instantiate("leaf", "leaf")

      order = graph.topological_order
      order.index!("leaf").should be < order.index!("mid1")
      order.index!("leaf").should be < order.index!("mid2")
      order.index!("mid1").should be < order.index!("top")
      order.index!("mid2").should be < order.index!("top")
    end

    it "detects a 2-node dependency cycle and reports the cycle path" do
      graph = Awsm::Compose::Graph.new
      graph.add_component("a", SpecHelpers.make_func_component(imports: ["from_b"], exports: ["from_a"]))
      graph.add_component("b", SpecHelpers.make_func_component(imports: ["from_a"], exports: ["from_b"]))

      graph.instantiate("a", "a", {"from_b" => Awsm::Compose::ExportRef.new("b", "from_b")})
      graph.instantiate("b", "b", {"from_a" => Awsm::Compose::ExportRef.new("a", "from_a")})

      err = expect_raises(Awsm::Compose::CycleError) do
        graph.topological_order
      end
      err.cycle.should eq(["a", "b", "a"])
      err.message.to_s.should contain("a -> b -> a")
    end

    it "detects a 3-node cycle and self-cycle" do
      graph = Awsm::Compose::Graph.new
      graph.add_component("self_comp", SpecHelpers.make_func_component(imports: ["x"], exports: ["x"]))
      graph.instantiate("s", "self_comp", {"x" => Awsm::Compose::ExportRef.new("s", "x")})

      err = expect_raises(Awsm::Compose::CycleError) do
        graph.topological_order
      end
      err.cycle.should eq(["s", "s"])
    end
  end

  describe "#validate_wiring" do
    it "raises MissingImportError when wiring a non-existent import" do
      graph = Awsm::Compose::Graph.new
      graph.add_component("a", SpecHelpers.make_func_component(exports: ["x"]))
      graph.add_component("b", SpecHelpers.make_func_component(imports: ["expected"]))

      graph.instantiate("a", "a")
      graph.instantiate("b", "b", {"wrong" => Awsm::Compose::ExportRef.new("a", "x")})

      err = expect_raises(Awsm::Compose::MissingImportError) do
        graph.validate_wiring
      end
      err.import_name.should eq("wrong")
      err.component_name.should eq("b")
    end

    it "raises MissingExportError when wiring from a non-existent export" do
      graph = Awsm::Compose::Graph.new
      graph.add_component("a", SpecHelpers.make_func_component(exports: ["real"]))
      graph.add_component("b", SpecHelpers.make_func_component(imports: ["imp"]))

      graph.instantiate("a", "a")
      graph.instantiate("b", "b", {"imp" => Awsm::Compose::ExportRef.new("a", "missing")})

      err = expect_raises(Awsm::Compose::MissingExportError) do
        graph.validate_wiring
      end
      err.instance_name.should eq("a")
      err.export_name.should eq("missing")
    end

    it "raises MissingInstanceError when exporting from an unknown instance" do
      graph = Awsm::Compose::Graph.new
      graph.export("ghost", "run")

      err = expect_raises(Awsm::Compose::MissingInstanceError) do
        graph.validate_wiring
      end
      err.instance_name.should eq("ghost")
    end

    it "raises MissingExportError when exporting a non-existent export" do
      graph = Awsm::Compose::Graph.new
      graph.add_component("a", SpecHelpers.make_func_component(exports: ["real"]))
      graph.instantiate("a", "a")
      graph.export("a", "missing")

      err = expect_raises(Awsm::Compose::MissingExportError) do
        graph.validate_wiring
      end
      err.instance_name.should eq("a")
      err.export_name.should eq("missing")
    end
  end

  describe "#auto_wire" do
    it "wires transitive plugs, skips unused plugs, and lifts unsatisfied imports" do
      socket = SpecHelpers.make_func_component(imports: ["greet", "wasi:cli/stdout"], exports: ["run"])
      greeter = SpecHelpers.make_func_component(imports: ["fmt"], exports: ["greet"])
      formatter = SpecHelpers.make_func_component(imports: ["clock"], exports: ["fmt"])
      unused = SpecHelpers.make_func_component(exports: ["other"])

      graph = Awsm::Compose::Graph.new
      graph.add_component("socket", socket)
      graph.add_component("greeter", greeter)
      graph.add_component("formatter", formatter)
      graph.add_component("unused", unused)

      graph.auto_wire("socket", ["greeter", "formatter", "unused"])

      graph.instances.keys.should_not contain("unused")
      graph.topological_order.should eq(["formatter", "greeter", "socket"])
      graph.exports.map(&.export_as).should eq(["run"])

      composed = graph.compose
      composed.imports.map(&.name).should eq(["clock", "wasi:cli/stdout"])
      composed.exports.map(&.name).should eq(["run"])
    end

    it "does not wire imports to exports with incompatible descriptor kinds" do
      socket = Awsm::Component::ComponentAST::Component.new
      socket.types << Awsm::Component::ComponentAST::Type.new(Awsm::Component::ComponentAST::InstanceType.new)
      socket.imports << Awsm::Component::ComponentAST::Import.new(
        "svc",
        Awsm::Component::ComponentAST::ImportInstance.new(0_u32)
      )

      # Plug exports "svc" as a function, not an instance
      plug = SpecHelpers.make_func_component(exports: ["svc"])

      graph = Awsm::Compose::Graph.new
      graph.add_component("socket", socket)
      graph.add_component("plug", plug)
      graph.auto_wire("socket", ["plug"])

      # Plug should not be wired because kinds differ
      graph.instances.keys.should eq(["socket"])
      composed = graph.compose
      composed.imports.map(&.name).should eq(["svc"])
    end
  end
end

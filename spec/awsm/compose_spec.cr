require "../spec_helper"

private alias AST = Awsm::Component::AST
private alias Compose = Awsm::Compose
private alias ExportRef = Awsm::Compose::ExportRef
private alias ImportRef = Awsm::Compose::ImportRef

private def graph : Compose::Graph
  Compose::Graph.new.add_component("app", APP).add_component("counter", COUNTER)
end

private def parse(text : String) : AST::Component
  Awsm::Component::Text::Parser.parse(text)
end

# A component that expects `mode` to be something else than the others do.
private def other_config : AST::Component
  mode = AST::ExportDecl.new(AST::ExternName.new("mode"), AST::TypeExtern.new(AST::TypeBound.new(0_u32)))
  AST::Component.new([
    AST::TypeDef.new(AST::ScopeTypeDef.new(:instance, [AST::TypeDef.new(AST::EnumDef.new(["sideways"])), mode] of AST::Declaration)),
    AST::Import.new(AST::ExternName.new(CONFIG), AST::InstanceExtern.new(0_u32)),
  ] of AST::Definition)
end

# A component with many exports, and one that imports the first of them.
private def crowd(exports : Int32, imports : Int32) : {AST::Component, AST::Component}
  plug = String.build do |text|
    text << "(component (instance $i)"
    exports.times { |index| text << %[(export "a:b/i#{index}@1.0.1" (instance $i))] }
    text << ")"
  end
  socket = String.build do |text|
    text << "(component"
    imports.times { |index| text << %[(import "a:b/i#{index}@1.0.0" (instance))] }
    text << ")"
  end
  {parse(plug), parse(socket)}
end

describe Awsm::Compose do
  describe ".plug" do
    it "connects components, sharing the imports that are left" do
      composed = Compose.plug(APP, [COUNTER])
      imports(composed).should eq [CONFIG]
      instance = run(composed)
      instance.exports.keys.should eq ["run", "limits"]
      instance.call("run").should eq 110_u32
      instance.call("limits").as(Awsm::Component::Values::Record)["start"].should eq 100_u32
    end

    it "ignores plugs that are not needed" do
      Compose.plug(APP, [COUNTER, COUNTER]).should eq Compose.plug(APP, [COUNTER])
    end

    it "keeps imports that no plug provides" do
      imports(Compose.plug(APP, [] of Bytes)).should eq [CONFIG, "test:demo/counter@1.0.0"]
    end
  end

  describe Awsm::Compose::Graph do
    it "takes time in proportion to the number of imports and exports" do
      plug, socket = crowd(10_000, 1000)
      graph = Compose::Graph.new.add_component("plug", plug).add_component("socket", socket)
      before = Process.times.utime
      graph.plug("socket", ["plug"])
      graph.export_all("plug")
      (Process.times.utime - before).should be < 5
      graph.instances["socket"].sources.size.should eq 1000
      graph.exports.size.should eq 10_000
    end

    it "connects instances as told" do
      composed = graph
        .instantiate("first", "counter", {CONFIG => ImportRef.new("test:demo/config@1.0.7")})
        .instantiate("app", "app", {
          "test:demo/counter@1.0.0" => ExportRef.new("first", "test:demo/counter@1.0.1"),
          CONFIG                    => ImportRef.new("test:demo/config@1.0.7"),
        })
        .export("app", "run", as: "main")
        .compose_bytes
      imports(composed).should eq ["test:demo/config@1.0.7"]
      instance = run(composed, "test:demo/config@1.0.7")
      instance.exports.keys.should eq ["main"]
      instance.call("main").should eq 110_u32
    end

    it "embeds a component once for all its instances" do
      composed = graph.instantiate("a", "counter").instantiate("b", "counter").export_all("a").compose
      composed.definitions.count(&.is_a?(Awsm::Component::AST::Component)).should eq 1
      composed.definitions.count(&.is_a?(Awsm::Component::AST::Instantiate)).should eq 2
    end

    it "passes on core modules" do
      provider = parse(%[(component (core module $m (func (export "f") (result i32) i32.const 42)) (export "m" (core module $m)))])
      user = parse(<<-WAT)
        (component
          (import "m" (core module $m (export "f" (func (result i32)))))
          (core instance $i (instantiate $m))
          (func (export "run") (result u32) (canon lift (core func $i "f"))))
        WAT
      both = Compose::Graph.new.add_component("provider", provider).add_component("user", user)
      imports(both.instantiate("user", "user").export_all("user").compose_bytes).should eq ["m"]

      both = Compose::Graph.new.add_component("provider", provider).add_component("user", user).plug("user", ["provider"]).export("provider", "m")
      composed = both.compose_bytes
      imports(composed).should be_empty
      run(composed).call("run").should eq 42_u32
    end

    it "finds the names of resources in nested instances, and of resources in records" do
      component = parse(<<-WAT)
        (component
          (type $R (resource (rep i32)))
          (instance $inner (export "r" (type $R)))
          (instance $outer (export "inner" (instance $inner)))
          (export $outer' "outer" (instance $outer))
          (alias export $outer' "inner" (instance $inner'))
          (alias export $inner' "r" (type $R'))
          (core func $drop (canon resource.drop $R'))
          (func (export "drop") (param "x" (own $R')) (canon lift (core func $drop)))
          (type $S (resource (rep i32)))
          (export $S' "s" (type $S))
          (type $record (record (field "s" (own $S'))))
          (export "record" (type $record)))
        WAT
      composed = Compose::Graph.new.add_component("c", component).instantiate("c", "c").export_all("c").compose_bytes
      Awsm::Component.load(composed).type.exports.keys.should eq ["outer", "s", "record", "drop"]
    end

    it "tells apart the names of one resource" do
      component = parse(<<-WAT)
        (component
          (import "a:b/types" (instance $types
            (export "fields" (type $fields (sub resource)))
            (export "headers" (type $headers (eq $fields)))
            (export "trailers" (type (eq $fields)))
            (export "[method]fields.get" (func (param "self" (borrow $fields))))
            (export "[static]fields.copy" (func (param "of" (borrow $headers)) (result (own $fields)))))))
        WAT
      composed = Compose::Graph.new.add_component("c", component).instantiate("c", "c").instantiate("d", "c").compose_bytes
      types = Awsm::Component.load(composed).type.imports["a:b/types"].as(Awsm::Component::Types::InstanceType)
      types.exports.keys.should eq ["fields", "headers", "trailers", "[method]fields.get", "[static]fields.copy"]
    end

    it "refuses types that are small in a component and enormous when written out" do
      component = parse(String.build do |io|
        io << %[(component (type $t0 (instance (export "f" (func)))) ]
        18.times do |i|
          io << "(type $t#{i + 1} (instance (alias outer 1 $t#{i} (type $a)) "
          io << %[(export "a" (instance (type $a))) (export "b" (instance (type $a))))) ]
        end
        io << %[(import "x" (instance (type $t18))))]
      end)
      expect_raises(Awsm::Error::Base, "too large") do
        Compose::Graph.new.add_component("c", component).instantiate("c", "c").compose
      end
    end

    it "keeps attributes of names" do
      component = parse(<<-WAT)
        (component
          (import "a:b/c@1" (version-suffix ".2.3") (instance $i (export "a:b/d@1" (version-suffix ".0.0") (instance))))
          (export "a:b/e@0.2" (version-suffix ".6") (instance $i)))
        WAT
      composed = Compose::Graph.new.add_component("c", component).instantiate("c", "c").export_all("c").compose
      composed.imports.map(&.name.version_suffix).should eq [".2.3"]
      composed.exports.map(&.name.version_suffix).should eq [".6"]
    end

    it "accepts instances in any order" do
      graph
        .instantiate("app", "app", {"test:demo/counter@1.0.0" => ExportRef.new("counter", "test:demo/counter@1.0.1")})
        .instantiate("counter", "counter")
        .instantiation_order.should eq ["counter", "app"]
    end

    it "reports mistakes" do
      expect_raises(Compose::DuplicateNameError, "component `app`") { graph.add_component("app", APP) }
      expect_raises(Compose::DuplicateNameError, "instance `a`") { graph.instantiate("a", "app").instantiate("a", "app") }
      expect_raises(Compose::DuplicateNameError, "export `run`") { graph.instantiate("a", "app").export("a", "run").export_all("a") }
      expect_raises(Compose::MissingComponentError, "`other`") { graph.instantiate("a", "other") }
      expect_raises(Compose::MissingInstanceError, "`a`") { graph.export("a", "run") }
      expect_raises(Compose::MissingExportError, "`nothing`") { graph.instantiate("a", "app").export("a", "nothing") }
      expect_raises(Compose::MissingImportError, "`nothing`") { graph.instantiate("a", "app", {"nothing" => ImportRef.new("x")}) }
      expect_raises(Compose::MissingExportError, "`x`") do
        graph.instantiate("b", "counter").instantiate("a", "app", {CONFIG => ExportRef.new("b", "x")}).compose
      end
      expect_raises(Compose::ImportMismatchError, "missing expected export `mode`") do
        graph.instantiate("b", "counter").instantiate("a", "app", {CONFIG => ExportRef.new("b", "test:demo/counter@1.0.1")}).compose
      end
      expect_raises(Compose::ImportMismatchError, "instances need different types of import `test:demo/config@1.0.0`: export `mode`") do
        graph.add_component("other", other_config).instantiate("a", "app").instantiate("b", "other").compose
      end
    end

    it "reports cycles" do
      error = expect_raises(Compose::CycleError) do
        graph.instantiate("a", "app", {"test:demo/counter@1.0.0" => ExportRef.new("b", "run")})
          .instantiate("b", "app", {"test:demo/counter@1.0.0" => ExportRef.new("a", "run")})
          .compose
      end
      error.cycle.should eq ["a", "b", "a"]
    end
  end
end

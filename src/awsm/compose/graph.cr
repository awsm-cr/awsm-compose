module Awsm::Compose
  # Refers to an export of an instance in the graph.
  record ExportRef, instance : String, name : String

  # Refers to an import of the composed component.
  record ImportRef, name : String

  # Where an instance gets one of its imports from.
  alias Source = ExportRef | ImportRef

  # The components to compose, their instances and how these are connected.
  #
  # ```
  # graph = Awsm::Compose::Graph.new
  # graph.add_component("greeter", File.read("greeter.wasm").to_slice)
  # graph.add_component("app", File.read("app.wasm").to_slice)
  # graph.instantiate("greeter", "greeter")
  # graph.instantiate("app", "app", {"example:greeter/greet@1.0.0" => ExportRef.new("greeter", "example:greeter/greet@1.0.0")})
  # graph.export("app", "wasi:cli/run@0.2.0")
  # File.write("composed.wasm", graph.compose_bytes)
  # ```
  class Graph
    # :nodoc:
    record Instance, component : String, sources : Hash(String, Source)

    # :nodoc:
    record Export, source : ExportRef, name : String

    # :nodoc:
    getter components = {} of String => Component::ComponentInfo

    # :nodoc:
    getter instances = {} of String => Instance

    # :nodoc:
    getter exports = [] of Export
    @export_names = Set(String).new

    # Adds a component, which is validated. It only becomes part of the
    # composition when it is instantiated.
    def add_component(name : String, bytes : Bytes) : self
      add_component(name, Component::Binary::Parser.parse(bytes))
    end

    # :ditto:
    def add_component(name : String, component : Component::AST::Component) : self
      raise DuplicateNameError.new("component", name) if @components.has_key?(name)
      @components[name] = Component::Validator.validate(component)
      self
    end

    # Adds an instance of a component. Imports without a source become imports of
    # the composed component under the same name.
    def instantiate(name : String, component : String, sources : Hash(String, _) = {} of String => Source) : self
      raise DuplicateNameError.new("instance", name) if @instances.has_key?(name)
      imports = component(component).type.imports
      sources.each_key { |import| raise MissingImportError.new(import, component) unless imports.has_key?(import) }
      @instances[name] = Instance.new(component, sources.transform_values(&.as(Source)))
      self
    end

    # Exports something that an instance exports, under the same name unless `as`
    # is given.
    def export(instance : String, name : String, as public_name : String = name) : self
      raise MissingExportError.new(name, instance) unless type_of(instance).exports.has_key?(name)
      raise DuplicateNameError.new("export", public_name) unless @export_names.add?(public_name)
      @exports << Export.new(ExportRef.new(instance, name), public_name)
      self
    end

    # Exports everything that an instance exports.
    def export_all(instance : String) : self
      type_of(instance).exports.each_key { |name| export(instance, name) }
      self
    end

    # Instantiates `socket` and those `plugs` that are needed, each under the name
    # of its component, and exports everything that the socket exports.
    #
    # Imports of the socket and the plugs are satisfied by an export of a plug
    # with the same name or, failing that, with a semver-compatible version.
    # Earlier plugs take precedence.
    def plug(socket : String, plugs : Array(String)) : self
      offers = plugs.map { |plug| {plug, Offer.new(component(plug).type.exports)} }
      pending = [socket]
      until pending.empty?
        name = pending.shift
        next if @instances.has_key?(name)
        sources = {} of String => Source
        component(name).type.imports.each do |import, type|
          next unless source = find_plug(offers, name, import, type)
          sources[import] = source
          pending << source.instance
        end
        instantiate(name, name, sources)
      end
      export_all(socket)
    end

    private def find_plug(offers, importer : String, import : String, type) : ExportRef?
      offers.each do |plug, offer|
        next if plug == importer
        name = offer.find(import, type)
        return ExportRef.new(plug, name) if name
      end
      nil
    end

    # What a component exports, by sort and name.
    private class Offer
      @exports : Hash(String, Component::Types::Entity)

      def initialize(@exports)
        # The exports that `Component::Names.find_compatible` can choose from.
        @versions = {} of {Component::AST::Sort | Component::AST::CoreSort, String} => Hash(String, String)
        @exports.each do |name, entity|
          next unless key = key_of(name)
          (@versions[{Component::Types.sort(entity), key}] ||= {} of String => String)[name] = name
        end
      end

      # The name of what satisfies an import, if anything does.
      def find(import : String, type : Component::Types::Entity) : String?
        sort = Component::Types.sort(type)
        same = @exports[import]?
        return import if same && Component::Types.sort(same) == sort
        key = key_of(import) || return
        versions = @versions[{sort, key}]? || return
        Component::Names.find_compatible(versions, import)
      end

      private def key_of(name : String) : String?
        parsed = Component::Names.parse(name)
        parsed.key if parsed.is_a?(Component::Names::InterfaceName) && parsed.version
      end
    end

    private def component(name : String) : Component::ComponentInfo
      @components[name]? || raise MissingComponentError.new(name)
    end

    # :nodoc:
    # The component type of an instance.
    def type_of(instance : String) : Component::Types::ComponentType
      component(instance(instance).component).type
    end

    private def instance(name : String) : Instance
      @instances[name]? || raise MissingInstanceError.new(name)
    end

    # Builds and validates the composed component.
    def compose : Component::AST::Component
      Composer.new(self).compose
    end

    # Builds, validates and encodes the composed component.
    def compose_bytes : Bytes
      Component::Binary::Encoder.encode(compose)
    end

    # :nodoc:
    # The names of all instances, those that others depend on first.
    def instantiation_order : Array(String)
      Compose.sort(@instances.keys) do |name|
        @instances[name].sources.values.compact_map do |source|
          next unless source.is_a?(ExportRef)
          exports = type_of(source.instance).exports
          raise MissingExportError.new(source.name, source.instance) unless exports.has_key?(source.name)
          source.instance
        end
      end
    end
  end

  # :nodoc:
  # Sorts names so that each comes after its dependencies, which the block
  # returns. Raises `CycleError`.
  def self.sort(names : Array(String), &dependencies : String -> Array(String)) : Array(String)
    sorted = Set(String).new
    names.each do |root|
      next if sorted.includes?(root)
      # Each entry is a name and its dependencies that are still to be visited.
      path = [{root, dependencies.call(root)}]
      until path.empty?
        name, pending = path.last
        if dependency = pending.shift?
          next if sorted.includes?(dependency)
          if start = path.index { |entry| entry[0] == dependency }
            raise CycleError.new(path[start..].map(&.[0]) << dependency)
          end
          path << {dependency, dependencies.call(dependency)}
        else
          sorted << name
          path.pop
        end
      end
    end
    sorted.to_a
  end
end

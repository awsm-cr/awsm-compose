require "awsm-component-ast"
require "awsm-component-wasm"
require "./errors"
require "./refs"

module Awsm::Compose
  # Declarative dependency graph for composing multiple WebAssembly components
  # into a single self-contained composed component.
  #
  # A `Graph` tracks:
  # - Registered named components (from decoded `ComponentAST::Component` or raw `.wasm` `Bytes`)
  # - Scheduled component instantiations and how their imports are wired (`ExportRef` or `ImportRef`)
  # - Top-level exports exposed by the composed component
  #
  # ## Example
  #
  # ```
  # graph = Awsm::Compose::Graph.new
  # graph.add_component("greeter", greeter_bytes)
  # graph.add_component("app", app_bytes)
  #
  # graph.instantiate("greeter-inst", "greeter")
  # graph.instantiate("app-inst", "app", {
  #   "greet"  => Awsm::Compose::ExportRef.new("greeter-inst", "greet"),
  #   "logger" => Awsm::Compose::ImportRef.new("host-logger"),
  # })
  # graph.export("app-inst", "run")
  #
  # composed_bytes = graph.compose_bytes
  # ```
  class Graph
    # Registered components indexed by component name.
    getter components : Hash(String, Awsm::Component::ComponentAST::Component)

    # Scheduled instantiations indexed by instance name.
    getter instances : Hash(String, InstanceSpec)

    # Ordered list of top-level export specifications for the composed component.
    getter exports : Array(ExportSpec)

    # Creates a new empty composition `Graph`.
    #
    # ```
    # graph = Awsm::Compose::Graph.new
    # graph.components.empty? # => true
    # ```
    def initialize
      @components = {} of String => Awsm::Component::ComponentAST::Component
      @instances = {} of String => InstanceSpec
      @exports = [] of ExportSpec
      @export_names = Set(String).new
    end

    # Registers a `ComponentAST::Component` under `name`.
    #
    # Raises `DuplicateNameError` if a component with `name` is already registered.
    # Returns `self` for method chaining.
    #
    # ```
    # comp = Awsm::Component::ComponentAST::Component.new
    # graph = Awsm::Compose::Graph.new.add_component("empty", comp)
    # ```
    def add_component(name : String, component : Awsm::Component::ComponentAST::Component) : self
      if @components.has_key?(name)
        raise DuplicateNameError.new("component", name)
      end
      @components[name] = component
      self
    end

    # Decodes a binary WebAssembly component from `bytes` via
    # `Awsm::Component::Binary::Parser` and registers it under `name`.
    #
    # Raises `DuplicateNameError` if `name` is already registered, or
    # `Awsm::Component::Binary::ComponentError` / `Awsm::Error::InvalidMagic`
    # if `bytes` is not a valid component binary.
    # Returns `self` for method chaining.
    #
    # ```
    # graph = Awsm::Compose::Graph.new.add_component("app", app_wasm_bytes)
    # ```
    def add_component(name : String, bytes : Bytes) : self
      if @components.has_key?(name)
        raise DuplicateNameError.new("component", name)
      end
      component = Awsm::Component::Binary::Parser.new(bytes).parse
      @components[name] = component
      self
    end

    # Schedules instantiation of the registered component `component_name` as
    # `instance_name` with the given `args` wiring.
    #
    # Each entry in `args` maps an import name on `component_name` to either an
    # `ExportRef` (another instance's export) or an `ImportRef` (a top-level
    # import of the composed component). Any component import not listed in
    # `args` is automatically lifted as a top-level import of the composed
    # component under its original import name.
    #
    # Raises `DuplicateNameError` if `instance_name` is already scheduled, or
    # `MissingComponentError` if `component_name` has not been registered.
    # Returns `self` for method chaining.
    #
    # ```
    # graph.instantiate("app", "app-comp", {
    #   "greet"  => Awsm::Compose::ExportRef.new("greeter", "greet"),
    #   "logger" => Awsm::Compose::ImportRef.new("logger"),
    # })
    # ```
    def instantiate(
      instance_name : String,
      component_name : String,
      args : Hash(String, PlugArg) = {} of String => PlugArg,
    ) : self
      if @instances.has_key?(instance_name)
        raise DuplicateNameError.new("instance", instance_name)
      end
      unless @components.has_key?(component_name)
        raise MissingComponentError.new(component_name)
      end

      @instances[instance_name] = InstanceSpec.new(instance_name, component_name, args.dup)
      self
    end

    # Overload of `#instantiate` accepting a homogeneous `Hash(String, ExportRef)`
    # or `Hash(String, ImportRef)` literal without requiring explicit union type
    # annotations.
    #
    # ```
    # graph.instantiate("app", "app-comp", {
    #   "greet" => Awsm::Compose::ExportRef.new("greeter", "greet"),
    # })
    # ```
    def instantiate(
      instance_name : String,
      component_name : String,
      args : Hash(String, ExportRef) | Hash(String, ImportRef),
    ) : self
      converted = Hash(String, PlugArg).new(initial_capacity: args.size)
      args.each do |key, value|
        converted[key] = value
      end
      instantiate(instance_name, component_name, converted)
    end

    # Re-exports `export_name` from `instance_name` on the composed component,
    # optionally renamed via `as`.
    #
    # Raises `DuplicateNameError` if another export with the same public name
    # has already been scheduled. Returns `self` for method chaining.
    #
    # ```
    # graph.export("app-inst", "run")
    # graph.export("app-inst", "version", as: "app-version")
    # ```
    def export(instance_name : String, export_name : String, as export_as : String? = nil) : self
      public_name = export_as || export_name
      if @export_names.includes?(public_name)
        raise DuplicateNameError.new("export", public_name)
      end
      @export_names.add(public_name)
      @exports << ExportSpec.new(instance_name, export_name, public_name)
      self
    end

    # Re-exports every export declared on `instance_name`'s component under
    # its original export name.
    #
    # Raises `MissingInstanceError` if `instance_name` has not been scheduled,
    # or `DuplicateNameError` if any export name conflicts with an existing
    # top-level export. Returns `self` for method chaining.
    #
    # ```
    # graph.export_all("socket")
    # ```
    def export_all(instance_name : String) : self
      spec = @instances[instance_name]?
      raise MissingInstanceError.new(instance_name) unless spec

      component = @components[spec.component_name]
      component.exports.each do |exp|
        export(instance_name, exp.name)
      end
      self
    end

    # Automatically wires a "socket" component against a list of "plug"
    # components, matching unsatisfied imports to compatible exports by name
    # (similar to `wac plug`).
    #
    # Matching proceeds as follows:
    # 1. Each plug component's exports are indexed by name (first plug wins on ties).
    # 2. Starting from `socket_name`, any import whose name and descriptor kind
    #    match a plug's export is wired to that plug via `ExportRef`.
    # 3. Any plug referenced by the socket (or transitively by another used plug)
    #    has its own imports wired against other plugs in the same way, leaving
    #    unsatisfied imports as top-level imports (`ImportRef`).
    # 4. Unused plugs are omitted from instantiation.
    # 5. All exports of the socket instance are re-exported on the composed component.
    #
    # Raises `MissingComponentError` if `socket_name` or any name in `plug_names`
    # is not registered. Returns `self` for method chaining.
    #
    # ```
    # graph = Awsm::Compose::Graph.new
    # graph.add_component("socket", socket_comp)
    # graph.add_component("plug", plug_comp)
    # graph.auto_wire("socket", ["plug"])
    # composed = graph.compose
    # ```
    def auto_wire(socket_name : String, plug_names : Array(String)) : self
      socket_comp = @components[socket_name]?
      raise MissingComponentError.new(socket_name) unless socket_comp

      plug_names.each do |plug_name|
        raise MissingComponentError.new(plug_name) unless @components.has_key?(plug_name)
      end

      # Index plug exports: export_name => {plug_name, export_kind}
      # First plug exporting a name wins, matching deterministic wac plug precedence.
      plug_exports = {} of String => Tuple(String, UInt8)
      plug_names.each do |plug_name|
        plug_comp = @components[plug_name]
        plug_comp.exports.each do |exp|
          next if plug_exports.has_key?(exp.name)
          plug_exports[exp.name] = {plug_name, export_descriptor_kind(exp.descriptor)}
        end
      end

      # Determine transitively needed plugs starting from socket_name.
      needed_plugs = Set(String).new
      queue = Deque(String).new
      queue << socket_name
      visited = Set(String).new
      visited.add(socket_name)

      while !queue.empty?
        current = queue.shift
        comp = @components[current]
        comp.imports.each do |imp|
          imp_kind = import_descriptor_kind(imp.descriptor)
          if match = plug_exports[imp.name]?
            provider_name, provider_kind = match
            if provider_name != current && provider_kind == imp_kind
              needed_plugs.add(provider_name)
              unless visited.includes?(provider_name)
                visited.add(provider_name)
                queue << provider_name
              end
            end
          end
        end
      end

      # Instantiate needed plugs in deterministic plug_names order.
      plug_names.each do |plug_name|
        next unless needed_plugs.includes?(plug_name)
        plug_comp = @components[plug_name]
        args = {} of String => PlugArg
        plug_comp.imports.each do |imp|
          imp_kind = import_descriptor_kind(imp.descriptor)
          if match = plug_exports[imp.name]?
            provider_name, provider_kind = match
            if provider_name != plug_name && provider_kind == imp_kind
              args[imp.name] = ExportRef.new(provider_name, imp.name)
              next
            end
          end
          args[imp.name] = ImportRef.new(imp.name)
        end
        instantiate(plug_name, plug_name, args)
      end

      # Instantiate the socket wired to plugs and remaining outer imports.
      socket_args = {} of String => PlugArg
      socket_comp.imports.each do |imp|
        imp_kind = import_descriptor_kind(imp.descriptor)
        if match = plug_exports[imp.name]?
          provider_name, provider_kind = match
          if provider_name != socket_name && provider_kind == imp_kind
            socket_args[imp.name] = ExportRef.new(provider_name, imp.name)
            next
          end
        end
        socket_args[imp.name] = ImportRef.new(imp.name)
      end
      instantiate(socket_name, socket_name, socket_args)

      # Re-export all exports of the socket instance.
      export_all(socket_name)
      self
    end

    # Computes a deterministic topological instantiation order for all
    # scheduled instances in the graph.
    #
    # Dependencies (instances referenced via `ExportRef`) appear before any
    # instance that consumes their exports.
    #
    # Raises `MissingInstanceError` if an `ExportRef` targets an unknown
    # instance, or `CycleError` (including the cycle path) if a dependency
    # cycle exists.
    #
    # ```
    # order = graph.topological_order
    # # => ["greeter-inst", "app-inst"]
    # ```
    def topological_order : Array(String)
      # Build adjacency list: consumer => unique ordered list of dependencies
      deps = {} of String => Array(String)
      @instances.each do |inst_name, spec|
        inst_deps = [] of String
        seen = Set(String).new
        spec.args.each_value do |arg|
          if arg.is_a?(ExportRef)
            unless @instances.has_key?(arg.instance_name)
              raise MissingInstanceError.new(arg.instance_name)
            end
            unless seen.includes?(arg.instance_name)
              seen.add(arg.instance_name)
              inst_deps << arg.instance_name
            end
          end
        end
        deps[inst_name] = inst_deps
      end

      # 0 = unvisited, 1 = visiting (on current recursion stack), 2 = visited
      state = {} of String => Int32
      stack = [] of String
      order = [] of String

      @instances.each_key do |inst_name|
        next if state[inst_name]? == 2
        dfs_visit(inst_name, deps, state, stack, order)
      end

      order
    end

    # Validates all component references, instance references, import names,
    # export names, and acyclicity of the wiring graph.
    #
    # Raises one of `MissingComponentError`, `MissingInstanceError`,
    # `MissingImportError`, `MissingExportError`, or `CycleError` on the
    # first violation encountered.
    #
    # ```
    # graph.validate_wiring
    # ```
    def validate_wiring : Nil
      # Verify every instance's component exists and every wired arg is valid
      @instances.each do |inst_name, spec|
        comp = @components[spec.component_name]?
        raise MissingComponentError.new(spec.component_name) unless comp

        import_names = Set(String).new
        comp.imports.each { |imp| import_names.add(imp.name) }

        spec.args.each do |arg_name, arg_target|
          unless import_names.includes?(arg_name)
            raise MissingImportError.new(arg_name, spec.component_name)
          end

          if arg_target.is_a?(ExportRef)
            src_spec = @instances[arg_target.instance_name]?
            raise MissingInstanceError.new(arg_target.instance_name) unless src_spec

            src_comp = @components[src_spec.component_name]
            unless src_comp.exports.any? { |exp| exp.name == arg_target.export_name }
              raise MissingExportError.new(arg_target.instance_name, arg_target.export_name)
            end
          end
        end
      end

      # Verify every scheduled top-level export references a valid instance and export
      @exports.each do |exp_spec|
        src_spec = @instances[exp_spec.instance_name]?
        raise MissingInstanceError.new(exp_spec.instance_name) unless src_spec

        src_comp = @components[src_spec.component_name]
        unless src_comp.exports.any? { |exp| exp.name == exp_spec.export_name }
          raise MissingExportError.new(exp_spec.instance_name, exp_spec.export_name)
        end
      end

      # Verify acyclicity
      topological_order
      nil
    end

    # Compiles this graph into a composed `ComponentAST::Component` via `Composer`.
    #
    # When `validate` is `true` (default), runs `Awsm::Component::Validator` on
    # the resulting component and raises `ValidationError` if any issues are found.
    #
    # ```
    # composed = graph.compose
    # composed.exports.map(&.name) # => ["run"]
    # ```
    def compose(validate : Bool = true) : Awsm::Component::ComponentAST::Component
      Composer.new(self).compose(validate: validate)
    end

    # Compiles this graph and encodes the composed component into `.wasm` `Bytes`.
    #
    # When `validate` is `true` (default), validates the composed AST before
    # encoding to binary.
    #
    # ```
    # bytes = graph.compose_bytes
    # File.write("composed.wasm", bytes)
    # ```
    def compose_bytes(validate : Bool = true) : Bytes
      Composer.new(self).compose_bytes(validate: validate)
    end

    private def dfs_visit(
      node : String,
      deps : Hash(String, Array(String)),
      state : Hash(String, Int32),
      stack : Array(String),
      order : Array(String),
    ) : Nil
      state[node] = 1
      stack << node

      deps[node].each do |dep|
        dep_state = state[dep]? || 0
        if dep_state == 1
          cycle_start = stack.index!(dep)
          cycle_path = stack[cycle_start..] + [dep]
          raise CycleError.new(cycle_path)
        elsif dep_state == 0
          dfs_visit(dep, deps, state, stack, order)
        end
      end

      stack.pop
      state[node] = 2
      order << node
    end

    private def import_descriptor_kind(descriptor : Awsm::Component::ComponentAST::ImportDescriptor) : UInt8
      case descriptor
      when Awsm::Component::ComponentAST::ImportCoreModule
        0x00_u8
      when Awsm::Component::ComponentAST::ImportFunc
        0x01_u8
      when Awsm::Component::ComponentAST::ImportValue
        0x02_u8
      when Awsm::Component::ComponentAST::ImportType
        0x03_u8
      when Awsm::Component::ComponentAST::ImportComponent
        0x04_u8
      when Awsm::Component::ComponentAST::ImportInstance
        0x05_u8
      else
        0x01_u8
      end
    end

    private def export_descriptor_kind(descriptor : Awsm::Component::ComponentAST::ExportDescriptor) : UInt8
      case descriptor
      when Awsm::Component::ComponentAST::ExportCoreModule
        0x00_u8
      when Awsm::Component::ComponentAST::ExportFunc
        0x01_u8
      when Awsm::Component::ComponentAST::ExportValue
        0x02_u8
      when Awsm::Component::ComponentAST::ExportType
        0x03_u8
      when Awsm::Component::ComponentAST::ExportComponent
        0x04_u8
      when Awsm::Component::ComponentAST::ExportInstance
        0x05_u8
      else
        0x01_u8
      end
    end
  end
end

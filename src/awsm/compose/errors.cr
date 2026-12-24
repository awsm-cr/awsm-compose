module Awsm::Compose
  # Base exception class for all WebAssembly component composition errors.
  #
  # All specialized composition errors (`CycleError`, `MissingComponentError`,
  # `MissingInstanceError`, `MissingImportError`, `MissingExportError`,
  # `DuplicateNameError`, and `ValidationError`) inherit from `Error`.
  #
  # ```
  # begin
  #   graph.compose
  # rescue ex : Awsm::Compose::Error
  #   STDERR.puts "Composition failed: #{ex.message}"
  # end
  # ```
  class Error < Exception
  end

  # Raised when a cyclic dependency is detected between component instances
  # in a `Graph`.
  #
  # The `#cycle` getter exposes the ordered list of instance names forming
  # the cycle, starting and ending with the repeated instance name
  # (for example, `["a", "b", "a"]`).
  #
  # ```
  # begin
  #   graph.topological_order
  # rescue ex : Awsm::Compose::CycleError
  #   puts "Cycle: #{ex.cycle.join(" -> ")}"
  # end
  # ```
  class CycleError < Error
    # Ordered list of instance names forming the detected dependency cycle.
    getter cycle : Array(String)

    # Creates a new `CycleError` for the given `cycle` path.
    #
    # ```
    # err = Awsm::Compose::CycleError.new(["a", "b", "a"])
    # err.cycle   # => ["a", "b", "a"]
    # err.message # => "Dependency cycle detected: a -> b -> a"
    # ```
    def initialize(@cycle : Array(String))
      super("Dependency cycle detected: #{@cycle.join(" -> ")}")
    end
  end

  # Raised when a `Graph` operation references a component name that has not
  # been registered via `Graph#add_component`.
  #
  # ```
  # begin
  #   graph.instantiate("app", "unknown")
  # rescue ex : Awsm::Compose::MissingComponentError
  #   puts "Unknown component: #{ex.component_name}"
  # end
  # ```
  class MissingComponentError < Error
    # Name of the unregistered component that was referenced.
    getter component_name : String

    # Creates a new `MissingComponentError` for `component_name`.
    #
    # ```
    # err = Awsm::Compose::MissingComponentError.new("missing")
    # err.component_name # => "missing"
    # ```
    def initialize(@component_name : String)
      super("Unknown component '#{@component_name}'")
    end
  end

  # Raised when wiring or export resolution references an instance name that
  # has not been scheduled via `Graph#instantiate`.
  #
  # ```
  # begin
  #   graph.export("unknown-inst", "run")
  #   graph.compose
  # rescue ex : Awsm::Compose::MissingInstanceError
  #   puts "Unknown instance: #{ex.instance_name}"
  # end
  # ```
  class MissingInstanceError < Error
    # Name of the unknown instance that was referenced.
    getter instance_name : String

    # Creates a new `MissingInstanceError` for `instance_name`.
    #
    # ```
    # err = Awsm::Compose::MissingInstanceError.new("unknown")
    # err.instance_name # => "unknown"
    # ```
    def initialize(@instance_name : String)
      super("Unknown instance '#{@instance_name}'")
    end
  end

  # Raised when an instantiation argument references an import name that does
  # not exist on the target component.
  #
  # ```
  # begin
  #   graph.compose
  # rescue ex : Awsm::Compose::MissingImportError
  #   puts "Missing import '#{ex.import_name}' on '#{ex.component_name}'"
  # end
  # ```
  class MissingImportError < Error
    # Name of the missing import.
    getter import_name : String

    # Optional name of the component where the import was expected.
    getter component_name : String?

    # Creates a new `MissingImportError` for `import_name` and optional `component_name`.
    #
    # ```
    # err = Awsm::Compose::MissingImportError.new("logger", "app")
    # err.import_name    # => "logger"
    # err.component_name # => "app"
    # ```
    def initialize(@import_name : String, @component_name : String? = nil)
      msg = if comp = @component_name
              "Component '#{comp}' does not declare import '#{@import_name}'"
            else
              "Unknown import '#{@import_name}'"
            end
      super(msg)
    end
  end

  # Raised when an `ExportRef` or `Graph#export` references an export name
  # that does not exist on the source instance's component.
  #
  # ```
  # begin
  #   graph.compose
  # rescue ex : Awsm::Compose::MissingExportError
  #   puts "Instance '#{ex.instance_name}' has no export '#{ex.export_name}'"
  # end
  # ```
  class MissingExportError < Error
    # Name of the source instance that was inspected.
    getter instance_name : String

    # Name of the missing export.
    getter export_name : String

    # Creates a new `MissingExportError` for `instance_name` and `export_name`.
    #
    # ```
    # err = Awsm::Compose::MissingExportError.new("greeter", "hello")
    # err.instance_name # => "greeter"
    # err.export_name   # => "hello"
    # ```
    def initialize(@instance_name : String, @export_name : String)
      super("Instance '#{@instance_name}' does not export '#{@export_name}'")
    end
  end

  # Raised when registering a duplicate component name, instance name, or
  # top-level export name in a `Graph`.
  #
  # ```
  # begin
  #   graph.add_component("dup", comp)
  #   graph.add_component("dup", comp)
  # rescue ex : Awsm::Compose::DuplicateNameError
  #   puts "Duplicate #{ex.kind}: #{ex.name}"
  # end
  # ```
  class DuplicateNameError < Error
    # Kind of item that had a duplicate name (e.g. `"component"`, `"instance"`, or `"export"`).
    getter kind : String

    # The duplicated identifier name.
    getter name : String

    # Creates a new `DuplicateNameError` for `kind` and `name`.
    #
    # ```
    # err = Awsm::Compose::DuplicateNameError.new("component", "app")
    # err.kind # => "component"
    # err.name # => "app"
    # ```
    def initialize(@kind : String, @name : String)
      super("Duplicate #{@kind} name '#{@name}'")
    end
  end

  # Raised when `Awsm::Component::Validator` reports one or more semantic
  # validation errors on the composed component.
  #
  # ```
  # begin
  #   graph.compose(validate: true)
  # rescue ex : Awsm::Compose::ValidationError
  #   ex.errors.each { |err| STDERR.puts err }
  # end
  # ```
  class ValidationError < Error
    # List of validation error messages returned by `Awsm::Component::Validator`.
    getter errors : Array(String)

    # Creates a new `ValidationError` wrapping the validator's error messages.
    #
    # ```
    # err = Awsm::Compose::ValidationError.new(["Duplicate export name 'run'"])
    # err.errors # => ["Duplicate export name 'run'"]
    # ```
    def initialize(@errors : Array(String))
      super("Composed component failed validation: #{@errors.join("; ")}")
    end
  end
end

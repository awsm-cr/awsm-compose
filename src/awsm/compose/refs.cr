module Awsm::Compose
  # References a named export produced by another component instance in a `Graph`.
  #
  # Used as a value in `Graph#instantiate` argument hashes to wire one
  # instance's export into another instance's import.
  #
  # ```
  # ref = Awsm::Compose::ExportRef.new("greeter", "greet")
  # ref.instance_name # => "greeter"
  # ref.export_name   # => "greet"
  # ```
  struct ExportRef
    # Name of the instance exporting the item.
    getter instance_name : String

    # Name of the exported item on `#instance_name`.
    getter export_name : String

    # Creates a new `ExportRef` targeting `export_name` on `instance_name`.
    #
    # ```
    # ref = Awsm::Compose::ExportRef.new("math", "add")
    # ```
    def initialize(@instance_name : String, @export_name : String)
    end
  end

  # References a top-level import of the composed output component.
  #
  # Used as a value in `Graph#instantiate` argument hashes to forward a
  # top-level composed-component import into a nested instance's import,
  # optionally under a different external name.
  #
  # ```
  # ref = Awsm::Compose::ImportRef.new("wasi:cli/stdout")
  # ref.import_name # => "wasi:cli/stdout"
  # ```
  struct ImportRef
    # Name of the top-level import on the composed component.
    getter import_name : String

    # Creates a new `ImportRef` targeting top-level import `import_name`.
    #
    # ```
    # ref = Awsm::Compose::ImportRef.new("logger")
    # ```
    def initialize(@import_name : String)
    end
  end

  # Union of valid argument sources when wiring a component instantiation in a `Graph`.
  #
  # An instantiation argument can be satisfied either by another instance's
  # export (`ExportRef`) or by a top-level import of the composed component
  # (`ImportRef`).
  #
  # ```
  # args = {
  #   "greeter" => Awsm::Compose::ExportRef.new("greeter-inst", "greet"),
  #   "logger"  => Awsm::Compose::ImportRef.new("host-logger"),
  # } of String => Awsm::Compose::PlugArg
  # ```
  alias PlugArg = ExportRef | ImportRef

  # Describes a scheduled component instantiation within a `Graph`.
  #
  # ```
  # spec = Awsm::Compose::InstanceSpec.new("app", "app-component", {} of String => Awsm::Compose::PlugArg)
  # spec.name           # => "app"
  # spec.component_name # => "app-component"
  # ```
  struct InstanceSpec
    # Unique instance name within the composition graph.
    getter name : String

    # Registered component name to instantiate.
    getter component_name : String

    # Mapping of component import names to `PlugArg` wiring targets.
    getter args : Hash(String, PlugArg)

    # Creates a new `InstanceSpec`.
    #
    # ```
    # spec = Awsm::Compose::InstanceSpec.new("svc", "svc-comp", {} of String => Awsm::Compose::PlugArg)
    # ```
    def initialize(
      @name : String,
      @component_name : String,
      @args : Hash(String, PlugArg) = {} of String => PlugArg,
    )
    end
  end

  # Describes an item re-exported from a component instance onto the composed
  # output component.
  #
  # ```
  # spec = Awsm::Compose::ExportSpec.new("app", "run", "main")
  # spec.instance_name # => "app"
  # spec.export_name   # => "run"
  # spec.export_as     # => "main"
  # ```
  struct ExportSpec
    # Name of the instance from which the export is taken.
    getter instance_name : String

    # Original export name on `#instance_name`.
    getter export_name : String

    # Public export name exposed by the composed component.
    getter export_as : String

    # Creates a new `ExportSpec`.
    #
    # ```
    # spec = Awsm::Compose::ExportSpec.new("app", "run", "run")
    # ```
    def initialize(@instance_name : String, @export_name : String, @export_as : String)
    end
  end
end

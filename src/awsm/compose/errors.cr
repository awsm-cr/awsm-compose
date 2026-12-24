module Awsm::Compose
  # Base of all errors about a composition.
  class Error < ::Awsm::Error::Base
  end

  # Instances, or the imports of the composed component, depend on each other.
  class CycleError < Error
    # The names involved; the first is repeated at the end.
    getter cycle : Array(String)

    def initialize(@cycle : Array(String))
      super("dependency cycle: #{@cycle.join(" -> ")}")
    end
  end

  # No component of this name was added to the graph.
  class MissingComponentError < Error
    def initialize(name : String)
      super("component `#{name}` was not added to the graph")
    end
  end

  # No instance of this name is part of the graph.
  class MissingInstanceError < Error
    def initialize(name : String)
      super("instance `#{name}` is not part of the graph")
    end
  end

  # An argument was given for something that a component does not import.
  class MissingImportError < Error
    def initialize(name : String, component : String)
      super("component `#{component}` has no import `#{name}`")
    end
  end

  # An instance does not export what is asked of it.
  class MissingExportError < Error
    def initialize(name : String, instance : String)
      super("instance `#{instance}` has no export `#{name}`")
    end
  end

  # A name was used twice.
  class DuplicateNameError < Error
    def initialize(kind : String, name : String)
      super("#{kind} `#{name}` is already defined")
    end
  end

  # Something supplied for an import is not of the required type, or instances
  # sharing an import need it to be of different types.
  class ImportMismatchError < Error
  end
end

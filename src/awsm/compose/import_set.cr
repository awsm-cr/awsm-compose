module Awsm::Compose
  # :nodoc:
  # The imports of the composed component, each of which may serve several
  # instances.
  #
  # Components usually declare only the parts of an interface that they use, so an
  # import shared by several instances needs the parts that any of them uses.
  class ImportSet
    private alias AST = Component::AST
    private alias Types = Component::Types

    # What an instance expects of an import. `subtyping` knows what the types
    # imported by that instance are in the composed component.
    record Need, name : AST::ExternName, type : Types::Entity, subtyping : Component::Subtyping, instance : String

    @needs = {} of String => Array(Need)

    # For the imported types of each instance, the import they come from.
    @origins = {} of String => {Hash(Types::ValueType, String), Hash(Types::ResourceType, String)}

    def add(name : String, need : Need) : Nil
      (@needs[name] ||= [] of Need) << need
      value_types, resources = @origins[need.instance] ||= { {} of Types::ValueType => String, {} of Types::ResourceType => String }
      value_types.compare_by_identity
      each_introduced(need.type) do |type|
        case type
        when Types::ValueType    then value_types[type] = name
        when Types::ResourceType then resources[type] ||= name
        end
      end
    end

    private def each_introduced(entity : Types::Entity, & : Types::AnyType ->) : Nil
      entities = entity.is_a?(Types::InstanceType) ? entity.exports.values : [entity]
      entities.each { |item| yield item.type if item.is_a?(Types::TypeEntity) }
    end

    # Yields the name and type of each import, such that types come before their
    # uses. The type refers to types yielded before by what the block added to
    # each need's `subtyping`.
    def each(& : String, Types::Entity, Array(Need) ->) : Nil
      Compose.sort(@needs.keys) { |name| dependencies(name) }.each do |name|
        needs = @needs[name]
        yield name, merge(name, needs), needs
      end
    end

    # The other imports whose types an import refers to.
    private def dependencies(name : String) : Array(String)
      found = Set(String).new
      @needs[name].each do |need|
        value_types, resources = @origins[need.instance]
        Types.free_resources(need.type).each { |type| resources[type]?.try { |origin| found << origin } }
        visited = Set(Types::ValueType).new.compare_by_identity
        each_value_type(need.type) { |type| collect(type, value_types, visited, found) }
      end
      found.delete(name)
      found.to_a
    end

    private def collect(type : Types::ValueType, origins, visited, found) : Nil
      return unless visited.add?(type)
      origins[type]?.try { |origin| found << origin }
      type.each_child { |child| collect(child, origins, visited, found) }
    end

    private def each_value_type(entity : Types::Entity, &block : Types::ValueType ->) : Nil
      case entity
      when Types::FuncType
        entity.params.each { |param| block.call(param.type) }
        entity.result.try { |type| block.call(type) }
      when Types::ValueEntity  then block.call(entity.type)
      when Types::TypeEntity   then entity.type.as?(Types::ValueType).try { |type| block.call(type) }
      when Types::InstanceType then entity.exports.each_value { |export| each_value_type(export, &block) }
      end
    end

    # The type that satisfies all needs, with types of the composed component.
    private def merge(name : String, needs : Array(Need)) : Types::Entity
      first = needs.first
      return Types.substitute(first.type, first.subtyping.substitution(keep_aliases: true)) unless needs.all?(&.type.is_a?(Types::InstanceType))
      exports = {} of String => Types::Entity
      names = {} of String => AST::ExternName
      needs.each do |need|
        names = need.type.as(Types::InstanceType).export_names.merge(names)
        # What this finds out about types is about the merged type only.
        subtyping = need.subtyping.fork
        need.type.as(Types::InstanceType).exports.each do |export, type|
          merged = exports[export] ||= Types.substitute(type, subtyping.substitution(keep_aliases: true))
          Compose.check(subtyping, merged, type, "instances need different types of import `#{name}`: export `#{export}`")
        end
      end
      Types::InstanceType.new(exports, export_names: names)
    end
  end

  # :nodoc:
  # Checks a type, adding context to the error.
  def self.check(subtyping : Component::Subtyping, actual : Component::Types::Entity, expected : Component::Types::Entity, context : String) : Nil
    subtyping.check(actual, expected)
  rescue ex : ::Awsm::Error::ValidationError
    raise ImportMismatchError.new("#{context}: #{ex.message}")
  end
end

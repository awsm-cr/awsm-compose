module Awsm::Compose
  # An index space of types, in which resolved types can be described.
  #
  # Types that have a name there, or in an enclosing space, are referred to by it;
  # others are defined as needed. Value types are told apart by identity, since
  # equal types can have different names.
  #
  # :nodoc:
  abstract class TypeSpace
    alias AST = Component::AST
    alias Types = Component::Types

    getter parent : TypeSpace?
    @value_types = {} of Types::ValueType => UInt32
    @resources = {} of Types::ResourceType => UInt32

    # Types that can be aliased from an instance: its index and their names.
    @exported_value_types = {} of Types::ValueType => {UInt32, String}
    @exported_resources = {} of Types::ResourceType => {UInt32, String}

    def initialize(@parent : TypeSpace? = nil)
      @value_types.compare_by_identity
      @exported_value_types.compare_by_identity
    end

    # Adds a definition that introduces one type, and returns its index.
    protected abstract def define(definition : AST::TypeDef | AST::ExportAlias | AST::OuterAlias) : UInt32

    # Makes a type known under an index.
    def bind(type : Types::AnyType, index : UInt32) : Nil
      case type
      when Types::ValueType    then @value_types[type] = index
      when Types::ResourceType then @resources[type] = index
      end
    end

    # Makes the types exported by an instance known.
    def bind(instance : UInt32, type : Types::InstanceType) : Nil
      type.exports.each do |name, entity|
        next unless entity.is_a?(Types::TypeEntity)
        case exported = entity.type
        when Types::ValueType    then @exported_value_types[exported] = {instance, name}
        when Types::ResourceType then @exported_resources[exported] ||= {instance, name}
        end
      end
    end

    # The index of a type with a name in this space.
    protected def find_local(type : Types::ValueType | Types::ResourceType) : UInt32?
      index, export = type.is_a?(Types::ValueType) ? {@value_types[type]?, @exported_value_types[type]?} : {@resources[type]?, @exported_resources[type]?}
      return index if index || export.nil?
      define(AST::ExportAlias.new(AST::Sort::Type, *export)).tap { |alias_index| bind(type, alias_index) }
    end

    # The index of a type with a name in this or an enclosing space.
    private def find(type : Types::ValueType | Types::ResourceType) : UInt32?
      local = find_local(type)
      return local if local
      space = @parent
      count = 1_u32
      while space
        if index = space.find_local(type)
          return define(AST::OuterAlias.new(AST::Sort::Type, count, index)).tap { |alias_index| bind(type, alias_index) }
        end
        space = space.parent
        count += 1
      end
    end

    # A reference to a value type.
    def value_type(type : Types::ValueType) : AST::ValType
      find(type) || type.as?(Types::PrimitiveType).try(&.kind) || define(AST::TypeDef.new(definition(type))).tap { |index| bind(type, index) }
    end

    private def value_type(type : Nil) : Nil
    end

    private def resource(type : Types::ResourceType) : UInt32
      find(type) || raise Error.new("resource type `#{type}` belongs to another instance and has no name in the composed component")
    end

    private def definition(type : Types::ValueType) : AST::DefinedValType
      case type
      when Types::PrimitiveType then type.kind
      when Types::RecordType    then AST::RecordDef.new(fields(type.fields))
      when Types::UnionType     then AST::UnionDef.new(fields(type.cases))
      when Types::VariantType   then AST::VariantDef.new(type.cases.map { |item| AST::Case.new(item.name, value_type(item.type)) })
      when Types::ListType      then AST::ListDef.new(value_type(type.element), type.length)
      when Types::MapType       then AST::MapDef.new(value_type(type.key), value_type(type.value))
      when Types::TupleType     then AST::TupleDef.new(type.types.map { |item| value_type(item).as(AST::ValType) })
      when Types::FlagsType     then AST::FlagsDef.new(type.labels)
      when Types::EnumType      then AST::EnumDef.new(type.labels)
      when Types::OptionType    then AST::OptionDef.new(value_type(type.type))
      when Types::ResultType    then AST::ResultDef.new(value_type(type.ok), value_type(type.error))
      when Types::OwnType       then AST::OwnDef.new(resource(type.resource))
      when Types::BorrowType    then AST::BorrowDef.new(resource(type.resource))
      when Types::StreamType    then AST::StreamDef.new(value_type(type.element))
      else                           AST::FutureDef.new(value_type(type.as(Types::FutureType).element))
      end
    end

    private def fields(fields : Array(Types::Field)) : Array(AST::Field)
      fields.map { |field| AST::Field.new(field.name, value_type(field.type)) }
    end

    private def func_type(type : Types::FuncType) : UInt32
      params = fields(type.params)
      define(AST::TypeDef.new(AST::FuncTypeDef.new(params, value_type(type.result), type.async?)))
    end

    private def instance_type(type : Types::InstanceType) : UInt32
      space = DeclarationSpace.new(self)
      type.exports.each { |name, entity| space.export(name, entity) }
      define(AST::TypeDef.new(AST::ScopeTypeDef.new(:instance, space.declarations)))
    end

    private def component_type(type : Types::ComponentType) : UInt32
      space = DeclarationSpace.new(self)
      type.imports.each { |name, entity| space.import(name, entity) }
      type.exports.each { |name, entity| space.export(name, entity) }
      define(AST::TypeDef.new(AST::ScopeTypeDef.new(:component, space.declarations)))
    end

    # Describes the type of an import or export. A resource type without a name is
    # taken to be introduced by it.
    def extern_type(entity : Types::Entity) : AST::ExternType
      case entity
      in Types::FuncType       then AST::FuncExtern.new(func_type(entity))
      in Types::InstanceType   then AST::InstanceExtern.new(instance_type(entity))
      in Types::ComponentType  then AST::ComponentExtern.new(component_type(entity))
      in Types::ValueEntity    then AST::ValueExtern.new(AST::ValueBound.new(nil, value_type(entity.type)))
      in Types::CoreModuleType then raise Error.new("imports of core modules cannot be passed on to the composed component")
      in Types::TypeEntity
        index = case type = entity.type
                in Types::ResourceType  then find(type)
                in Types::ValueType     then type.alias_of.try { |original| find(original) } || define(AST::TypeDef.new(definition(type)))
                in Types::FuncType      then func_type(type)
                in Types::InstanceType  then instance_type(type)
                in Types::ComponentType then component_type(type)
                end
        AST::TypeExtern.new(AST::TypeBound.new(index))
      end
    end
  end

  # The inside of an instance or component type.
  #
  # :nodoc:
  class DeclarationSpace < TypeSpace
    getter declarations = [] of AST::Declaration
    @types = 0_u32
    @instances = 0_u32

    protected def define(definition : AST::TypeDef | AST::ExportAlias | AST::OuterAlias) : UInt32
      @declarations << definition
      @types += 1
      @types - 1
    end

    def import(name : String, entity : Types::Entity) : Nil
      @declarations << AST::ImportDecl.new(AST::ExternName.new(name), extern_type(entity))
      introduce(entity)
    end

    def export(name : String, entity : Types::Entity) : Nil
      @declarations << AST::ExportDecl.new(AST::ExternName.new(name), extern_type(entity))
      introduce(entity)
    end

    private def introduce(entity : Types::Entity) : Nil
      case entity
      when Types::TypeEntity
        bind(entity.type, @types)
        @types += 1
      when Types::InstanceType
        bind(@instances, entity)
        @instances += 1
      end
    end
  end

  # The types of the composed component itself.
  #
  # :nodoc:
  class ComponentSpace < TypeSpace
    def initialize(@builder : Component::Builder)
      super(nil)
    end

    protected def define(definition : AST::TypeDef | AST::ExportAlias | AST::OuterAlias) : UInt32
      @builder.add(definition)
      @builder.last(:type)
    end
  end
end

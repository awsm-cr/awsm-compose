module Awsm::Compose
  # :nodoc:
  # An index space of types, in which resolved types can be described.
  #
  # Types that have a name there, or in an enclosing space, are referred to by it;
  # others are defined as needed. Value types are told apart by identity, since
  # equal types can have different names.
  abstract class TypeSpace
    alias AST = Component::AST
    alias Types = Component::Types

    # What is known about resource types. One resource can have several names, each
    # with a type of its own, and its methods must use the one they are named after.
    private class ResourceNames(T)
      @by_name = {} of Types::ResourceType => T
      @by_resource = {} of Types::ResourceType => T

      def initialize
        @by_name.compare_by_identity
      end

      # The first name of a resource also stands for those that are not known.
      def add(type : Types::ResourceType, value : T) : Nil
        @by_name[type] = value
        @by_resource[type] ||= value
      end

      def []?(type : Types::ResourceType) : T?
        @by_name[type]? || @by_resource[type]?
      end
    end

    getter parent : TypeSpace?
    @value_types = {} of Types::ValueType => UInt32
    @resources = ResourceNames(UInt32).new

    # Where a type is exported: an instance, the names of instances in it that lead
    # to the type, and its name.
    private record Path, instance : UInt32, inner : Array(String), name : String

    # Types that can be aliased from an instance.
    @exported_value_types = {} of Types::ValueType => Path
    @exported_resources = ResourceNames(Path).new

    # Definitions and references that describing types may take in all. The type of
    # an instance is written out wherever it is used, so a few bytes can stand for
    # gigabytes.
    private MAX_DEFINITIONS = 200_000

    @definitions = 0

    # Accounts for one definition or reference in this or an inner space.
    protected def count_definition : Nil
      if parent = @parent
        return parent.count_definition
      end
      @definitions += 1
      raise Error.new("the types of the composed component are too large when written out") if @definitions > MAX_DEFINITIONS
    end

    def initialize(@parent : TypeSpace? = nil)
      @value_types.compare_by_identity
      @exported_value_types.compare_by_identity
    end

    # Adds a definition that introduces one type, and returns its index.
    protected abstract def define(definition : AST::TypeDef | AST::ExportAlias | AST::OuterAlias) : UInt32

    # Adds an alias of an instance that another one exports, and returns its index.
    protected abstract def define_instance(definition : AST::ExportAlias) : UInt32

    # Adds the type of a core module, and returns its index.
    protected abstract def define_core(definition : AST::CoreTypeDef) : UInt32

    # Makes a type known under an index.
    def bind(type : Types::AnyType, index : UInt32) : Nil
      case type
      when Types::ValueType    then @value_types[type] = index
      when Types::ResourceType then @resources.add(type, index)
      end
    end

    # Makes the types exported by an instance, and by instances in it, known.
    def bind(instance : UInt32, type : Types::InstanceType, inner : Array(String) = [] of String) : Nil
      type.exports.each do |name, entity|
        next unless entity.is_a?(Types::TypeEntity)
        path = Path.new(instance, inner, name)
        case exported = entity.type
        when Types::ValueType    then @exported_value_types[exported] = path
        when Types::ResourceType then @exported_resources.add(exported, path)
        end
      end
      type.exports.each { |name, entity| bind(instance, entity, inner + [name]) if entity.is_a?(Types::InstanceType) }
    end

    # The index of a type with a name in this space.
    protected def find_local(type : Types::ValueType | Types::ResourceType) : UInt32?
      index, path = type.is_a?(Types::ValueType) ? {@value_types[type]?, @exported_value_types[type]?} : {@resources[type]?, @exported_resources[type]?}
      return index if index || path.nil?
      instance = path.inner.reduce(path.instance) { |outer, name| define_instance(AST::ExportAlias.new(AST::Sort::Instance, outer, name)) }
      define(AST::ExportAlias.new(AST::Sort::Type, instance, path.name)).tap { |alias_index| bind(type, alias_index) }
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
      count_definition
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
      type.exports.each { |name, entity| space.export(type.export_names[name]? || AST::ExternName.new(name), entity) }
      define(AST::TypeDef.new(AST::ScopeTypeDef.new(:instance, space.declarations)))
    end

    private def component_type(type : Types::ComponentType) : UInt32
      space = DeclarationSpace.new(self)
      type.imports.each { |name, entity| space.import(type.import_names[name]? || AST::ExternName.new(name), entity) }
      type.exports.each { |name, entity| space.export(type.export_names[name]? || AST::ExternName.new(name), entity) }
      define(AST::TypeDef.new(AST::ScopeTypeDef.new(:component, space.declarations)))
    end

    private def core_module_type(type : Types::CoreModuleType) : UInt32
      declarations = [] of AST::CoreModuleDecl
      section = type.types.section
      (section.size + type.imports.size + type.exports.size).times { count_definition }
      section.groups.each { |group| declarations << AST::CoreRecGroup.new(group.map { |index| section[index] }) }
      type.imports.each { |module_name, name, entity| declarations << AST::CoreImportDecl.new(module_name, name, entity.type) }
      type.exports.each { |name, entity| declarations << AST::CoreExportDecl.new(name, entity.type) }
      define_core(AST::CoreTypeDef.new(AST::CoreModuleType.new(declarations)))
    end

    # Defines a type again, in terms of the types that have a name now.
    def redefine(type : Types::ValueType) : UInt32
      define(AST::TypeDef.new(definition(type)))
    end

    # Describes the type of an import or export. A resource type without a name is
    # taken to be introduced by it.
    def extern_type(entity : Types::Entity) : AST::ExternType
      case entity
      in Types::FuncType       then AST::FuncExtern.new(func_type(entity))
      in Types::InstanceType   then AST::InstanceExtern.new(instance_type(entity))
      in Types::ComponentType  then AST::ComponentExtern.new(component_type(entity))
      in Types::ValueEntity    then AST::ValueExtern.new(AST::ValueBound.new(nil, value_type(entity.type)))
      in Types::CoreModuleType then AST::CoreModuleExtern.new(core_module_type(entity))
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

  # :nodoc:
  # The inside of an instance or component type.
  class DeclarationSpace < TypeSpace
    getter declarations = [] of AST::Declaration
    @types = 0_u32
    @core_types = 0_u32
    @instances = 0_u32

    protected def define_instance(definition : AST::ExportAlias) : UInt32
      count_definition
      @declarations << definition
      @instances += 1
      @instances - 1
    end

    protected def define_core(definition : AST::CoreTypeDef) : UInt32
      count_definition
      @declarations << definition
      @core_types += 1
      @core_types - 1
    end

    protected def define(definition : AST::TypeDef | AST::ExportAlias | AST::OuterAlias) : UInt32
      count_definition
      @declarations << definition
      @types += 1
      @types - 1
    end

    def import(name : AST::ExternName, entity : Types::Entity) : Nil
      @declarations << AST::ImportDecl.new(name, extern_type(entity))
      introduce(entity)
    end

    def export(name : AST::ExternName, entity : Types::Entity) : Nil
      @declarations << AST::ExportDecl.new(name, extern_type(entity))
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

  # :nodoc:
  # The types of the composed component itself.
  class ComponentSpace < TypeSpace
    def initialize(@builder : Component::Builder)
      super(nil)
    end

    protected def define_instance(definition : AST::ExportAlias) : UInt32
      count_definition
      @builder.add(definition)
      @builder.last(:instance)
    end

    protected def define_core(definition : AST::CoreTypeDef) : UInt32
      count_definition
      @builder << definition
      @builder.last_core_type
    end

    protected def define(definition : AST::TypeDef | AST::ExportAlias | AST::OuterAlias) : UInt32
      count_definition
      @builder.add(definition)
      @builder.last(:type)
    end
  end
end

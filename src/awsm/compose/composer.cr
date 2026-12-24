module Awsm::Compose
  # Turns a graph into a component that contains the instantiated components.
  #
  # :nodoc:
  class Composer
    private alias AST = Component::AST
    private alias Types = Component::Types

    # Something in the composed component and its type.
    private record Item, target : AST::SortIndex, type : Types::Entity

    @builder = Component::Builder.new
    @space : ComponentSpace
    @components = {} of String => UInt32
    @imports = {} of String => Item
    @instances = {} of String => {UInt32, Types::InstanceType}
    @aliases = {} of ExportRef => Item

    def initialize(@graph : Graph)
      @space = ComponentSpace.new(@builder)
    end

    def compose : AST::Component
      order = @graph.instantiation_order
      subtypings = order.to_h { |name| {name, Component::Subtyping.new(@graph.type_of(name).imported_resources)} }
      import(order, subtypings)
      order.each { |name| instantiate(name, subtypings[name]) }
      @graph.exports.each { |export| export(export) }
      @builder.finish.component
    end

    private def import(order : Array(String), subtypings) : Nil
      imports = ImportSet.new
      order.each do |instance|
        spec = @graph.instances[instance]
        names = @graph.components[spec.component].component.imports.to_h { |import| {import.name.name, import.name} }
        @graph.type_of(instance).imports.each do |name, type|
          source = spec.sources[name]?
          next if source.is_a?(ExportRef)
          renamed = source ? AST::ExternName.new(source.name) : names[name]
          imports.add(renamed.name, ImportSet::Need.new(renamed, type, subtypings[instance], instance))
        end
      end
      imports.each do |name, type, needs|
        actual = @builder.add(AST::Import.new(needs.first.name, @space.extern_type(type))).as(Types::Entity)
        @imports[name] = introduce(actual)
        needs.each { |need| Compose.check(need.subtyping, actual, need.type, "import `#{name}` of instance `#{need.instance}`") }
      end
    end

    # Records the item that was imported or exported last.
    private def introduce(type : Types::Entity) : Item
      sort = Types.sort(type).as(AST::Sort)
      index = @builder.last(sort)
      case type
      when Types::InstanceType then @space.bind(index, type)
      when Types::TypeEntity   then @space.bind(type.type, index)
      end
      Item.new(AST::SortIndex.new(sort, index), type)
    end

    private def instantiate(name : String, subtyping : Component::Subtyping) : Nil
      spec = @graph.instances[name]
      args = @graph.type_of(name).imports.map do |import, expected|
        case source = spec.sources[import]?
        in ExportRef then item = alias_export(source)
        in ImportRef then item = @imports[source.name]
        in Nil       then item = @imports[import]
        end
        Compose.check(subtyping, item.type, expected, "import `#{import}` of instance `#{name}`")
        AST::InstantiateArg.new(import, item.target)
      end
      type = @builder.add(AST::Instantiate.new(component(spec.component), args)).as(Types::InstanceType)
      @instances[name] = {@builder.last(:instance), type}
    end

    # Embeds a component when it is first used.
    private def component(name : String) : UInt32
      @components.fetch(name) do
        @builder << @graph.components[name].component
        @components[name] = @builder.last(:component)
      end
    end

    private def alias_export(ref : ExportRef) : Item
      @aliases.fetch(ref) do
        instance, type = @instances[ref.instance]
        entity = type.exports[ref.name]
        sort = Types.sort(entity)
        raise Error.new("core module `#{ref.name}` cannot be passed between instances") unless sort.is_a?(AST::Sort)
        @builder << AST::ExportAlias.new(sort, instance, ref.name)
        @aliases[ref] = Item.new(AST::SortIndex.new(sort, @builder.last(sort)), entity)
      end
    end

    # A function's type is stated in terms of the types exported before, since
    # the instance's own types have no name outside of the composed component.
    private def export(export : Graph::Export) : Nil
      item = alias_export(export.source)
      type = item.type
      ascribed = type.is_a?(Types::FuncType) ? @space.extern_type(type) : nil
      introduced = @builder.add(AST::Export.new(AST::ExternName.new(export.name), item.target, ascribed)).as(Types::Entity)
      exported = introduce(introduced)
      @space.bind(type.type, exported.target.index) if type.is_a?(Types::TypeEntity)
    end
  end
end

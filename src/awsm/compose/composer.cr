require "awsm-component-ast"
require "awsm-component-wasm"
require "awsm-component-validator"
require "./errors"
require "./refs"
require "./graph"

module Awsm::Compose
  # Compiles a `Graph` into a self-contained composed `ComponentAST::Component`
  # and encodes it to WebAssembly Component Model binary format.
  #
  # The generated composed component contains:
  # - Outer `Import` sections (and copied `Type` definitions) for remaining
  #   unresolved imports
  # - Embedded `Component` sections for each referenced component
  # - `Instance` sections in topological order, passing `InstantiationArg`s
  #   wired via `InstanceExportAlias` or outer imports
  # - Outer `Alias` and `Export` sections exposing the requested exports
  #
  # ## Example
  #
  # ```
  # composer = Awsm::Compose::Composer.new(graph)
  # composed_ast = composer.compose(validate: true)
  # composed_bytes = composer.compose_bytes(validate: true)
  # ```
  class Composer
    # The `Graph` being compiled by this composer.
    getter graph : Graph

    # Creates a new `Composer` for the given `graph`.
    #
    # ```
    # composer = Awsm::Compose::Composer.new(graph)
    # ```
    def initialize(@graph : Graph)
    end

    # Compiles `#graph` into a composed `ComponentAST::Component`.
    #
    # Validates graph wiring, topologically sorts all instantiations, emits
    # nested components, outer imports, instance export aliases, instantiations,
    # and re-exports. When `validate` is `true` (default), runs
    # `Awsm::Component::Validator` on the composed component and raises
    # `ValidationError` if validation fails.
    #
    # ```
    # composed = Awsm::Compose::Composer.new(graph).compose
    # composed.components.size # => 2
    # ```
    def compose(validate : Bool = true) : Awsm::Component::ComponentAST::Component
      @graph.validate_wiring
      order = @graph.topological_order

      composed = Awsm::Component::ComponentAST::Component.new

      # 1. Embed each component referenced by at least one scheduled instance
      comp_indices = {} of String => UInt32
      order.each do |inst_name|
        spec = @graph.instances[inst_name]
        unless comp_indices.has_key?(spec.component_name)
          comp_indices[spec.component_name] = composed.components.size.to_u32
          composed.components << @graph.components[spec.component_name]
        end
      end

      # Track index spaces for outer imports & aliased items (keyed by sort byte 0x00..0x05)
      space_counts = Hash(UInt8, UInt32).new(0_u32)
      # Deduplicated outer imports: import_name => {kind_byte, index}
      outer_imports = {} of String => Tuple(UInt8, UInt32)
      # Deduplicated instance export aliases: {instance_idx, export_name} => {kind_byte, index}
      aliased_exports = {} of Tuple(UInt32, String) => Tuple(UInt8, UInt32)
      # Mapping of graph instance name => composed.instances index
      instance_indices = {} of String => UInt32

      # 2. Emit instances in topological order
      order.each do |inst_name|
        spec = @graph.instances[inst_name]
        child_comp = @graph.components[spec.component_name]
        comp_idx = comp_indices[spec.component_name]

        inst_args = [] of Awsm::Component::ComponentAST::InstantiationArg

        child_comp.imports.each do |child_imp|
          wiring = spec.args[child_imp.name]? || ImportRef.new(child_imp.name)

          case wiring
          when ExportRef
            src_inst_idx = instance_indices[wiring.instance_name]
            src_spec = @graph.instances[wiring.instance_name]
            src_comp = @graph.components[src_spec.component_name]
            src_export = src_comp.exports.find! { |e| e.name == wiring.export_name }

            arg_kind, arg_idx = ensure_instance_export_alias(
              composed,
              aliased_exports,
              space_counts,
              src_inst_idx,
              src_export
            )
            inst_args << Awsm::Component::ComponentAST::InstantiationArg.new(
              child_imp.name,
              arg_kind,
              arg_idx
            )
          when ImportRef
            arg_kind, arg_idx = ensure_outer_import(
              composed,
              outer_imports,
              space_counts,
              wiring.import_name,
              child_imp,
              child_comp
            )
            inst_args << Awsm::Component::ComponentAST::InstantiationArg.new(
              child_imp.name,
              arg_kind,
              arg_idx
            )
          end
        end

        inst_idx = composed.instances.size.to_u32
        composed.instances << Awsm::Component::ComponentAST::Instance.new(
          Awsm::Component::ComponentAST::ComponentInstantiation.new(comp_idx, inst_args)
        )
        instance_indices[inst_name] = inst_idx
      end

      # 3. Emit outer aliases and re-exports
      @graph.exports.each do |exp_spec|
        src_inst_idx = instance_indices[exp_spec.instance_name]
        src_spec = @graph.instances[exp_spec.instance_name]
        src_comp = @graph.components[src_spec.component_name]
        src_export = src_comp.exports.find! { |e| e.name == exp_spec.export_name }

        # Emit instance export alias so the composed binary records the export provenance
        ensure_instance_export_alias(
          composed,
          aliased_exports,
          space_counts,
          src_inst_idx,
          src_export
        )

        # Emit the top-level export descriptor with valid section indices
        export_desc = build_outer_export_descriptor(composed, src_inst_idx, src_comp, src_export)
        composed.exports << Awsm::Component::ComponentAST::Export.new(
          exp_spec.export_as,
          export_desc
        )
      end

      # 4. Optionally validate with awsm-component-validator
      if validate
        validator = Awsm::Component::Validator.new(composed)
        unless validator.validate
          raise ValidationError.new(validator.errors.dup)
        end
      end

      composed
    end

    # Compiles `#graph` and encodes the resulting composed component into a
    # WebAssembly Component Model binary `Bytes` slice.
    #
    # When `validate` is `true` (default), validates the composed AST before
    # binary encoding.
    #
    # ```
    # bytes = Awsm::Compose::Composer.new(graph).compose_bytes
    # ```
    def compose_bytes(validate : Bool = true) : Bytes
      composed = compose(validate: validate)
      Awsm::Component::Binary::Encoder.encode(composed)
    end

    private def ensure_instance_export_alias(
      composed : Awsm::Component::ComponentAST::Component,
      aliased_exports : Hash(Tuple(UInt32, String), Tuple(UInt8, UInt32)),
      space_counts : Hash(UInt8, UInt32),
      src_inst_idx : UInt32,
      src_export : Awsm::Component::ComponentAST::Export,
    ) : Tuple(UInt8, UInt32)
      key = {src_inst_idx, src_export.name}
      if existing = aliased_exports[key]?
        return existing
      end

      kind_byte, alias_kind = export_kind_info(src_export.descriptor)
      composed.aliases << Awsm::Component::ComponentAST::Alias.new(
        Awsm::Component::ComponentAST::InstanceExportAlias.new(
          src_inst_idx,
          alias_kind,
          src_export.name
        )
      )

      idx = space_counts[kind_byte]
      space_counts[kind_byte] = idx + 1_u32
      result = {kind_byte, idx}
      aliased_exports[key] = result
      result
    end

    private def ensure_outer_import(
      composed : Awsm::Component::ComponentAST::Component,
      outer_imports : Hash(String, Tuple(UInt8, UInt32)),
      space_counts : Hash(UInt8, UInt32),
      outer_name : String,
      child_imp : Awsm::Component::ComponentAST::Import,
      child_comp : Awsm::Component::ComponentAST::Component,
    ) : Tuple(UInt8, UInt32)
      if existing = outer_imports[outer_name]?
        return existing
      end

      kind_byte, remapped_desc = remap_import_descriptor(composed, child_imp.descriptor, child_comp)
      composed.imports << Awsm::Component::ComponentAST::Import.new(outer_name, remapped_desc)

      idx = space_counts[kind_byte]
      space_counts[kind_byte] = idx + 1_u32
      result = {kind_byte, idx}
      outer_imports[outer_name] = result
      result
    end

    private def remap_import_descriptor(
      composed : Awsm::Component::ComponentAST::Component,
      desc : Awsm::Component::ComponentAST::ImportDescriptor,
      child_comp : Awsm::Component::ComponentAST::Component,
    ) : Tuple(UInt8, Awsm::Component::ComponentAST::ImportDescriptor)
      case desc
      when Awsm::Component::ComponentAST::ImportCoreModule
        type_idx = copy_type_to_composed(composed, child_comp, desc.type_index) { fallback_defined_type }
        {0x00_u8, Awsm::Component::ComponentAST::ImportCoreModule.new(type_idx)}
      when Awsm::Component::ComponentAST::ImportFunc
        type_idx = copy_type_to_composed(composed, child_comp, desc.type_index) { fallback_function_type }
        {0x01_u8, Awsm::Component::ComponentAST::ImportFunc.new(type_idx)}
      when Awsm::Component::ComponentAST::ImportValue
        type_idx = copy_type_to_composed(composed, child_comp, desc.type_index) { fallback_defined_type }
        {0x02_u8, Awsm::Component::ComponentAST::ImportValue.new(type_idx)}
      when Awsm::Component::ComponentAST::ImportType
        {0x03_u8, Awsm::Component::ComponentAST::ImportType.new(desc.bounds)}
      when Awsm::Component::ComponentAST::ImportComponent
        type_idx = copy_type_to_composed(composed, child_comp, desc.type_index) { fallback_component_type }
        {0x04_u8, Awsm::Component::ComponentAST::ImportComponent.new(type_idx)}
      when Awsm::Component::ComponentAST::ImportInstance
        type_idx = copy_type_to_composed(composed, child_comp, desc.type_index) { fallback_instance_type }
        {0x05_u8, Awsm::Component::ComponentAST::ImportInstance.new(type_idx)}
      else
        raise Error.new("Unsupported import descriptor: #{desc.class}")
      end
    end

    private def build_outer_export_descriptor(
      composed : Awsm::Component::ComponentAST::Component,
      src_inst_idx : UInt32,
      src_comp : Awsm::Component::ComponentAST::Component,
      src_export : Awsm::Component::ComponentAST::Export,
    ) : Awsm::Component::ComponentAST::ExportDescriptor
      desc = src_export.descriptor
      case desc
      when Awsm::Component::ComponentAST::ExportFunc
        func_type_idx = copy_exported_func_type(composed, src_comp, desc.index)
        canon_idx = composed.canonicals.size.to_u32
        composed.canonicals << Awsm::Component::ComponentAST::Canonical.new(
          Awsm::Component::ComponentAST::CanonicalLift.new(
            0_u32,
            [] of Awsm::Component::ComponentAST::CanonicalOption,
            func_type_idx
          )
        )
        Awsm::Component::ComponentAST::ExportFunc.new(canon_idx)
      when Awsm::Component::ComponentAST::ExportValue
        Awsm::Component::ComponentAST::ExportValue.new(desc.index)
      when Awsm::Component::ComponentAST::ExportType
        type_idx = copy_type_to_composed(composed, src_comp, desc.index) { fallback_defined_type }
        Awsm::Component::ComponentAST::ExportType.new(type_idx)
      when Awsm::Component::ComponentAST::ExportComponent
        comp_idx = if desc.index < src_comp.components.size
                     idx = composed.components.size.to_u32
                     composed.components << src_comp.components[desc.index]
                     idx
                   else
                     0_u32
                   end
        Awsm::Component::ComponentAST::ExportComponent.new(comp_idx)
      when Awsm::Component::ComponentAST::ExportInstance
        # Emit an inline ExportInstantiation in composed.instances so the
        # exported instance index is guaranteed to be within composed.instances.
        inline_inst_idx = composed.instances.size.to_u32
        composed.instances << Awsm::Component::ComponentAST::Instance.new(
          Awsm::Component::ComponentAST::ExportInstantiation.new([
            Awsm::Component::ComponentAST::InlineExport.new(src_export.name, 0x05_u8, src_inst_idx),
          ])
        )
        Awsm::Component::ComponentAST::ExportInstance.new(inline_inst_idx)
      when Awsm::Component::ComponentAST::ExportCoreModule
        mod_idx = composed.core_modules.size.to_u32
        mod_bytes = if desc.index < src_comp.core_modules.size
                      src_comp.core_modules[desc.index]
                    else
                      Bytes[0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00]
                    end
        composed.core_modules << mod_bytes
        Awsm::Component::ComponentAST::ExportCoreModule.new(mod_idx)
      else
        raise Error.new("Unsupported export descriptor: #{desc.class}")
      end
    end

    private def copy_exported_func_type(
      composed : Awsm::Component::ComponentAST::Component,
      src_comp : Awsm::Component::ComponentAST::Component,
      func_index : UInt32,
    ) : UInt32
      if func_index < src_comp.canonicals.size
        canon = src_comp.canonicals[func_index].definition
        if canon.is_a?(Awsm::Component::ComponentAST::CanonicalLift)
          return copy_type_to_composed(composed, src_comp, canon.type_index) { fallback_function_type }
        end
      end
      type_idx = composed.types.size.to_u32
      composed.types << fallback_function_type
      type_idx
    end

    private def copy_type_to_composed(
      composed : Awsm::Component::ComponentAST::Component,
      src_comp : Awsm::Component::ComponentAST::Component,
      src_type_index : UInt32,
      &fallback : -> Awsm::Component::ComponentAST::Type
    ) : UInt32
      new_idx = composed.types.size.to_u32
      if src_type_index < src_comp.types.size
        src_type = src_comp.types[src_type_index]
        composed.types << clone_type(src_type)
      else
        composed.types << yield
      end
      new_idx
    end

    private def clone_type(src_type : Awsm::Component::ComponentAST::Type) : Awsm::Component::ComponentAST::Type
      case defn = src_type.definition
      when Awsm::Component::ComponentAST::ResourceType
        # Drop inner destructor canonical index because it refers to the child component's canonical space
        Awsm::Component::ComponentAST::Type.new(
          Awsm::Component::ComponentAST::ResourceType.new(defn.rep, nil)
        )
      else
        Awsm::Component::ComponentAST::Type.new(defn)
      end
    end

    private def fallback_function_type : Awsm::Component::ComponentAST::Type
      Awsm::Component::ComponentAST::Type.new(
        Awsm::Component::ComponentAST::FunctionType.new(
          [] of Awsm::Component::ComponentAST::FunctionParam,
          [] of Awsm::Component::Binary::ComponentType
        )
      )
    end

    private def fallback_defined_type : Awsm::Component::ComponentAST::Type
      Awsm::Component::ComponentAST::Type.new(
        Awsm::Component::ComponentAST::DefinedType.new(Awsm::Component::Binary::PrimitiveType::U32)
      )
    end

    private def fallback_component_type : Awsm::Component::ComponentAST::Type
      Awsm::Component::ComponentAST::Type.new(Awsm::Component::ComponentAST::ComponentType.new)
    end

    private def fallback_instance_type : Awsm::Component::ComponentAST::Type
      Awsm::Component::ComponentAST::Type.new(Awsm::Component::ComponentAST::InstanceType.new)
    end

    private def export_kind_info(descriptor : Awsm::Component::ComponentAST::ExportDescriptor) : Tuple(UInt8, Awsm::Component::ComponentAST::AliasKind)
      case descriptor
      when Awsm::Component::ComponentAST::ExportCoreModule
        {0x00_u8, Awsm::Component::ComponentAST::AliasKind::CoreModule}
      when Awsm::Component::ComponentAST::ExportFunc
        {0x01_u8, Awsm::Component::ComponentAST::AliasKind::Func}
      when Awsm::Component::ComponentAST::ExportValue
        {0x02_u8, Awsm::Component::ComponentAST::AliasKind::Value}
      when Awsm::Component::ComponentAST::ExportType
        {0x03_u8, Awsm::Component::ComponentAST::AliasKind::Type}
      when Awsm::Component::ComponentAST::ExportComponent
        {0x04_u8, Awsm::Component::ComponentAST::AliasKind::Component}
      when Awsm::Component::ComponentAST::ExportInstance
        {0x05_u8, Awsm::Component::ComponentAST::AliasKind::Instance}
      else
        {0x01_u8, Awsm::Component::ComponentAST::AliasKind::Func}
      end
    end
  end
end

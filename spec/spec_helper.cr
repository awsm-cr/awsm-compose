require "spec"
require "../src/awsm-compose"

module SpecHelpers
  extend self

  # Builds a simple ComponentAST::Component with the specified function imports
  # and function exports (each backed by a FunctionType and CanonicalLift).
  def make_func_component(
    imports : Array(String) = [] of String,
    exports : Array(String) = [] of String,
  ) : Awsm::Component::ComponentAST::Component
    comp = Awsm::Component::ComponentAST::Component.new

    imports.each do |imp_name|
      type_idx = comp.types.size.to_u32
      comp.types << Awsm::Component::ComponentAST::Type.new(
        Awsm::Component::ComponentAST::FunctionType.new(
          [Awsm::Component::ComponentAST::FunctionParam.new("input", Awsm::Component::Binary::PrimitiveType::String)],
          [Awsm::Component::Binary::PrimitiveType::String] of Awsm::Component::Binary::ComponentType
        )
      )
      comp.imports << Awsm::Component::ComponentAST::Import.new(
        imp_name,
        Awsm::Component::ComponentAST::ImportFunc.new(type_idx)
      )
    end

    exports.each do |exp_name|
      type_idx = comp.types.size.to_u32
      comp.types << Awsm::Component::ComponentAST::Type.new(
        Awsm::Component::ComponentAST::FunctionType.new(
          [Awsm::Component::ComponentAST::FunctionParam.new("x", Awsm::Component::Binary::PrimitiveType::U32)],
          [Awsm::Component::Binary::PrimitiveType::U32] of Awsm::Component::Binary::ComponentType
        )
      )
      canon_idx = comp.canonicals.size.to_u32
      comp.canonicals << Awsm::Component::ComponentAST::Canonical.new(
        Awsm::Component::ComponentAST::CanonicalLift.new(
          0_u32,
          [] of Awsm::Component::ComponentAST::CanonicalOption,
          type_idx
        )
      )
      comp.exports << Awsm::Component::ComponentAST::Export.new(
        exp_name,
        Awsm::Component::ComponentAST::ExportFunc.new(canon_idx)
      )
    end

    comp
  end

  # Encodes a ComponentAST::Component to binary .wasm Bytes.
  def encode(component : Awsm::Component::ComponentAST::Component) : Bytes
    Awsm::Component::Binary::Encoder.encode(component)
  end

  # Decodes binary .wasm Bytes back into a ComponentAST::Component.
  def decode(bytes : Bytes) : Awsm::Component::ComponentAST::Component
    Awsm::Component::Binary::Parser.new(bytes).parse
  end
end

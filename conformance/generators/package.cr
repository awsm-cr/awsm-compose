# Generators of input for the fuzzer.
module Generators
  # A random WIT package with interfaces, and worlds that share these. So what a component
  # for one world exports is what one for another imports.
  class Package
    PRIMITIVES = %w(bool u8 s16 u32 s64 f32 f64 char string error-context)

    # A type that an interface names.
    record Named, name : String, resource : Bool = false, borrowed : Bool = false

    getter text : String
    getter worlds : Array(String)
    # Whether interfaces use types of others.
    getter? shares : Bool
    @resources : Bool
    @plain : String

    # Every third package has interfaces that use nothing of each other, and every third
    # has resources, which others can use.
    def initialize(number : Int32, @random : Random)
      @shares = number % 3 > 0
      @resources = number % 3 > 1
      @names = 0
      # The types of each interface.
      @types = [] of Array(Named)
      @plain = type([] of Named)
      interfaces = Array.new(@random.rand(1..5)) { |index| interface(index) }
      @worlds = Array.new(@random.rand(2..4)) { |index| "w#{index}" }
      @text = "package fuzz:shared@1.2.3;\n" + (interfaces + @worlds.map { |name| world(name, interfaces.size) }).join('\n')
    end

    private def name(prefix : String) : String
      "#{prefix}#{@names += 1}"
    end

    # A type that may refer to *types*.
    private def type(types : Array(Named), depth = 0) : String
      kind = @random.rand(depth < 3 ? 12 : 6)
      return PRIMITIVES.sample(@random) if kind < 3 || (kind < 6 && types.empty?)
      if kind < 6
        named = types.sample(@random)
        return named.borrowed ? "borrow<#{named.name}>" : named.name
      end
      # Only parameters can borrow, and not in what these consist of.
      owned = types.reject(&.borrowed)
      case kind
      when  6 then "list<#{type(owned, depth + 1)}>"
      when  7 then "option<#{type(owned, depth + 1)}>"
      when  8 then "tuple<#{type(owned, depth + 1)}, #{type(owned, depth + 1)}>"
      when  9 then "result<#{type(owned, depth + 1)}, #{type(owned, depth + 1)}>"
      when 10 then "stream<#{type_but_char(owned, depth + 1)}>"
      else         "future<#{type(owned, depth + 1)}>"
      end
    end

    # A type that streams can have. wasm-tools does not take `char`.
    private def type_but_char(types : Array(Named), depth = 0) : String
      loop do
        type = type(types, depth)
        return type unless type == "char"
      end
    end

    private def interface(index : Int32) : String
      lines, types = [] of String, [] of Named
      use_others(lines, types)
      @random.rand(0..5).times { define(lines, types) }
      parameters = types + types.select(&.resource).map { |type| type.copy_with(borrowed: true) }
      @random.rand(1..3).times do
        asynchronous = "async " if @random.rand < 0.3
        arguments = Array.new(@random.rand(0..3)) { |argument| "p#{argument}: #{type(parameters)}" }
        result = " -> #{type(types)}" if @random.rand < 0.7
        lines << "#{name("call")}: #{asynchronous}func(#{arguments.join(", ")})#{result};"
      end
      @types << types
      block("interface i#{index}", lines)
    end

    # Has an interface use some types of those before it.
    private def use_others(lines : Array(String), types : Array(Named)) : Nil
      return unless @shares
      @types.each_with_index do |theirs, other|
        theirs.each do |type|
          next unless @random.rand < 0.3
          types << Named.new(name("used"), type.resource)
          lines << "use i#{other}.{#{type.name} as #{types.last.name}};"
        end
      end
    end

    private def define(lines : Array(String), types : Array(Named)) : Nil
      kind = @random.rand(@resources ? 6 : 5)
      name = name("t")
      lines << case kind
      when 0 then "record #{name} { #{list(4) { |field| "f#{field}: #{type(types)}" }} }"
      when 1 then "variant #{name} { #{list(4) { |number| "c#{number}#{"(#{type(types)})" if @random.rand < 0.6}" }} }"
      when 2 then "enum #{name} { #{list(9) { |number| "e#{number}" }} }"
      when 3 then "flags #{name} { #{list(32) { |flag| "b#{flag}" }} }"
      when 4 then "type #{name} = #{type_but_char(types)};"
      else
        constructor = "constructor(); " if @random.next_bool
        methods = Array.new(@random.rand(0..2)) { |method| "m#{method}: func(p: #{type(types)}); " }
        "resource #{name} { #{constructor}#{methods.join}}"
      end
      types << Named.new(name, resource: kind == 5)
    end

    # One to *most* things, separated by commas.
    private def list(most : Int32, &) : String
      Array.new(@random.rand(1..most)) { |index| yield index }.join(", ")
    end

    private def world(name : String, interfaces : Int32) : String
      lines = [] of String
      interfaces.times do |index|
        {"import", "export"}.each { |word| lines << "#{word} i#{index};" if @random.rand < 0.4 }
      end
      lines << "import plain: func(a: #{@plain}) -> #{@plain};" if @random.rand < 0.3
      lines << "export run: func() -> string;" if @random.rand < 0.3
      block("world #{name}", lines)
    end

    private def block(head : String, lines : Array(String)) : String
      "#{head} {\n#{lines.join { |line| "  #{line}\n" }}}\n"
    end
  end
end

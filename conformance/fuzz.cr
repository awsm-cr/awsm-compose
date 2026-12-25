# Composes components in random ways. Driven by run_fuzz.cr.
#
#   fuzz OUTPUT_DIR < GROUPS
#
# A line of the input has the number of a group, `plain` if none of its
# interfaces uses types of another or `shared`, and the paths of the components,
# separated by tabs. Lines of the output have the group, what was done with it, and
# then either `ok` and a path, `refused` and the reason, or `BUG` and what is wrong.
require "../src/awsm-compose"

include Awsm

# A graph can be refused, but not in every way.
def attempt(group : String, name : String, output : Path, must_work : Bool, & : -> Bytes) : Nil
  start = Time.instant
  bytes = yield
  path = output / "#{group}.#{name}.wasm"
  File.write(path, bytes)
  report(group, name, "ok", path)
rescue error : Awsm::Error::Base
  # Plugs can need each other, whatever their types are.
  fits = must_work && !(name.starts_with?("plug") && error.is_a?(Compose::CycleError))
  report(group, name, fits ? "BUG" : "refused", "#{error.class}: #{error.message}")
rescue error
  report(group, name, "BUG", "#{error.class}: #{error.message}")
ensure
  report(group, name, "BUG", "took #{Time.instant - start}") if start && Time.instant - start > 20.seconds
end

def report(group, name, outcome, detail) : Nil
  puts({group, name, outcome, detail.to_s.gsub(/\s+/, " ")}.join('\t'))
end

def names(bytes : Bytes) : {Set(String), Set(String)}
  type = Component::Validator.validate(Component::Binary::Parser.parse(bytes)).type
  {type.imports.keys.to_set, type.exports.keys.to_set}
end

# Connects instances of random components. *careful* graphs only have connections
# that fit.
def random_graph(components : Array(Bytes), random : Random, careful : Bool) : Bytes
  graph = Compose::Graph.new
  types = components.map_with_index do |bytes, index|
    info = Component::Validator.validate(Component::Binary::Parser.parse(bytes))
    graph.add_component("c#{index}", bytes)
    info.type
  end
  count = random.rand(1..5)
  chosen = Array.new(count) { random.rand(components.size) }
  imports = Set(String).new
  chosen.each_with_index do |component, index|
    sources = {} of String => Compose::Source
    types[component].imports.each_key do |import|
      # Instances after this one can lead to a cycle.
      candidates = (0...(careful ? index : count)).select { |other| types[chosen[other]].exports.has_key?(import) }
      case random.rand(careful ? 8 : 10)
      when 0 then nil
      when 8 then sources[import] = Compose::ImportRef.new("other:name/import#{random.rand(3)}")
      when 9
        other = random.rand(count)
        name = types[chosen[other]].exports.keys.sample(random) unless types[chosen[other]].exports.empty?
        sources[import] = Compose::ExportRef.new("i#{other}", name || "missing")
      else
        candidates.sample(random).try { |other| sources[import] = Compose::ExportRef.new("i#{other}", import) } unless candidates.empty?
      end
      case source = sources[import]?
      when Nil                then imports << import
      when Compose::ImportRef then imports << source.name
      end
    end
    graph.instantiate("i#{index}", "c#{component}", sources)
  end
  exports = Set(String).new
  chosen.each_with_index do |component, index|
    types[component].exports.each_key do |name|
      next if random.rand(3) == 0
      public_name = !careful && random.rand(6) == 0 ? "other:name/export#{exports.size}" : name
      next if exports.includes?(public_name)
      graph.export("i#{index}", name, as: public_name)
      exports << public_name
    end
  end
  bytes = graph.compose_bytes
  actual = names(bytes)
  raise "imports #{actual[0].to_a} instead of #{imports.to_a}" unless actual[0] == imports
  raise "exports #{actual[1].to_a} instead of #{exports.to_a}" unless actual[1] == exports
  bytes
end

def plug(components : Array(Bytes)) : Bytes
  bytes = Compose.plug(components.first, components[1..])
  expected = names(components.first)[1]
  actual = names(bytes)[1]
  raise "exports #{actual.to_a} instead of #{expected.to_a}" unless actual == expected
  bytes
end

def damage(bytes : Bytes, random : Random) : Bytes
  bytes = bytes.dup
  random.rand(1..3).times { bytes[random.rand(bytes.size)] = random.rand(2) == 0 ? random.rand(UInt8) : random.rand(16_u8) }
  bytes
end

output = Path[ARGV[0]]
STDIN.each_line do |line|
  group, kind, *paths = line.split('\t')
  components = paths.map { |path| File.open(path, &.getb_to_end) }
  random = Random.new(group.to_u64)
  plain = kind == "plain"
  attempt(group, "plug", output, plain) { plug(components) }
  attempt(group, "plug-shuffled", output, plain) { plug(components.shuffle(random)) }
  4.times { |index| attempt(group, "graph#{index}", output, plain) { random_graph(components, random, careful: true) } }
  4.times { |index| attempt(group, "wild#{index}", output, false) { random_graph(components, random, careful: false) } }
  8.times do |index|
    damaged = components.dup
    damaged[random.rand(damaged.size)] = damage(damaged.sample(random), random)
    attempt(group, "damaged#{index}", output, false) { index.even? ? plug(damaged) : random_graph(damaged, random, careful: false) }
  end
  puts "#{group}\tDONE"
end

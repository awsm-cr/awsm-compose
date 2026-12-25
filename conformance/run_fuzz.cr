# Composes random components in random ways.
#
#     crystal build --release conformance/fuzz.cr -o fuzz
#     crystal run conformance/run_fuzz.cr -- ./fuzz --seed 1
#
# Each group of components implements worlds of one random WIT package, so that what some
# export is what others import. fuzz.cr plugs them together, connects them in random
# graphs, some of which are wrong, and damages some. Whatever comes out has to be valid for
# `wasm-tools`, and import and export what the graph says. Everything else has to be
# refused with an error of awsm. If interfaces use no types of each other, connections that
# fit must not be refused.
#
# Groups depend only on --seed. Needs `wasm-tools` on PATH (or WASM_TOOLS).
require "awsm-ast/conformance/driver"
require "./generators/package"

# Groups for each process.
BATCH = 10
# What fuzz.cr does with each group.
ATTEMPTS = ["plug", "plug-shuffled"] + {"graph" => 4, "wild" => 4, "damaged" => 8}.flat_map { |kind, count| Array.new(count) { |index| "#{kind}#{index}" } }

# Components of worlds of one package.
record Group, number : Int32, shares : Bool, components : Array(String) do
  # The line for fuzz.cr.
  def to_s(io : IO) : Nil
    io << number << '\t' << (shares ? "shared" : "plain")
    components.each { |path| io << '\t' << path }
  end
end

seed, count, jobs = 1, 500, System.cpu_count.to_i
work = File.join(__DIR__, ".work", "fuzz")
parser = OptionParser.new do |options|
  options.banner = "Usage: run_fuzz RUNNER [options], where RUNNER is built from conformance/fuzz.cr"
  options.on("--seed N", "number of the first group (1)") { |number| seed = number.to_i }
  options.on("--count N", "groups to generate (500)") { |number| count = number.to_i }
  options.on("--work DIRECTORY", "where the components go") { |directory| work = directory }
  options.on("-j N", "processes at a time") { |number| jobs = number.to_i }
end
parser.parse
runner = File.expand_path(ARGV[0]? || Driver.fail(parser.to_s))
TOOLS = Driver.tool("WASM_TOOLS", "wasm-tools")

def shorten(text : String) : String
  text.split.join(' ')[0, 300]
end

# Writes a component for *world*. Returns its path and what went wrong. A world that would
# need an interface both from outside and from itself has neither.
def build(source : String, world : String, component : String) : {String?, String?}
  mod = component.rchop(".wasm") + ".module"
  {["embed", "--dummy", "--all-features", "-w", world, source, "-o", mod], ["new", mod, "-o", component]}.each do |arguments|
    outcome = Driver.run(TOOLS, ["component"] + arguments, timeout: 1.minute)
    return {nil, nil} if outcome.error.includes?("depends on an interface in incompatible ways")
    return {nil, "wasm-tools cannot make #{world}: #{outcome.ending} #{shorten(outcome.error)}"} unless outcome.success?
  end
  {component, nil}
end

# Writes the components of a group. It has none if no world can be implemented.
def make(directory : String, number : Int32) : {Group?, Array(String)}
  package = Generators::Package.new(number, Driver.random("package", number))
  source = File.join(directory, "#{number}.wit")
  File.write(source, package.text)
  built = package.worlds.map { |world| build(source, world, File.join(directory, "#{number}-#{world}.wasm")) }
  components = built.compact_map(&.[0])
  group = Group.new(number, package.shares?, components) unless components.empty?
  {group, built.compact_map(&.[1]).map { |problem| "#{number}: #{problem}" }}
end

# What fuzz.cr did with some groups.
class Batch
  getter counts = Hash({String, String}, Int32).new(0)
  getter problems = [] of String

  def initialize(@runner : String, @directory : String, @groups : Array(Group))
    # What it did with each group.
    @attempts = Hash(String, Array(String)).new { |hash, group| hash[group] = [] of String }
    @done = Set(String).new
  end

  def run : Nil
    outcome = Driver.run(@runner, [@directory], input: @groups.join { |group| "#{group}\n" }, timeout: 5.minutes)
    outcome.output.each_line do |line|
      fields = line.split('\t')
      if fields[1]? == "DONE"
        @done << fields[0]
      elsif fields.size >= 4
        judge(fields[0], fields[1], fields[2], fields[3..].join('\t'))
      else
        @problems << "cannot read #{line.inspect}"
      end
    end
    missing = @groups.find { |group| !@done.includes?(group.number.to_s) }
    if missing || !outcome.success?
      @problems << "#{missing.try(&.number) || "after the last group"}: runner stopped: #{outcome.ending}: #{outcome.error[-500..]? || outcome.error}"
    end
    @done.each do |group|
      left_out = ATTEMPTS - @attempts[group]
      @problems << "#{group}: nothing was said about #{left_out.join(", ")}" unless left_out.empty?
    end
  end

  private def judge(group : String, attempt : String, outcome : String, detail : String) : Nil
    @attempts[group] << attempt
    kind = attempt.rstrip("0123456789")
    @counts[{kind, outcome}] += 1
    case outcome
    when "ok"
      validation = Driver.run(TOOLS, ["validate", "--features", "all", detail], timeout: 1.minute)
      @problems << "#{group} #{attempt}: wasm-tools: #{validation.ending} #{shorten(validation.error)}" unless validation.success?
    when "refused"
      @counts[{"refused", detail.partition(": ")[0]}] += 1 unless kind == "damaged"
    else
      @problems << "#{group} #{attempt}: #{outcome} #{detail[0, 400]}"
    end
  end
end

Driver.locked(work) do |place|
  made = Driver.map(seed...seed + count, jobs) { |number| make(place, number) }
  groups, problems = made.compact_map(&.[0]), made.flat_map(&.[1])
  Driver.fail("no components could be made: #{problems.first?}") if groups.empty?
  batches = groups.each_slice(BATCH).map { |some| Batch.new(runner, place, some) }.to_a
  Driver.map(batches, jobs, &.run)
  problems.concat(batches.flat_map(&.problems))
  counts = batches.map(&.counts).reduce { |all, some| all.merge(some) { |_, a, b| a + b } }
  Driver.report(problems)
  counts.to_a.sort!.each { |(kind, outcome), number| puts "%-14s %-45s %d" % {kind, outcome, number} }
  puts "#{groups.size} groups of #{groups.sum(&.components.size)} components from seed #{seed}, #{problems.size} failures"
  exit 1 unless problems.empty?
end

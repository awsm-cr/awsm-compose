require "spec"

# `crystal spec -Dmt` spreads the fibers of the specs over several threads.
{% if flag?(:mt) %}
  Fiber::ExecutionContext.default.resize(4)
{% end %}

require "awsm-component-runtime"
require "../src/awsm-compose"

APP     = {{ read_file("#{__DIR__}/components/app.wasm") }}.to_slice
COUNTER = {{ read_file("#{__DIR__}/components/counter.wasm") }}.to_slice

CONFIG = "test:demo/config@1.0.0"

# Instantiates a composed component with a host for its remaining imports.
def run(bytes : Bytes, config : String = CONFIG) : Awsm::Component::Instance
  linker = Awsm::Component::Linker.new
  linker.interface(config) do |api|
    api.func("step") { |_, _| 5_u32 }
    api.func("start") { |_, _| Awsm::Component::V.record({"mode" => Awsm::Component::V.enum("up"), "start" => 100_u32}) }
  end
  linker.instantiate(Awsm::Component::Store.new, Awsm::Component.load(bytes))
end

def imports(bytes : Bytes) : Array(String)
  Awsm::Component.load(bytes).type.imports.keys
end

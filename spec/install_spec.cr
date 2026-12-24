require "./spec_helper"
require "awsm-wasm"
require "awsm-runtime"

# (module (func (export "fac") (param i64) (result i64) recursive factorial))
private FAC = Bytes[
  0, 0x61, 0x73, 0x6d, 1, 0, 0, 0,
  1, 6, 1, 0x60, 1, 0x7e, 1, 0x7e,
  3, 2, 1, 0,
  7, 7, 1, 3, 0x66, 0x61, 0x63, 0, 0,
  10, 23, 1, 21, 0, 0x20, 0, 0x50, 0x04, 0x7e, 0x42, 1, 0x05,
  0x20, 0, 0x20, 0, 0x42, 1, 0x7d, 0x10, 0, 0x7e, 0x0b, 0x0b,
]

private def factorial(compiled : Awsm::Runtime::CompiledModule, limits : Awsm::Runtime::ExecutionLimits) : Int64
  instance = Awsm::Runtime::ModuleInstance.new(Awsm::Runtime::Store.new, compiled, Awsm::Runtime::Linker.new, limits)
  instance.call("fac", [Awsm::Value.i64(10)])[0].as_i64
end

describe "Awsm::Aot::Cache#install" do
  {false, true}.each do |metered|
    it "makes a module run code from the cache, #{metered ? "" : "not "}metered" do
      limits = Awsm::Runtime::ExecutionLimits.new(max_instructions: metered ? 10_000_u64 : nil)
      with_cache do |cache, _|
        2.times do |run|
          compiled = Awsm::Runtime::CompiledModule.new(Awsm::Binary::Parser.parse(FAC))
          code = compiled.code(metered)
          unprepared = code.entry(0)
          cache.load(Awsm::Aot::Key.new(FAC, metered)).nil?.should eq(run == 0)

          cache.install(code, FAC)
          installed = code.entry(0)
          installed.should_not eq(unprepared)
          factorial(compiled, limits).should eq(3_628_800)
          code.entry(0).should eq(installed)
        end
        Dir.children(cache.directory).size.should eq(1)
      end
    end
  end
end

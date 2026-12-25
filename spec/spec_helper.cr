require "spec"

# `crystal spec -Dmt` spreads the fibers of the specs over several threads.
{% if flag?(:mt) %}
  Fiber::ExecutionContext.default.resize(4)
{% end %}

require "file_utils"
require "../src/awsm-aot"

# Yields a new directory only the current user can access.
def with_directory(& : String ->) : Nil
  directory = File.join(File.realpath(Dir.tempdir), "awsm-aot-#{Random::Secure.hex(8)}")
  Dir.mkdir(directory, 0o700)
  yield directory
ensure
  FileUtils.rm_rf(directory) if directory
end

# Yields an empty cache whose secret is in the same directory.
def with_cache(max_bytes : Int64 = 1_i64 << 20, & : Awsm::Aot::Cache, String ->) : Nil
  with_directory do |directory|
    secret = Awsm::Aot::Secret.new(File.join(directory, "config", "aot.key"))
    yield Awsm::Aot::Cache.new(File.join(directory, "cache"), secret, max_bytes), directory
  end
end

def compiled(index : UInt32, code : Bytes) : Awsm::JIT::CompiledFunction
  Awsm::JIT::CompiledFunction.new(
    index, code,
    [Awsm::JIT::CompiledFunction::Site.new(0, 7), Awsm::JIT::CompiledFunction::Site.new(code.size.to_u32, 9)],
    [Awsm::JIT::CompiledFunction::Handler.new(1, 5, 0)],
  )
end

def key(wasm : String = "module") : Awsm::Aot::Key
  Awsm::Aot::Key.new(wasm.to_slice, metered: false)
end

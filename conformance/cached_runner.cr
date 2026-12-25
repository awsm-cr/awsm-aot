# Makes the testsuite runner of awsm-core run native code from a cache in the
# directory AWSM_AOT. Built together with it:
#
#   crystal build --release cached_runner.cr AWSM_CORE/conformance/wast_runner.cr -o runner
#   AWSM_AOT=cache AWSM_AOT_FILL=1 crystal run AWSM_CORE/conformance/run.cr -- runner
#   AWSM_AOT=cache crystal run AWSM_CORE/conformance/run.cr -- runner
#
# With AWSM_AOT_FILL, modules are compiled into the cache. Without, one that is
# not in the cache fails, and so does anything that would compile a function.
require "awsm"
require "awsm-aot"

class Awsm::Runtime::CompiledModule
  CACHE = Aot::Cache.new(ENV["AWSM_AOT"], Aot::Secret.new("#{ENV["AWSM_AOT"]}.key"))
  FILL  = ENV.has_key?("AWSM_AOT_FILL")

  def code(metered : Bool = false) : JIT::ModuleCode
    code = previous_def
    return code if code.installed?
    if FILL
      CACHE.install(code, Binary::Encoder.encode(@module))
    else
      key = Aot::Key.new(Binary::Encoder.encode(@module), metered)
      code.install(CACHE.load(key) || raise "Module is not in the cache")
    end
    code.installed = true
    code
  end
end

class Awsm::JIT::ModuleCode
  property? installed = false

  def compile(index : Int32) : Void*
    compiled?(index) || raise "Function #{index} is not in the cache"
  end

  def optimize(index : Int32) : Void*
    compiled?(index) || raise "Function #{index} is not in the cache"
  end
end

module Awsm::Aot
  # Compiles every function of a module with all optimizations.
  #
  # *info* must describe a valid module. *metered* tells whether the code
  # counts gas.
  def self.compile(info : JIT::ModuleInfo, metered : Bool) : Array(JIT::CompiledFunction)
    (info.import_count...info.functions.size).map do |index|
      function = JIT::Lowering.lower(info, index.to_u32, metered)
      JIT::CodeGen.generate(JIT::Architecture.host, info, function, optimize: true)
    end
  end
end

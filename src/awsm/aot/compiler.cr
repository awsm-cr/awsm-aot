require "./errors"
require "./cache_key"
require "./artifact"

module Awsm::Aot
  # High-level Ahead-of-Time (AOT) module compiler.
  #
  # Lowers all eligible functions in an `Awsm::AST::Module` through
  # `Awsm::Runtime::BytecodeCompiler` and `Awsm::Runtime::JIT::Engine` (or the
  # target backend) and packs the resulting native machine code into a
  # serializable `Artifact`.
  #
  # ```
  # artifact = Awsm::Aot::Compiler.compile_module(
  #   ast_module,
  #   wasm_bytes,
  #   tier: Awsm::Runtime::JIT::Tier::Optimized,
  # )
  # bytes = artifact.to_bytes
  # ```
  module Compiler
    # Compiles all JIT-eligible functions in `mod` and packs them into an `Artifact`.
    #
    # Computes the module's SHA-256 digest from `wasm_bytes` automatically.
    #
    # - `mod`: Parsed WebAssembly `Awsm::AST::Module`.
    # - `wasm_bytes`: Raw `.wasm` binary (or canonical source bytes) hashed into `Artifact#module_sha256`.
    # - `tier`: JIT optimization tier (`Tier::Baseline` or `Tier::Optimized`). Defaults to `Tier::Optimized`.
    # - `gas_metering`: When `true`, emits native gas metering checks. Defaults to `false`.
    # - `memory64`: When `true`, emits 64-bit linear memory addressing. Defaults to `false`.
    #
    # Returns an `Artifact` containing all successfully compiled functions.
    # Raises `UnsupportedArchitectureError` if native JIT compilation is not
    # supported on the host CPU.
    #
    # ```
    # artifact = Awsm::Aot::Compiler.compile_module(ast_module, wasm_bytes)
    # ```
    def self.compile_module(
      mod : Awsm::AST::Module,
      wasm_bytes : Bytes,
      tier : Awsm::Runtime::JIT::Tier = Awsm::Runtime::JIT::Tier::Optimized,
      gas_metering : Bool = false,
      memory64 : Bool = false,
    ) : Artifact
      compile_module(
        mod: mod,
        module_sha256: CacheKey.sha256_hex(wasm_bytes),
        tier: tier,
        gas_metering: gas_metering,
        memory64: memory64,
      )
    end

    # Compiles all JIT-eligible functions in `mod` and packs them into an `Artifact`
    # tagged with `module_sha256`.
    #
    # Functions that cannot be lowered to flat bytecode or native machine code
    # (for example, functions with > 256 locals) are cleanly skipped so the runtime
    # can fall back to the interpreter for those entries.
    #
    # - `mod`: Parsed WebAssembly `Awsm::AST::Module`.
    # - `module_sha256`: SHA-256 hex digest identifying the module.
    # - `tier`: JIT optimization tier (`Tier::Baseline` or `Tier::Optimized`). Defaults to `Tier::Optimized`.
    # - `gas_metering`: When `true`, emits native gas metering checks. Defaults to `false`.
    # - `memory64`: When `true`, emits 64-bit linear memory addressing. Defaults to `false`.
    #
    # Returns an `Artifact` containing all successfully compiled functions.
    # Raises `UnsupportedArchitectureError` if native JIT compilation is not
    # supported on the host CPU.
    #
    # ```
    # artifact = Awsm::Aot::Compiler.compile_module(
    #   ast_module,
    #   module_sha256: Awsm::Aot::CacheKey.sha256_hex(wasm_bytes),
    #   tier: Awsm::Runtime::JIT::Tier::Optimized,
    #   gas_metering: false,
    #   memory64: false,
    # )
    # ```
    def self.compile_module(
      mod : Awsm::AST::Module,
      module_sha256 : String,
      tier : Awsm::Runtime::JIT::Tier = Awsm::Runtime::JIT::Tier::Optimized,
      gas_metering : Bool = false,
      memory64 : Bool = false,
    ) : Artifact
      arch = CacheKey.host_arch
      unless Awsm::Runtime::JIT::Engine.supported?
        raise UnsupportedArchitectureError.new(
          "Native JIT compilation is not supported on host architecture '#{arch}'"
        )
      end

      import_func_count = mod.import_func_count.to_i32
      defined_count = mod.functions.size
      total_funcs = import_func_count + defined_count

      # Pass 1: lower each defined function to flat bytecode and record module signatures
      bytecodes = Array(Awsm::Runtime::CompiledFunction?).new(defined_count, nil)
      sigs = Array({Int32, Int32}).new(total_funcs, {-1, -1})

      defined_count.times do |i|
        type_idx = mod.function_types[i]
        func_type = mod.types[type_idx]
        ast_func = mod.functions[i]
        locals = func_type.params.types + ast_func.locals
        if bc = Awsm::Runtime::BytecodeCompiler.compile(func_type, ast_func, locals)
          bytecodes[i] = bc
          sigs[import_func_count + i] = {bc.param_count, bc.local_count}
        end
      end

      # Pass 2: compile each lowered function to native machine code
      entries = Array(CompiledFunctionEntry).new(defined_count)
      defined_count.times do |i|
        bc = bytecodes[i]
        next unless bc

        func_idx = (import_func_count + i).to_u32
        entry = compile_function_entry(bc, func_idx, tier, sigs, gas_metering, memory64, arch)
        entries << entry if entry
      end

      Artifact.new(
        arch: arch,
        module_sha256: module_sha256,
        tier: tier,
        gas_metering: gas_metering,
        memory64: memory64,
        functions: entries,
      )
    end

    private def self.compile_function_entry(
      bc : Awsm::Runtime::CompiledFunction,
      func_idx : UInt32,
      tier : Awsm::Runtime::JIT::Tier,
      module_func_sigs : Array({Int32, Int32}),
      gas_metering : Bool,
      memory64 : Bool,
      arch : String,
    ) : CompiledFunctionEntry?
      {% if flag?(:x86_64) %}
        code = Awsm::Runtime::JIT::X86_64Compiler.emit_code(
          bc, func_idx, tier, module_func_sigs, gas_metering, memory64
        )
        return nil unless code
        CompiledFunctionEntry.new(
          func_index: func_idx,
          param_count: bc.param_count.to_u32,
          result_count: bc.result_count.to_u32,
          local_count: bc.local_count.to_u32,
          result_types: bc.result_types.dup,
          code: code,
        )
      {% else %}
        jit_fn = Awsm::Runtime::JIT::Engine.compile(
          bc, func_idx, tier, module_func_sigs, gas_metering, memory64
        )
        return nil unless jit_fn
        CompiledFunctionEntry.from_jit_function(func_idx, jit_fn, arch)
      {% end %}
    end
  end
end

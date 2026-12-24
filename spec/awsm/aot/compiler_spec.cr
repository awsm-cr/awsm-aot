require "../../spec_helper"

describe Awsm::Aot::Compiler do
  if Awsm::Runtime::JIT::Engine.supported?
    it "compiles, serializes, deserializes, materializes, and natively executes Wasm functions" do
      wat = <<-WAT
      (module
        (memory 1)
        (func (export "add") (param i32 i32) (result i32)
          (i32.add (local.get 0) (local.get 1))
        )
        (func (export "sum") (param $n i32) (result i32)
          (local $i i32)
          (local $acc i32)
          (block $done
            (loop $loop
              (br_if $done (i32.ge_u (local.get $i) (local.get $n)))
              (local.set $acc (i32.add (local.get $acc) (local.get $i)))
              (local.set $i (i32.add (local.get $i) (i32.const 1)))
              (br $loop)
            )
          )
          (local.get $acc)
        )
        (func $fib (export "fib") (param $n i32) (result i32)
          (if (result i32) (i32.lt_s (local.get $n) (i32.const 2))
            (then (local.get $n))
            (else
              (i32.add
                (call $fib (i32.sub (local.get $n) (i32.const 1)))
                (call $fib (i32.sub (local.get $n) (i32.const 2)))
              )
            )
          )
        )
        (func (export "mem_rw") (param $addr i32) (param $val i32) (result i32)
          (i32.store (local.get $addr) (local.get $val))
          (i32.load (local.get $addr))
        )
      )
      WAT

      mod = parse_wat_module(wat)
      wasm_bytes = wat.to_slice

      {Awsm::Runtime::JIT::Tier::Baseline, Awsm::Runtime::JIT::Tier::Optimized}.each do |tier|
        artifact = Awsm::Aot::Compiler.compile_module(mod, wasm_bytes, tier: tier)
        artifact.arch.should eq(Awsm::Aot::CacheKey.host_arch)
        artifact.tier.should eq(tier)
        artifact.functions.size.should eq(4)

        # Round-trip through binary serializer
        raw = artifact.to_bytes
        restored = Awsm::Aot::Artifact.from_bytes(raw)
        fns = restored.materialize_all
        fns.size.should eq(4)

        # Execute materialized functions natively on the host CPU!
        add_res = Awsm::Runtime::JIT::Engine.run(
          fns[0],
          [Awsm::Runtime::Value.i32(19), Awsm::Runtime::Value.i32(23)],
        )
        add_res[0].as_i32.should eq(42)

        sum_res = Awsm::Runtime::JIT::Engine.run(
          fns[1],
          [Awsm::Runtime::Value.i32(1000)],
        )
        sum_res[0].as_i32.should eq(499_500)

        fib_res = Awsm::Runtime::JIT::Engine.run(
          fns[2],
          [Awsm::Runtime::Value.i32(15)],
        )
        fib_res[0].as_i32.should eq(610)

        # Linear memory read/write
        mem = Bytes.new(65536, 0_u8)
        mem_res = Awsm::Runtime::JIT::Engine.run(
          fns[3],
          [Awsm::Runtime::Value.i32(128), Awsm::Runtime::Value.i32(0x12345678)],
          mem_base: mem.to_unsafe,
          mem_size: mem.size.to_u64,
        )
        mem_res[0].as_i32.should eq(0x12345678)
      end
    end

    it "supports direct cross-function calls via func_table after AOT materialization" do
      wat = <<-WAT
      (module
        (func $double (param i32) (result i32)
          (i32.mul (local.get 0) (i32.const 2))
        )
        (func (export "quad_plus_one") (param i32) (result i32)
          (i32.add (call $double (call $double (local.get 0))) (i32.const 1))
        )
      )
      WAT

      mod = parse_wat_module(wat)
      artifact = Awsm::Aot::Compiler.compile_module(mod, wat.to_slice, tier: Awsm::Runtime::JIT::Tier::Optimized)
      restored = Awsm::Aot::Artifact.from_bytes(artifact.to_bytes)
      fns = restored.materialize_all

      func_table = Slice(Pointer(Void)).new(2, Pointer(Void).null)
      func_table[0] = fns[0].buffer.ptr
      func_table[1] = fns[1].buffer.ptr

      res = Awsm::Runtime::JIT::Engine.run(
        fns[1],
        [Awsm::Runtime::Value.i32(10)],
        func_table: func_table.to_unsafe,
        func_table_size: func_table.size.to_u32,
      )
      res[0].as_i32.should eq(41)
    end

    it "preserves gas metering behavior across AOT cache round-trip" do
      wat = <<-WAT
      (module
        (func (export "spin") (param $n i32) (result i32)
          (local $i i32)
          (block $done
            (loop $loop
              (br_if $done (i32.ge_u (local.get $i) (local.get $n)))
              (local.set $i (i32.add (local.get $i) (i32.const 1)))
              (br $loop)
            )
          )
          (local.get $i)
        )
      )
      WAT

      mod = parse_wat_module(wat)
      with_temp_cache_dir do |dir|
        cache = Awsm::Aot::DiskCache.new(dir)
        key = Awsm::Aot::CacheKey.from_wasm_bytes(wat.to_slice, gas_metering: true)

        cache.fetch(key) do
          Awsm::Aot::Compiler.compile_module(mod, key.module_sha256, gas_metering: true)
        end

        # Load fresh from disk cache
        cached = cache.get(key).not_nil!
        cached.gas_metering.should be_true
        spin_fn = cached.materialize(0).not_nil!

        # Succeeds with ample gas
        gas_used = 0_u64
        res = Awsm::Runtime::JIT::Engine.run(
          spin_fn,
          [Awsm::Runtime::Value.i32(10)],
          gas_limit: 10_000_u64,
          gas_used_out: pointerof(gas_used),
        )
        res[0].as_i32.should eq(10)
        gas_used.should be > 0_u64

        # Traps with GasExhausted when gas limit is too small
        expect_raises(Awsm::Error::GasExhausted) do
          Awsm::Runtime::JIT::Engine.run(
            spin_fn,
            [Awsm::Runtime::Value.i32(1000)],
            gas_limit: 20_u64,
          )
        end
      end
    end
  end
end

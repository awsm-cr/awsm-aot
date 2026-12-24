require "digest/sha256"
require "./errors"
require "./cache_key"

module Awsm::Aot
  # A single compiled WebAssembly function stored inside an `Artifact`.
  #
  # Holds the module-space function index, signature metadata (`param_count`,
  # `result_count`, `local_count`, `result_types`), and the raw position-independent
  # native machine code bytes emitted by `awsm-jit`.
  #
  # ```
  # entry = Awsm::Aot::CompiledFunctionEntry.new(
  #   func_index: 0_u32,
  #   param_count: 2_u32,
  #   result_count: 1_u32,
  #   local_count: 2_u32,
  #   result_types: [Awsm::Types::ValueType::I32],
  #   code: raw_machine_code,
  # )
  # jit_fn = entry.materialize
  # ```
  struct CompiledFunctionEntry
    # Module-space index of this function (imports precede locally defined functions).
    getter func_index : UInt32

    # Number of WebAssembly parameters expected in `locals[0...param_count]`.
    getter param_count : UInt32

    # Number of WebAssembly return values left on the virtual operand stack.
    getter result_count : UInt32

    # Total number of locals (parameters plus declared locals).
    getter local_count : UInt32

    # WebAssembly value types of the function's return values.
    getter result_types : Array(Awsm::Types::ValueType)

    # Raw emitted native machine code bytes for the artifact's target architecture.
    getter code : Bytes

    # Creates a new `CompiledFunctionEntry`.
    #
    # - `func_index`: Module-space function index.
    # - `param_count`: Number of parameters.
    # - `result_count`: Number of return values.
    # - `local_count`: Total number of locals (parameters + declared locals).
    # - `result_types`: Value types of the return values.
    # - `code`: Raw native machine code bytes.
    #
    # ```
    # entry = Awsm::Aot::CompiledFunctionEntry.new(
    #   func_index: 0_u32,
    #   param_count: 1_u32,
    #   result_count: 1_u32,
    #   local_count: 1_u32,
    #   result_types: [Awsm::Types::ValueType::I32],
    #   code: Bytes[0xC3],
    # )
    # ```
    def initialize(
      @func_index : UInt32,
      @param_count : UInt32,
      @result_count : UInt32,
      @local_count : UInt32,
      @result_types : Array(Awsm::Types::ValueType),
      @code : Bytes,
    )
    end

    # Extracts a serializable `CompiledFunctionEntry` from an already-compiled
    # `Awsm::Runtime::JIT::CompiledJitFunction`.
    #
    # On AArch64, trims trailing zero-padded 32-bit instruction words from the
    # page-aligned `ExecutableBuffer` so only the emitted machine code is stored.
    #
    # - `func_index`: Module-space function index.
    # - `jit_fn`: Live `Awsm::Runtime::JIT::CompiledJitFunction` to snapshot.
    # - `arch`: Target architecture name (defaults to `CacheKey.host_arch`).
    #
    # ```
    # entry = Awsm::Aot::CompiledFunctionEntry.from_jit_function(0_u32, jit_fn)
    # entry.code.size # => compact emitted byte size
    # ```
    def self.from_jit_function(
      func_index : UInt32,
      jit_fn : Awsm::Runtime::JIT::CompiledJitFunction,
      arch : String = CacheKey.host_arch,
    ) : CompiledFunctionEntry
      code = extract_code_bytes(jit_fn.buffer, arch)
      new(
        func_index: func_index,
        param_count: jit_fn.param_count.to_u32,
        result_count: jit_fn.result_count.to_u32,
        local_count: jit_fn.local_count.to_u32,
        result_types: jit_fn.result_types.dup,
        code: code,
      )
    end

    # Allocates a fresh W^X `Awsm::Runtime::JIT::ExecutableBuffer`, copies this
    # entry's machine code into it, seals it executable, and wraps it in a runnable
    # `Awsm::Runtime::JIT::CompiledJitFunction`.
    #
    # ```
    # jit_fn = entry.materialize
    # results = Awsm::Runtime::JIT::Engine.run(jit_fn, [Awsm::Runtime::Value.i32(5)])
    # ```
    def materialize : Awsm::Runtime::JIT::CompiledJitFunction
      buffer = Awsm::Runtime::JIT::ExecutableBuffer.new(@code)
      Awsm::Runtime::JIT::CompiledJitFunction.new(
        buffer: buffer,
        param_count: @param_count.to_i32,
        local_count: @local_count.to_i32,
        result_count: @result_count.to_i32,
        result_types: @result_types.dup,
      )
    end

    private def self.extract_code_bytes(
      buffer : Awsm::Runtime::JIT::ExecutableBuffer,
      arch : String,
    ) : Bytes
      return Bytes.empty if buffer.ptr.null? || buffer.size == 0

      page_slice = buffer.ptr.as(UInt8*).to_slice(buffer.size.to_i32)
      if arch == "aarch64"
        word_count = page_slice.size // 4
        words = buffer.ptr.as(UInt32*).to_slice(word_count)
        last = word_count - 1
        while last >= 0 && words[last] == 0_u32
          last -= 1
        end
        byte_len = (last + 1) * 4
        return Bytes.empty if byte_len == 0
        result = Bytes.new(byte_len)
        page_slice[0, byte_len].copy_to(result)
        result
      else
        result = Bytes.new(page_slice.size)
        page_slice.copy_to(result)
        result
      end
    end
  end

  # Versioned Ahead-of-Time (AOT) compiled WebAssembly module artifact.
  #
  # Packages compiled native machine code entries together with the target
  # architecture, ABI format version, module SHA-256 checksum, optimization tier,
  # and runtime compilation flags (`gas_metering`, `memory64`). Supports compact
  # binary serialization with SHA-256 integrity verification (`#to_bytes` /
  # `Artifact.from_bytes`) and zero-recompilation materialization into runnable
  # `Awsm::Runtime::JIT::CompiledJitFunction` instances (`#materialize`,
  # `#materialize_all`).
  #
  # ```
  # bytes = artifact.to_bytes
  # loaded = Awsm::Aot::Artifact.from_bytes(bytes)
  # jit_fns = loaded.materialize_all
  # ```
  class Artifact
    # AOT binary ABI format version (typically `Awsm::Aot::FORMAT_VERSION`).
    getter format_version : UInt32

    # Target CPU architecture name (e.g., `"aarch64"` or `"x86_64"`).
    getter arch : String

    # SHA-256 hex digest of the source WebAssembly binary.
    getter module_sha256 : String

    # JIT compilation optimization tier used to produce the machine code.
    getter tier : Awsm::Runtime::JIT::Tier

    # Whether native gas metering instructions were emitted.
    getter gas_metering : Bool

    # Whether 64-bit linear memory addressing (`memory64`) was enabled.
    getter memory64 : Bool

    # Compiled function entries contained in this artifact.
    getter functions : Array(CompiledFunctionEntry)

    # Creates a new `Artifact`.
    #
    # - `arch`: Target CPU architecture name (e.g., `"aarch64"`, `"x86_64"`).
    # - `module_sha256`: SHA-256 hex digest of the WebAssembly module.
    # - `tier`: Compilation tier (`Tier::Baseline` or `Tier::Optimized`).
    # - `gas_metering`: Whether native gas metering was enabled.
    # - `memory64`: Whether 64-bit linear memory addressing was enabled.
    # - `functions`: Compiled function entries.
    # - `format_version`: AOT ABI format version (defaults to `FORMAT_VERSION`).
    #
    # ```
    # artifact = Awsm::Aot::Artifact.new(
    #   arch: Awsm::Aot::CacheKey.host_arch,
    #   module_sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    #   tier: Awsm::Runtime::JIT::Tier::Optimized,
    #   gas_metering: false,
    #   memory64: false,
    #   functions: [] of Awsm::Aot::CompiledFunctionEntry,
    # )
    # ```
    def initialize(
      @arch : String,
      @module_sha256 : String,
      @tier : Awsm::Runtime::JIT::Tier,
      @gas_metering : Bool,
      @memory64 : Bool,
      @functions : Array(CompiledFunctionEntry),
      @format_version : UInt32 = FORMAT_VERSION,
    )
    end

    # Returns the `CacheKey` corresponding to this artifact's metadata.
    #
    # ```
    # key = artifact.cache_key
    # cache.put(key, artifact)
    # ```
    def cache_key : CacheKey
      CacheKey.new(
        module_sha256: @module_sha256,
        tier: @tier,
        gas_metering: @gas_metering,
        memory64: @memory64,
        arch: @arch,
        format_version: @format_version,
      )
    end

    # Finds the `CompiledFunctionEntry` with the given module-space `func_index`,
    # or returns `nil` if not present in this artifact.
    #
    # ```
    # if entry = artifact.find_function(0_u32)
    #   puts "Code size: #{entry.code.size} bytes"
    # end
    # ```
    def find_function(func_index : UInt32 | Int32) : CompiledFunctionEntry?
      target = func_index.to_u32
      @functions.find { |entry| entry.func_index == target }
    end

    # Serializes this artifact into the versioned `.awsm-aot` binary format
    # with a trailing SHA-256 integrity checksum.
    #
    # ```
    # bytes = artifact.to_bytes
    # ```
    def to_bytes : Bytes
      Serializer.serialize(self)
    end

    # Deserializes and integrity-checks a `.awsm-aot` binary artifact from `bytes`.
    #
    # Raises `InvalidArtifactError` if the magic header, format version, payload
    # framing, or trailing SHA-256 checksum is invalid.
    #
    # ```
    # artifact = Awsm::Aot::Artifact.from_bytes(bytes)
    # ```
    def self.from_bytes(bytes : Bytes) : Artifact
      Serializer.deserialize(bytes)
    end

    # Materializes a single compiled function by `func_index` into a runnable
    # `Awsm::Runtime::JIT::CompiledJitFunction` backed by a fresh W^X `ExecutableBuffer`.
    #
    # Returns `nil` if `func_index` is not present in this artifact.
    # Raises `UnsupportedArchitectureError` if the host CPU does not support native
    # JIT execution or does not match `artifact.arch`.
    #
    # ```
    # if jit_fn = artifact.materialize(0)
    #   results = Awsm::Runtime::JIT::Engine.run(jit_fn, [Awsm::Runtime::Value.i32(10)])
    # end
    # ```
    def materialize(func_index : UInt32 | Int32) : Awsm::Runtime::JIT::CompiledJitFunction?
      verify_host_architecture!
      entry = find_function(func_index)
      entry ? entry.materialize : nil
    end

    # Materializes all compiled functions in this artifact into a hash mapping
    # module-space function index (`Int32`) to runnable `Awsm::Runtime::JIT::CompiledJitFunction`.
    #
    # Raises `UnsupportedArchitectureError` if the host CPU does not support native
    # JIT execution or does not match `artifact.arch`.
    #
    # ```
    # jit_fns = artifact.materialize_all
    # jit_fns.each do |func_idx, jit_fn|
    #   puts "Materialized func #{func_idx}"
    # end
    # ```
    def materialize_all : Hash(Int32, Awsm::Runtime::JIT::CompiledJitFunction)
      verify_host_architecture!
      result = Hash(Int32, Awsm::Runtime::JIT::CompiledJitFunction).new(initial_capacity: @functions.size)
      @functions.each do |entry|
        result[entry.func_index.to_i32] = entry.materialize
      end
      result
    end

    private def verify_host_architecture! : Nil
      unless Awsm::Runtime::JIT::Engine.supported?
        raise UnsupportedArchitectureError.new(
          "Native JIT execution is not supported on host architecture '#{CacheKey.host_arch}'"
        )
      end
      host = CacheKey.host_arch
      unless @arch == host
        raise UnsupportedArchitectureError.new(
          "Artifact architecture '#{@arch}' does not match host architecture '#{host}'"
        )
      end
    end
  end

  # Binary serializer and verifier for the `.awsm-aot` artifact format.
  #
  # Binary layout (all multi-byte integers little-endian):
  # 1. Magic header: 8 bytes (`"AWSM_AOT"`)
  # 2. Format version: `UInt32` (`Awsm::Aot::FORMAT_VERSION`)
  # 3. Flags: `UInt8` (bit 0 = `gas_metering`, bit 1 = `memory64`)
  # 4. Tier: `UInt8` (`Awsm::Runtime::JIT::Tier#value`)
  # 5. Reserved: `UInt16` (`0_u16`)
  # 6. Architecture: `UInt16` length + UTF-8 bytes
  # 7. Module SHA-256: `UInt16` length + UTF-8 hex bytes
  # 8. Function count: `UInt32`
  # 9. Function table entries (`func_index`, `param_count`, `result_count`,
  #    `local_count`, `result_types`, `code`)
  # 10. Integrity checksum: 32-byte raw SHA-256 digest of all preceding bytes
  #
  # ```
  # bytes = Awsm::Aot::Serializer.serialize(artifact)
  # Awsm::Aot::Serializer.valid?(bytes) # => true
  # restored = Awsm::Aot::Serializer.deserialize(bytes)
  # ```
  module Serializer
    # 8-byte file magic prefix identifying `.awsm-aot` artifacts.
    MAGIC = "AWSM_AOT".to_slice

    # Size in bytes of the trailing SHA-256 integrity checksum.
    CHECKSUM_SIZE = 32

    private FLAG_GAS_METERING = 0x01_u8
    private FLAG_MEMORY64     = 0x02_u8
    private MIN_ARTIFACT_SIZE = MAGIC.size + 4 + 1 + 1 + 2 + 2 + 2 + 4 + CHECKSUM_SIZE

    # Serializes an `Artifact` into compact `.awsm-aot` binary bytes with a
    # trailing 32-byte SHA-256 integrity checksum.
    #
    # ```
    # bytes = Awsm::Aot::Serializer.serialize(artifact)
    # ```
    def self.serialize(artifact : Artifact) : Bytes
      io = IO::Memory.new(256)
      io.write(MAGIC)
      io.write_bytes(artifact.format_version, IO::ByteFormat::LittleEndian)

      flags = 0_u8
      flags |= FLAG_GAS_METERING if artifact.gas_metering
      flags |= FLAG_MEMORY64 if artifact.memory64
      io.write_byte(flags)
      io.write_byte(artifact.tier.value)
      io.write_bytes(0_u16, IO::ByteFormat::LittleEndian)

      write_string_u16(io, artifact.arch)
      write_string_u16(io, artifact.module_sha256)

      io.write_bytes(artifact.functions.size.to_u32, IO::ByteFormat::LittleEndian)
      artifact.functions.each do |fn|
        io.write_bytes(fn.func_index, IO::ByteFormat::LittleEndian)
        io.write_bytes(fn.param_count, IO::ByteFormat::LittleEndian)
        io.write_bytes(fn.result_count, IO::ByteFormat::LittleEndian)
        io.write_bytes(fn.local_count, IO::ByteFormat::LittleEndian)
        io.write_bytes(fn.result_types.size.to_u32, IO::ByteFormat::LittleEndian)
        fn.result_types.each { |vt| io.write_byte(vt.to_byte) }
        io.write_bytes(fn.code.size.to_u32, IO::ByteFormat::LittleEndian)
        io.write(fn.code)
      end

      payload = io.to_slice
      checksum = Digest::SHA256.digest(payload)
      io.write(checksum)
      io.to_slice.dup
    end

    # Deserializes and verifies an `Artifact` from `.awsm-aot` binary `bytes`.
    #
    # Raises `InvalidArtifactError` if the data is truncated, has an invalid
    # magic header, fails SHA-256 checksum verification, uses an unsupported
    # format version, or contains malformed metadata.
    #
    # ```
    # artifact = Awsm::Aot::Serializer.deserialize(bytes)
    # ```
    def self.deserialize(bytes : Bytes) : Artifact
      if bytes.size < MIN_ARTIFACT_SIZE
        raise InvalidArtifactError.new(
          "AOT artifact too small (#{bytes.size} bytes, minimum #{MIN_ARTIFACT_SIZE})"
        )
      end

      unless bytes[0, MAGIC.size] == MAGIC
        raise InvalidArtifactError.new("Invalid AOT artifact magic header")
      end

      payload_len = bytes.size - CHECKSUM_SIZE
      payload = bytes[0, payload_len]
      stored_checksum = bytes[payload_len, CHECKSUM_SIZE]
      computed_checksum = Digest::SHA256.digest(payload)
      unless stored_checksum == computed_checksum
        raise InvalidArtifactError.new("AOT artifact SHA-256 integrity checksum mismatch")
      end

      cursor = Cursor.new(payload, MAGIC.size)

      format_version = cursor.read_u32
      unless format_version == FORMAT_VERSION
        raise InvalidArtifactError.new(
          "Unsupported AOT artifact format version #{format_version} (expected #{FORMAT_VERSION})"
        )
      end

      flags = cursor.read_u8
      if (flags & ~(FLAG_GAS_METERING | FLAG_MEMORY64)) != 0
        raise InvalidArtifactError.new("Unknown AOT artifact flag bits: 0x#{flags.to_s(16)}")
      end
      gas_metering = (flags & FLAG_GAS_METERING) != 0
      memory64 = (flags & FLAG_MEMORY64) != 0

      tier_byte = cursor.read_u8
      tier = Awsm::Runtime::JIT::Tier.from_value?(tier_byte)
      unless tier
        raise InvalidArtifactError.new("Invalid AOT artifact JIT tier value: #{tier_byte}")
      end

      _reserved = cursor.read_u16
      arch = cursor.read_string_u16
      module_sha256 = cursor.read_string_u16

      func_count = cursor.read_u32
      functions = Array(CompiledFunctionEntry).new(Math.min(func_count.to_i32, 1024))
      func_count.times do
        func_index = cursor.read_u32
        param_count = cursor.read_u32
        result_count = cursor.read_u32
        local_count = cursor.read_u32
        rt_count = cursor.read_u32
        result_types = Array(Awsm::Types::ValueType).new(Math.min(rt_count.to_i32, 64))
        rt_count.times do
          vt_byte = cursor.read_u8
          begin
            result_types << Awsm::Types::ValueType.from_byte(vt_byte)
          rescue Awsm::Error::ParseError
            raise InvalidArtifactError.new("Invalid WebAssembly ValueType byte: 0x#{vt_byte.to_s(16)}")
          end
        end
        code_len = cursor.read_u32
        code = cursor.read_bytes(code_len.to_i32)
        functions << CompiledFunctionEntry.new(
          func_index: func_index,
          param_count: param_count,
          result_count: result_count,
          local_count: local_count,
          result_types: result_types,
          code: code,
        )
      end

      unless cursor.eof?
        raise InvalidArtifactError.new(
          "Unexpected trailing data in AOT artifact payload (#{cursor.remaining} bytes remaining)"
        )
      end

      Artifact.new(
        arch: arch,
        module_sha256: module_sha256,
        tier: tier,
        gas_metering: gas_metering,
        memory64: memory64,
        functions: functions,
        format_version: format_version,
      )
    end

    # Returns `true` if `bytes` represents a syntactically and cryptographically
    # valid `.awsm-aot` artifact, or `false` otherwise.
    #
    # ```
    # Awsm::Aot::Serializer.valid?(artifact.to_bytes) # => true
    # Awsm::Aot::Serializer.valid?(Bytes[0, 1, 2])    # => false
    # ```
    def self.valid?(bytes : Bytes) : Bool
      deserialize(bytes)
      true
    rescue InvalidArtifactError
      false
    end

    private def self.write_string_u16(io : IO::Memory, str : String) : Nil
      slice = str.to_slice
      if slice.size > UInt16::MAX
        raise InvalidArtifactError.new("String field exceeds 65535 bytes")
      end
      io.write_bytes(slice.size.to_u16, IO::ByteFormat::LittleEndian)
      io.write(slice)
    end

    private struct Cursor
      def initialize(@bytes : Bytes, @pos : Int32 = 0)
      end

      def remaining : Int32
        @bytes.size - @pos
      end

      def eof? : Bool
        @pos == @bytes.size
      end

      def read_u8 : UInt8
        ensure_available(1)
        val = @bytes[@pos]
        @pos += 1
        val
      end

      def read_u16 : UInt16
        ensure_available(2)
        val = IO::ByteFormat::LittleEndian.decode(UInt16, @bytes[@pos, 2])
        @pos += 2
        val
      end

      def read_u32 : UInt32
        ensure_available(4)
        val = IO::ByteFormat::LittleEndian.decode(UInt32, @bytes[@pos, 4])
        @pos += 4
        val
      end

      def read_bytes(len : Int32) : Bytes
        if len < 0
          raise InvalidArtifactError.new("Negative length in AOT artifact")
        end
        ensure_available(len)
        result = Bytes.new(len)
        @bytes[@pos, len].copy_to(result) if len > 0
        @pos += len
        result
      end

      def read_string_u16 : String
        len = read_u16.to_i32
        ensure_available(len)
        str = String.new(@bytes[@pos, len])
        @pos += len
        str
      end

      private def ensure_available(n : Int32) : Nil
        if @pos + n > @bytes.size
          raise InvalidArtifactError.new(
            "Unexpected end of AOT artifact (needed #{n} bytes at offset #{@pos}, size #{@bytes.size})"
          )
        end
      end
    end
  end
end

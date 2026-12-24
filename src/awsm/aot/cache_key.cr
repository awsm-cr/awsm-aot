require "digest/sha256"

module Awsm::Aot
  # Current AOT binary artifact ABI format version.
  #
  # Incremented whenever the `.awsm-aot` binary layout or `JitContext` calling
  # convention changes in a backwards-incompatible way.
  FORMAT_VERSION = 1_u32

  # Content-addressed cache key identifying a compiled WebAssembly module artifact.
  #
  # Combines the target CPU architecture, AOT binary ABI `format_version`,
  # SHA-256 hex digest of the WebAssembly module, JIT optimization `tier`,
  # `gas_metering` flag, and `memory64` flag into a deterministic SHA-256
  # `digest` suitable for content-addressed disk lookup.
  #
  # ```
  # key = Awsm::Aot::CacheKey.new(
  #   module_sha256: Awsm::Aot::CacheKey.sha256_hex(wasm_bytes),
  #   tier: Awsm::Runtime::JIT::Tier::Optimized,
  #   gas_metering: false,
  #   memory64: false,
  # )
  # key.digest   # => 64-character lowercase SHA-256 hex string
  # key.filename # => "<digest>.awsm-aot"
  # ```
  struct CacheKey
    # Target CPU architecture name (e.g., `"aarch64"` or `"x86_64"`).
    getter arch : String

    # AOT binary artifact format version (defaults to `Awsm::Aot::FORMAT_VERSION`).
    getter format_version : UInt32

    # SHA-256 hex digest of the source WebAssembly binary or canonical module bytes.
    getter module_sha256 : String

    # JIT compilation optimization tier (`Tier::Baseline` or `Tier::Optimized`).
    getter tier : Awsm::Runtime::JIT::Tier

    # Whether native gas metering instructions were emitted into the machine code.
    getter gas_metering : Bool

    # Whether 64-bit linear memory addressing (`memory64`) was enabled.
    getter memory64 : Bool

    # Returns the detected CPU architecture name for the current host platform
    # (`"aarch64"`, `"x86_64"`, or `"unknown"`).
    #
    # ```
    # Awsm::Aot::CacheKey.host_arch # => "aarch64" (on Apple Silicon / ARM64)
    # ```
    def self.host_arch : String
      Awsm::Runtime::JIT::Engine.architecture
    end

    # Computes the lowercase 64-character SHA-256 hexadecimal digest of `bytes`.
    #
    # ```
    # Awsm::Aot::CacheKey.sha256_hex("hello".to_slice)
    # # => "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
    # ```
    def self.sha256_hex(bytes : Bytes) : String
      Digest::SHA256.hexdigest(bytes)
    end

    # Constructs a `CacheKey` directly from raw WebAssembly binary bytes by
    # hashing them with SHA-256.
    #
    # - `wasm_bytes`: Raw WebAssembly binary (`.wasm`) or canonical source bytes.
    # - `tier`: Compilation tier (defaults to `Awsm::Runtime::JIT::Tier::Optimized`).
    # - `gas_metering`: Whether native gas metering is enabled (defaults to `false`).
    # - `memory64`: Whether 64-bit linear memory addressing is enabled (defaults to `false`).
    # - `arch`: Target CPU architecture (defaults to `CacheKey.host_arch`).
    # - `format_version`: AOT ABI format version (defaults to `FORMAT_VERSION`).
    #
    # ```
    # key = Awsm::Aot::CacheKey.from_wasm_bytes(
    #   Bytes[0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00],
    #   tier: Awsm::Runtime::JIT::Tier::Optimized,
    # )
    # ```
    def self.from_wasm_bytes(
      wasm_bytes : Bytes,
      tier : Awsm::Runtime::JIT::Tier = Awsm::Runtime::JIT::Tier::Optimized,
      gas_metering : Bool = false,
      memory64 : Bool = false,
      arch : String = host_arch,
      format_version : UInt32 = FORMAT_VERSION,
    ) : CacheKey
      new(
        module_sha256: sha256_hex(wasm_bytes),
        tier: tier,
        gas_metering: gas_metering,
        memory64: memory64,
        arch: arch,
        format_version: format_version,
      )
    end

    # Creates a new `CacheKey` from explicit compilation parameters.
    #
    # - `module_sha256`: SHA-256 hex digest of the WebAssembly module.
    # - `tier`: Compilation tier (defaults to `Awsm::Runtime::JIT::Tier::Optimized`).
    # - `gas_metering`: Whether native gas metering is enabled (defaults to `false`).
    # - `memory64`: Whether 64-bit linear memory addressing is enabled (defaults to `false`).
    # - `arch`: Target CPU architecture (defaults to `CacheKey.host_arch`).
    # - `format_version`: AOT ABI format version (defaults to `FORMAT_VERSION`).
    #
    # ```
    # key = Awsm::Aot::CacheKey.new(
    #   module_sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    #   tier: Awsm::Runtime::JIT::Tier::Baseline,
    # )
    # ```
    def initialize(
      @module_sha256 : String,
      @tier : Awsm::Runtime::JIT::Tier = Awsm::Runtime::JIT::Tier::Optimized,
      @gas_metering : Bool = false,
      @memory64 : Bool = false,
      @arch : String = CacheKey.host_arch,
      @format_version : UInt32 = FORMAT_VERSION,
    )
    end

    # Computes the deterministic 64-character lowercase SHA-256 hex digest
    # uniquely identifying this key's architecture, format version, module digest,
    # optimization tier, gas metering setting, and memory64 setting.
    #
    # ```
    # key = Awsm::Aot::CacheKey.new(module_sha256: "abc123")
    # key.digest.size # => 64
    # ```
    def digest : String
      io = IO::Memory.new(128)
      io.write("awsm-aot-key-v1".to_slice)
      io.write_bytes(@format_version, IO::ByteFormat::LittleEndian)
      io.write_bytes(@arch.bytesize.to_u32, IO::ByteFormat::LittleEndian)
      io.write(@arch.to_slice)
      io.write_bytes(@module_sha256.bytesize.to_u32, IO::ByteFormat::LittleEndian)
      io.write(@module_sha256.to_slice)
      io.write_byte(@tier.value)
      io.write_byte(@gas_metering ? 1_u8 : 0_u8)
      io.write_byte(@memory64 ? 1_u8 : 0_u8)
      Digest::SHA256.hexdigest(io.to_slice)
    end

    # Returns the canonical `.awsm-aot` cache filename for this key.
    #
    # ```
    # key = Awsm::Aot::CacheKey.new(module_sha256: "abc123")
    # key.filename.ends_with?(".awsm-aot") # => true
    # ```
    def filename : String
      "#{digest}.awsm-aot"
    end
  end
end

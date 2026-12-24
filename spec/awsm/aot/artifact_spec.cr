require "../../spec_helper"

describe Awsm::Aot::Artifact do
  it "round-trips through compact binary serialization with integrity checksum" do
    entry0 = Awsm::Aot::CompiledFunctionEntry.new(
      func_index: 0_u32,
      param_count: 2_u32,
      result_count: 1_u32,
      local_count: 3_u32,
      result_types: [Awsm::Types::ValueType::I32],
      code: Bytes[0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08],
    )
    entry1 = Awsm::Aot::CompiledFunctionEntry.new(
      func_index: 4_u32,
      param_count: 1_u32,
      result_count: 2_u32,
      local_count: 5_u32,
      result_types: [Awsm::Types::ValueType::I64, Awsm::Types::ValueType::F64],
      code: Bytes[0xDE, 0xAD, 0xBE, 0xEF],
    )

    artifact = Awsm::Aot::Artifact.new(
      arch: "aarch64",
      module_sha256: "0123456789abcdef" * 4,
      tier: Awsm::Runtime::JIT::Tier::Optimized,
      gas_metering: true,
      memory64: true,
      functions: [entry0, entry1],
    )

    bytes = artifact.to_bytes
    bytes[0, 8].should eq("AWSM_AOT".to_slice)
    Awsm::Aot::Serializer.valid?(bytes).should be_true

    loaded = Awsm::Aot::Artifact.from_bytes(bytes)
    loaded.format_version.should eq(Awsm::Aot::FORMAT_VERSION)
    loaded.arch.should eq("aarch64")
    loaded.module_sha256.should eq("0123456789abcdef" * 4)
    loaded.tier.should eq(Awsm::Runtime::JIT::Tier::Optimized)
    loaded.gas_metering.should be_true
    loaded.memory64.should be_true
    loaded.cache_key.should eq(artifact.cache_key)
    loaded.functions.size.should eq(2)

    f0 = loaded.find_function(0).not_nil!
    f0.param_count.should eq(2_u32)
    f0.result_count.should eq(1_u32)
    f0.local_count.should eq(3_u32)
    f0.result_types.should eq([Awsm::Types::ValueType::I32])
    f0.code.should eq(entry0.code)

    f4 = loaded.find_function(4_u32).not_nil!
    f4.result_types.should eq([Awsm::Types::ValueType::I64, Awsm::Types::ValueType::F64])
    f4.code.should eq(entry1.code)

    loaded.find_function(99).should be_nil
  end

  it "rejects truncated, invalid-magic, tampered, and unsupported-version artifacts" do
    artifact = Awsm::Aot::Artifact.new(
      arch: Awsm::Aot::CacheKey.host_arch,
      module_sha256: "f" * 64,
      tier: Awsm::Runtime::JIT::Tier::Baseline,
      gas_metering: false,
      memory64: false,
      functions: [
        Awsm::Aot::CompiledFunctionEntry.new(
          func_index: 0_u32,
          param_count: 0_u32,
          result_count: 1_u32,
          local_count: 0_u32,
          result_types: [Awsm::Types::ValueType::I32],
          code: Bytes[0xAA, 0xBB, 0xCC, 0xDD],
        ),
      ],
    )
    valid_bytes = artifact.to_bytes

    # Too short
    expect_raises(Awsm::Aot::InvalidArtifactError, /too small/) do
      Awsm::Aot::Artifact.from_bytes(Bytes[1, 2, 3])
    end

    # Bad magic
    bad_magic = valid_bytes.dup
    bad_magic[0] = 'X'.ord.to_u8
    expect_raises(Awsm::Aot::InvalidArtifactError, /magic/) do
      Awsm::Aot::Artifact.from_bytes(bad_magic)
    end

    # Tampered payload byte (breaks SHA-256 integrity checksum)
    tampered = valid_bytes.dup
    tampered[valid_bytes.size - 35] ^= 0xFF_u8
    Awsm::Aot::Serializer.valid?(tampered).should be_false
    expect_raises(Awsm::Aot::InvalidArtifactError, /checksum/) do
      Awsm::Aot::Artifact.from_bytes(tampered)
    end

    # Truncated
    expect_raises(Awsm::Aot::InvalidArtifactError) do
      Awsm::Aot::Artifact.from_bytes(valid_bytes[0, valid_bytes.size - 4])
    end

    # Unsupported format version (with re-signed checksum)
    bad_ver_artifact = Awsm::Aot::Artifact.new(
      arch: Awsm::Aot::CacheKey.host_arch,
      module_sha256: "f" * 64,
      tier: Awsm::Runtime::JIT::Tier::Baseline,
      gas_metering: false,
      memory64: false,
      functions: [] of Awsm::Aot::CompiledFunctionEntry,
      format_version: 999_u32,
    )
    expect_raises(Awsm::Aot::InvalidArtifactError, /format version/) do
      Awsm::Aot::Artifact.from_bytes(bad_ver_artifact.to_bytes)
    end
  end

  it "raises UnsupportedArchitectureError when materializing a foreign architecture" do
    artifact = Awsm::Aot::Artifact.new(
      arch: "riscv64",
      module_sha256: "a" * 64,
      tier: Awsm::Runtime::JIT::Tier::Optimized,
      gas_metering: false,
      memory64: false,
      functions: [
        Awsm::Aot::CompiledFunctionEntry.new(
          func_index: 0_u32,
          param_count: 0_u32,
          result_count: 0_u32,
          local_count: 0_u32,
          result_types: [] of Awsm::Types::ValueType,
          code: Bytes[0x00, 0x00, 0x00, 0x00],
        ),
      ],
    )

    expect_raises(Awsm::Aot::UnsupportedArchitectureError) do
      artifact.materialize(0)
    end
    expect_raises(Awsm::Aot::UnsupportedArchitectureError) do
      artifact.materialize_all
    end
  end
end

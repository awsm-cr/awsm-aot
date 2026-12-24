require "../../spec_helper"

describe Awsm::Aot::CacheKey do
  it "detects the host architecture" do
    arch = Awsm::Aot::CacheKey.host_arch
    arch.should eq(Awsm::Runtime::JIT::Engine.architecture)
    ["aarch64", "x86_64", "unknown"].should contain(arch)
  end

  it "computes deterministic SHA-256 digests and filenames" do
    wasm = Bytes[0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00]
    k1 = Awsm::Aot::CacheKey.from_wasm_bytes(wasm)
    k2 = Awsm::Aot::CacheKey.from_wasm_bytes(wasm)

    k1.digest.size.should eq(64)
    k1.digest.should eq(k2.digest)
    k1.filename.should eq("#{k1.digest}.awsm-aot")
    k1.module_sha256.should eq(Awsm::Aot::CacheKey.sha256_hex(wasm))
  end

  it "changes digest when any key component changes" do
    base = Awsm::Aot::CacheKey.new(
      module_sha256: "a" * 64,
      tier: Awsm::Runtime::JIT::Tier::Optimized,
      gas_metering: false,
      memory64: false,
      arch: "aarch64",
      format_version: Awsm::Aot::FORMAT_VERSION,
    )

    variants = [
      Awsm::Aot::CacheKey.new(module_sha256: "b" * 64, tier: base.tier, gas_metering: base.gas_metering, memory64: base.memory64, arch: base.arch, format_version: base.format_version),
      Awsm::Aot::CacheKey.new(module_sha256: base.module_sha256, tier: Awsm::Runtime::JIT::Tier::Baseline, gas_metering: base.gas_metering, memory64: base.memory64, arch: base.arch, format_version: base.format_version),
      Awsm::Aot::CacheKey.new(module_sha256: base.module_sha256, tier: base.tier, gas_metering: true, memory64: base.memory64, arch: base.arch, format_version: base.format_version),
      Awsm::Aot::CacheKey.new(module_sha256: base.module_sha256, tier: base.tier, gas_metering: base.gas_metering, memory64: true, arch: base.arch, format_version: base.format_version),
      Awsm::Aot::CacheKey.new(module_sha256: base.module_sha256, tier: base.tier, gas_metering: base.gas_metering, memory64: base.memory64, arch: "x86_64", format_version: base.format_version),
      Awsm::Aot::CacheKey.new(module_sha256: base.module_sha256, tier: base.tier, gas_metering: base.gas_metering, memory64: base.memory64, arch: base.arch, format_version: Awsm::Aot::FORMAT_VERSION + 1_u32),
    ]

    digests = Set(String).new
    digests << base.digest
    variants.each do |v|
      v.digest.should_not eq(base.digest)
      digests << v.digest
    end
    digests.size.should eq(variants.size + 1)
  end
end

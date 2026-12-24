require "./spec_helper"

describe Awsm::Aot::Key do
  it "depends on the module, metering and architecture" do
    wasm = "module".to_slice
    keys = [
      Awsm::Aot::Key.new(wasm, metered: false, architecture: :a_arch64),
      Awsm::Aot::Key.new(wasm, metered: true, architecture: :a_arch64),
      Awsm::Aot::Key.new(wasm, metered: false, architecture: :x86_64),
      Awsm::Aot::Key.new("modulf".to_slice, metered: false, architecture: :a_arch64),
    ]
    keys.map(&.to_s).uniq!.size.should eq(4)
    Awsm::Aot::Key.new(wasm.dup, metered: false, architecture: :a_arch64).should eq(keys[0])
  end

  it "is written as the hexadecimal digest" do
    key.digest.size.should eq(32)
    key.to_s.should eq(key.digest.hexstring)
  end
end

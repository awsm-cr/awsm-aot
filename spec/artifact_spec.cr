require "./spec_helper"

describe Awsm::Aot::Artifact do
  functions = [compiled(3, Bytes[1, 2, 3]), Awsm::JIT::CompiledFunction.new(4, Bytes.empty, [] of Awsm::JIT::CompiledFunction::Site, [] of Awsm::JIT::CompiledFunction::Handler)]
  data = Awsm::Aot::Artifact.encode(functions)

  it "restores where loops continue" do
    site = Awsm::JIT::CompiledFunction::Site.new(2, 7)
    function = Awsm::JIT::CompiledFunction.new(0, Bytes[1, 2, 3], [site], [] of Awsm::JIT::CompiledFunction::Handler, [site, site], 1, [site])
    Awsm::Aot::Artifact.decode(Awsm::Aot::Artifact.encode([function])).should eq [function]
  end

  it "restores functions with their sites and handlers" do
    Awsm::Aot::Artifact.decode(data).should eq(functions)
    Awsm::Aot::Artifact.decode(Awsm::Aot::Artifact.encode([] of Awsm::JIT::CompiledFunction)).should be_empty
  end

  it "rejects data cut off anywhere, or with something after it" do
    data.size.times do |size|
      expect_raises(Awsm::Aot::InvalidArtifactError) { Awsm::Aot::Artifact.decode(data[0, size]) }
    end
    expect_raises(Awsm::Aot::InvalidArtifactError) { Awsm::Aot::Artifact.decode(data + Bytes[0]) }
  end

  it "either decodes or rejects data with any byte changed" do
    data.size.times do |position|
      {0x00_u8, 0x7f_u8, 0x80_u8, 0xff_u8}.each do |byte|
        changed = data.dup
        changed[position] = byte
        begin
          Awsm::Aot::Artifact.decode(changed)
        rescue Awsm::Aot::InvalidArtifactError
        end
      end
    end
  end

  it "rejects offsets outside of the code and functions out of order" do
    site = Awsm::JIT::CompiledFunction::Site.new(4, 0)
    outside = Awsm::JIT::CompiledFunction.new(0, Bytes[1, 2, 3], [site], [] of Awsm::JIT::CompiledFunction::Handler)
    expect_raises(Awsm::Aot::InvalidArtifactError, /outside/) { Awsm::Aot::Artifact.decode(Awsm::Aot::Artifact.encode([outside])) }
    expect_raises(Awsm::Aot::InvalidArtifactError, /order/) { Awsm::Aot::Artifact.decode(Awsm::Aot::Artifact.encode([functions[0], functions[0]])) }
  end
end

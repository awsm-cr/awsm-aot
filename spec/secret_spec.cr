require "./spec_helper"

describe Awsm::Aot::Secret do
  it "creates a key only the user can access, and reads it again" do
    with_directory do |directory|
      path = File.join(directory, "new", "aot.key")
      secret = Awsm::Aot::Secret.new(path)
      secret.path.should eq(path)
      info = File.info(path)
      info.permissions.value.should eq(0o600)
      info.size.should eq(Awsm::Aot::Secret::SIZE)
      File.info(File.dirname(path)).permissions.value.should eq(0o700)
      Dir.children(File.dirname(path)).should eq(["aot.key"])

      signature = secret.sign("data".to_slice)
      Awsm::Aot::Secret.new(path).signed?(signature, "data".to_slice).should be_true
      Awsm::Aot::Secret.new(File.join(directory, "other")).signed?(signature, "data".to_slice).should be_false
    end
  end

  it "computes HMAC-SHA256 over the digest of all parts" do
    with_directory do |directory|
      path = File.join(directory, "aot.key")
      File.write(path, "k" * 32, perm: 0o600)
      signature = Awsm::Aot::Secret.new(path).sign("ab".to_slice, "c".to_slice)
      # printf abc | openssl dgst -sha256 -binary | openssl dgst -sha256 -hmac kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk
      signature.hexstring.should eq("b4a161ad0318299b0ff3b054f792482d0c142538ae54b3adadd4f853776f1275")
    end
  end

  it "agrees on one key if created several times at once" do
    with_directory do |directory|
      context = Fiber::ExecutionContext::Parallel.new("secrets", 8)
      50.times do |i|
        path = File.join(directory, i.to_s, "new", "aot.key")
        signatures = Channel(Bytes | Exception).new
        8.times do
          context.spawn do
            signatures.send(Awsm::Aot::Secret.new(path).sign(Bytes[1]))
          rescue error
            signatures.send(error)
          end
        end
        results = Array.new(8) { signatures.receive }
        results.select(Exception).should be_empty
        results.uniq.size.should eq(1)
        Dir.children(File.dirname(path)).should eq(["aot.key"])
      end
    end
  end

  it "rejects a key others could read, or a damaged one" do
    with_directory do |directory|
      path = File.join(directory, "aot.key")
      Awsm::Aot::Secret.new(path)
      {0o640, 0o604, 0o620}.each do |mode|
        File.chmod(path, mode)
        expect_raises(Awsm::Aot::InsecurePathError, /accessed/) { Awsm::Aot::Secret.new(path) }
      end
      File.write(path, "short")
      File.chmod(path, 0o600)
      expect_raises(Awsm::Aot::Error, /damaged/) { Awsm::Aot::Secret.new(path) }
    end
  end

  it "rejects a directory, or parent of it, that others could write to" do
    with_directory do |directory|
      path = File.join(directory, "a", "b", "aot.key")
      Awsm::Aot::Secret.new(path)
      {"a/b", "a"}.each do |exposed|
        File.chmod(File.join(directory, exposed), 0o770)
        expect_raises(Awsm::Aot::InsecurePathError, /written/) { Awsm::Aot::Secret.new(path) }
        File.chmod(File.join(directory, exposed), 0o700)
      end
      # Others may create files in a sticky directory, but not rename "b".
      File.chmod(File.join(directory, "a"), 0o1777)
      Awsm::Aot::Secret.new(path)
    end
  end

  it "does not show the key" do
    with_directory do |directory|
      path = File.join(directory, "aot.key")
      File.write(path, "k" * 32, perm: 0o600)
      Awsm::Aot::Secret.new(path).inspect.should eq("#<Awsm::Aot::Secret #{path}>")
    end
  end

  it "keeps the key in the configuration directory by default" do
    previous = ENV["XDG_CONFIG_HOME"]?
    ENV["XDG_CONFIG_HOME"] = "/config"
    Awsm::Aot::Secret.default_path.should eq("/config/awsm/aot.key")
    ENV.delete("XDG_CONFIG_HOME")
    Awsm::Aot::Secret.default_path.should eq(Path.home.join(".config/awsm/aot.key").to_s)
  ensure
    ENV["XDG_CONFIG_HOME"] = previous
  end
end

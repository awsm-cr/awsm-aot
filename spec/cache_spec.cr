require "./spec_helper"

private def entry(cache : Awsm::Aot::Cache, key : Awsm::Aot::Key) : String
  File.join(cache.directory, "#{key}.aot")
end

describe Awsm::Aot::Cache do
  functions = [compiled(0, Bytes[1, 2, 3, 4])]

  it "returns what was stored, also to another process with the same secret" do
    with_cache do |cache, directory|
      cache.load(key).should be_nil
      cache.store(key, functions)
      cache.load(key).should eq(functions)
      cache.load(key("other")).should be_nil
      File.info(entry(cache, key)).permissions.value.should eq(0o600)
      Dir.children(cache.directory).size.should eq(1)

      again = Awsm::Aot::Cache.new(cache.directory, Awsm::Aot::Secret.new(File.join(directory, "config", "aot.key")))
      again.load(key).should eq(functions)
    end
  end

  it "rejects and deletes an entry with any byte changed, or cut off" do
    with_cache do |cache, _|
      cache.store(key, functions)
      path = entry(cache, key)
      original = File.read(path).to_slice
      original.size.times do |position|
        changed = original.dup
        changed[position] ^= 1
        File.write(path, changed)
        cache.load(key).should be_nil
        File.exists?(path).should be_false
        File.write(path, original[0, position])
        cache.load(key).should be_nil
      end
      File.write(path, original)
      cache.load(key).should eq(functions)
    end
  end

  it "rejects entries signed with another secret, or moved to another key" do
    with_cache do |cache, directory|
      forger = Awsm::Aot::Cache.new(cache.directory, Awsm::Aot::Secret.new(File.join(directory, "forger")))
      forger.store(key, functions)
      cache.load(key).should be_nil

      cache.store(key, functions)
      File.rename(entry(cache, key), entry(cache, key("other")))
      cache.load(key("other")).should be_nil
    end
  end

  it "does not read entries that are not files, or too large" do
    with_cache do |cache, _|
      File.open(entry(cache, key), "w", &.truncate(Awsm::Aot::Cache::MAX_ENTRY_SIZE + 1))
      cache.load(key).should be_nil
      File.exists?(entry(cache, key)).should be_false
      Dir.mkdir(entry(cache, key))
      cache.load(key).should be_nil
    end
  end

  it "compiles only once, and even if storing fails" do
    with_cache do |cache, _|
      compiled = 0
      2.times { cache.fetch(key) { compiled += 1; functions }.should eq(functions) }
      compiled.should eq(1)

      Dir.delete(cache.directory) if cache.clear.nil?
      expect_raises(Awsm::Aot::Error, /Cannot write/) { cache.store(key, functions) }
      cache.fetch(key) { functions }.should eq(functions)
    end
  end

  it "deletes the entries not used for the longest time when full" do
    large = [compiled(0, Bytes.new(1000))]
    with_cache(max_bytes: 2500) do |cache, _|
      keys = Array.new(3) { |i| key(i.to_s) }
      keys[0, 2].each_with_index do |key, i|
        cache.store(key, large)
        File.touch(entry(cache, key), Time.utc - (10 - i).minutes)
      end
      cache.load(keys[0]).should_not be_nil
      cache.store(keys[2], large)
      keys.map { |key| !cache.load(key).nil? }.should eq([true, false, true])

      cache.store(key("huge"), [compiled(0, Bytes.new(3000))])
      cache.load(key("huge")).should be_nil
      cache.load(keys[2]).should_not be_nil
      cache.max_bytes.should eq(2500)
    end
  end

  it "only ever deletes its own files, including those a crash left" do
    with_cache do |cache, _|
      other = File.join(cache.directory, "notes.txt")
      abandoned, active = {"a", "b"}.map { |digit| File.join(cache.directory, "#{digit * 32}.tmp") }
      {other, abandoned, active}.each { |path| File.write(path, "") }
      File.touch(abandoned, Time.utc - 2.hours)
      cache.store(key, functions)
      {other, abandoned, active}.map { |path| File.exists?(path) }.should eq({true, false, true})
      cache.clear
      Dir.children(cache.directory).should eq(["notes.txt"])
    end
  end

  it "rejects directories others could write to, and a secret inside" do
    with_cache do |cache, directory|
      secret = Awsm::Aot::Secret.new(File.join(cache.directory, "aot.key"))
      expect_raises(Awsm::Aot::Error, /secret/) { Awsm::Aot::Cache.new(cache.directory, secret) }
      safe = Awsm::Aot::Secret.new(File.join(directory, "config", "aot.key"))
      File.chmod(cache.directory, 0o777)
      expect_raises(Awsm::Aot::InsecurePathError) { Awsm::Aot::Cache.new(cache.directory, safe) }
      File.write(File.join(directory, "file"), "")
      expect_raises(Awsm::Aot::Error) { Awsm::Aot::Cache.new(File.join(directory, "file"), safe) }
    end
  end

  it "can be used by many fibers at once" do
    with_cache do |cache, _|
      results = Channel(Bool).new
      16.times do |i|
        spawn do
          code = [compiled(0, Bytes.new(100, (i % 4).to_u8))]
          results.send((1..20).all? { cache.store(key((i % 4).to_s), code); (cache.load(key((i % 4).to_s)) || code) == code })
        end
      end
      Array.new(16) { results.receive }.all?.should be_true
    end
  end

  it "is in the cache directory of the user by default" do
    previous = ENV["XDG_CACHE_HOME"]?
    ENV["XDG_CACHE_HOME"] = "/cache"
    Awsm::Aot::Cache.default_directory.should eq("/cache/awsm/aot")
  ensure
    ENV["XDG_CACHE_HOME"] = previous
  end
end

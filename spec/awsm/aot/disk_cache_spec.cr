require "../../spec_helper"

private def make_dummy_artifact(tag : String, code_size : Int32 = 32) : {Awsm::Aot::CacheKey, Awsm::Aot::Artifact}
  sha = Awsm::Aot::CacheKey.sha256_hex(tag.to_slice)
  code = Bytes.new(code_size) { |i| (i % 251).to_u8 }
  artifact = Awsm::Aot::Artifact.new(
    arch: Awsm::Aot::CacheKey.host_arch,
    module_sha256: sha,
    tier: Awsm::Runtime::JIT::Tier::Optimized,
    gas_metering: false,
    memory64: false,
    functions: [
      Awsm::Aot::CompiledFunctionEntry.new(
        func_index: 0_u32,
        param_count: 1_u32,
        result_count: 1_u32,
        local_count: 1_u32,
        result_types: [Awsm::Types::ValueType::I32],
        code: code,
      ),
    ],
  )
  {artifact.cache_key, artifact}
end

describe Awsm::Aot::DiskCache do
  it "supports put, get, fetch, delete, clear, and accurate stats" do
    with_temp_cache_dir do |dir|
      cache = Awsm::Aot::DiskCache.new(dir)
      key, artifact = make_dummy_artifact("mod-alpha")

      cache.get(key).should be_nil
      cache.stats.misses.should eq(1_i64)
      cache.stats.hits.should eq(0_i64)
      cache.stats.entry_count.should eq(0_i64)

      compiled_count = 0
      fetched = cache.fetch(key) do
        compiled_count += 1
        artifact
      end
      compiled_count.should eq(1)
      fetched.module_sha256.should eq(artifact.module_sha256)

      # Second fetch is a disk hit and does not invoke the block
      fetched2 = cache.fetch(key) do
        compiled_count += 1
        artifact
      end
      compiled_count.should eq(1)
      fetched2.functions.size.should eq(1)

      stats = cache.stats
      stats.entry_count.should eq(1_i64)
      stats.total_bytes.should be > 0_i64
      stats.hits.should eq(1_i64)
      stats.misses.should eq(2_i64)

      cache.delete(key).should be_true
      cache.delete(key).should be_false
      cache.stats.entry_count.should eq(0_i64)

      # Put two entries then clear
      k1, a1 = make_dummy_artifact("mod-1")
      k2, a2 = make_dummy_artifact("mod-2")
      cache.put(k1, a1)
      cache.put(k2, a2)
      cache.stats.entry_count.should eq(2_i64)

      cache.clear
      cache.stats.entry_count.should eq(0_i64)
      cache.stats.total_bytes.should eq(0_i64)
    end
  end

  it "detects and evicts corrupt or metadata-mismatched cache files" do
    with_temp_cache_dir do |dir|
      cache = Awsm::Aot::DiskCache.new(dir)
      key, artifact = make_dummy_artifact("mod-corrupt")
      cache.put(key, artifact)

      # Corrupt the on-disk file
      file_path = File.join(dir, key.filename)
      File.exists?(file_path).should be_true
      File.write(file_path, "corrupted bytes!".to_slice)

      cache.get(key).should be_nil
      File.exists?(file_path).should be_false

      # Write a valid artifact for key2 into key's filename (metadata mismatch)
      _, other_artifact = make_dummy_artifact("mod-other")
      File.write(file_path, other_artifact.to_bytes)
      cache.get(key).should be_nil
      File.exists?(file_path).should be_false
    end
  end

  it "evicts least-recently-used entries when exceeding max_bytes" do
    with_temp_cache_dir do |dir|
      k1, a1 = make_dummy_artifact("lru-1", 512)
      k2, a2 = make_dummy_artifact("lru-2", 512)
      k3, a3 = make_dummy_artifact("lru-3", 512)

      single_size = a1.to_bytes.size.to_i64
      # Allow 2 entries, not 3
      budget = single_size * 2 + 64_i64
      cache = Awsm::Aot::DiskCache.new(dir, max_bytes: budget)

      cache.put(k1, a1)
      # Set distinct mtimes so ordering is deterministic even on coarse filesystems
      old_time = Time.utc - 30.seconds
      mid_time = Time.utc - 15.seconds
      File.utime(old_time, old_time, File.join(dir, k1.filename))

      cache.put(k2, a2)
      File.utime(mid_time, mid_time, File.join(dir, k2.filename))

      # Touch k1 via get so k2 becomes the oldest (LRU)
      cache.get(k1).should_not be_nil

      # Adding k3 should evict k2 (oldest mtime), keeping k1 and k3
      cache.put(k3, a3)

      cache.stats.entry_count.should eq(2_i64)
      cache.stats.total_bytes.should be <= budget
      cache.get(k2).should be_nil
      cache.get(k1).should_not be_nil
      cache.get(k3).should_not be_nil
    end
  end

  it "is safe under concurrent multi-fiber / -Dmt reads and writes" do
    with_temp_cache_dir do |dir|
      cache = Awsm::Aot::DiskCache.new(dir)
      items = Array.new(8) { |i| make_dummy_artifact("concurrent-#{i}", 256) }

      done = Channel(Nil).new
      worker_count = 16
      worker_count.times do |w|
        spawn do
          20.times do |iter|
            key, artifact = items[(w + iter) % items.size]
            loaded = cache.fetch(key) { artifact }
            loaded.module_sha256.should eq(artifact.module_sha256)
            cache.put(key, artifact) if iter % 5 == 0
            _ = cache.stats
          end
          done.send(nil)
        end
      end

      worker_count.times { done.receive }
      cache.stats.entry_count.should eq(items.size.to_i64)
    end
  end
end

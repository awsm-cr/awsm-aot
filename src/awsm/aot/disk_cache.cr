require "random/secure"
require "sync"
require "./errors"
require "./cache_key"
require "./artifact"

module Awsm::Aot
  # Snapshot of `DiskCache` storage utilization and lookup counters.
  #
  # ```
  # stats = cache.stats
  # puts "Entries: #{stats.entry_count}, Bytes: #{stats.total_bytes}"
  # puts "Hits: #{stats.hits}, Misses: #{stats.misses}"
  # ```
  struct CacheStats
    # Number of `.awsm-aot` artifact files currently stored on disk.
    getter entry_count : Int64

    # Total disk size in bytes of all `.awsm-aot` files in the cache directory.
    getter total_bytes : Int64

    # Cumulative number of successful cache hits since this `DiskCache` was created.
    getter hits : Int64

    # Cumulative number of cache misses (including corrupt/evicted entries) since creation.
    getter misses : Int64

    # Creates a new `CacheStats` snapshot.
    #
    # - `entry_count`: Number of cached artifact files on disk.
    # - `total_bytes`: Total byte size of cached artifact files on disk.
    # - `hits`: Cumulative cache hits.
    # - `misses`: Cumulative cache misses.
    #
    # ```
    # stats = Awsm::Aot::CacheStats.new(entry_count: 2_i64, total_bytes: 4096_i64, hits: 10_i64, misses: 2_i64)
    # ```
    def initialize(
      @entry_count : Int64,
      @total_bytes : Int64,
      @hits : Int64,
      @misses : Int64,
    )
    end
  end

  # Fiber-safe and multi-threading (`-Dmt`) safe content-addressed disk cache for
  # compiled `.awsm-aot` artifacts.
  #
  # Synchronizes concurrent access using `Sync::RWLock` and `Atomic(Int64)`
  # counters (never `Mutex`). Writes are performed atomically via a temporary
  # file in the cache directory followed by `File.rename` so concurrent readers
  # never observe partial or truncated artifacts. Corrupt or tampered files are
  # automatically detected via SHA-256 verification and evicted on lookup.
  #
  # Supports an optional `max_bytes` storage budget with LRU/mtime-based eviction.
  #
  # ```
  # cache = Awsm::Aot::DiskCache.new("/tmp/awsm-aot-cache", max_bytes: 64_i64 * 1024 * 1024)
  # key = Awsm::Aot::CacheKey.from_wasm_bytes(wasm_bytes)
  #
  # artifact = cache.fetch(key) do
  #   Awsm::Aot::Compiler.compile_module(ast_module, key.module_sha256)
  # end
  # ```
  class DiskCache
    # Directory path where `.awsm-aot` cache files are stored.
    getter directory : String

    # Optional maximum total disk size in bytes before LRU/mtime eviction runs.
    getter max_bytes : Int64?

    # Creates a new `DiskCache` rooted at `directory`, creating the directory
    # (and any missing parents) if it does not yet exist.
    #
    # - `directory`: Filesystem directory for storing `.awsm-aot` files.
    # - `max_bytes`: Optional maximum total byte budget for cached files. When
    #   exceeded on `#put`, the least-recently-used (oldest mtime) entries are
    #   evicted until total disk usage fits within the budget.
    #
    # ```
    # cache = Awsm::Aot::DiskCache.new("/tmp/my-aot-cache", max_bytes: 10_i64 * 1024 * 1024)
    # ```
    def initialize(@directory : String, @max_bytes : Int64? = nil)
      Dir.mkdir_p(@directory)
      @lock = Sync::RWLock.new
      @hits = Atomic(Int64).new(0_i64)
      @misses = Atomic(Int64).new(0_i64)
    end

    # Looks up the cached `Artifact` for `key`.
    #
    # Verifies the artifact's magic header, ABI format version, target
    # architecture, compilation flags, module SHA-256, and trailing SHA-256
    # integrity checksum. If the cached file is missing, corrupt, or has
    # mismatched metadata, the corrupt file (if any) is evicted and `nil` is
    # returned.
    #
    # ```
    # if artifact = cache.get(key)
    #   jit_fns = artifact.materialize_all
    # end
    # ```
    def get(key : CacheKey) : Artifact?
      path = path_for(key)
      bytes : Bytes? = @lock.read do
        File.exists?(path) ? File.read(path).to_slice : nil
      end

      unless bytes
        @misses.add(1_i64)
        return nil
      end

      begin
        artifact = Artifact.from_bytes(bytes)
        unless matches_key?(artifact, key)
          evict_corrupt(path)
          @misses.add(1_i64)
          return nil
        end
      rescue InvalidArtifactError
        evict_corrupt(path)
        @misses.add(1_i64)
        return nil
      end

      if @max_bytes
        touch_best_effort(path)
      end

      @hits.add(1_i64)
      artifact
    end

    # Stores `artifact` under `key` using an atomic write-and-rename.
    #
    # If `max_bytes` is configured and total cache size exceeds the budget,
    # evicts the oldest entries by modification time until within budget.
    #
    # ```
    # cache.put(key, artifact)
    # ```
    def put(key : CacheKey, artifact : Artifact) : Nil
      bytes = artifact.to_bytes
      target_path = path_for(key)
      tmp_path = File.join(
        @directory,
        ".#{key.digest}.#{Process.pid}.#{Random::Secure.hex(8)}.tmp",
      )

      @lock.write do
        Dir.mkdir_p(@directory) unless Dir.exists?(@directory)
        begin
          File.write(tmp_path, bytes)
          File.rename(tmp_path, target_path)
        rescue ex
          File.delete?(tmp_path)
          raise ex
        end

        if limit = @max_bytes
          evict_to_budget_locked(limit, target_path)
        end
      end
    end

    # Cache-aside helper: returns the cached `Artifact` for `key` if present and
    # valid, or yields to the block to compile/produce it, caches the result on
    # disk, and returns it.
    #
    # ```
    # artifact = cache.fetch(key) do
    #   Awsm::Aot::Compiler.compile_module(ast_module, key.module_sha256)
    # end
    # ```
    def fetch(key : CacheKey, & : -> Artifact) : Artifact
      if cached = get(key)
        return cached
      end

      artifact = yield
      put(key, artifact)
      artifact
    end

    # Deletes the cached artifact for `key` if it exists.
    #
    # Returns `true` if a file was deleted, or `false` if no entry existed.
    #
    # ```
    # cache.delete(key) # => true
    # ```
    def delete(key : CacheKey) : Bool
      path = path_for(key)
      @lock.write do
        File.delete?(path)
      end
    end

    # Removes all `.awsm-aot` artifact files from the cache directory.
    #
    # ```
    # cache.clear
    # cache.stats.entry_count # => 0
    # ```
    def clear : Nil
      @lock.write do
        return unless Dir.exists?(@directory)
        Dir.each_child(@directory) do |entry|
          next unless entry.ends_with?(".awsm-aot")
          File.delete?(File.join(@directory, entry))
        end
      end
    end

    # Returns a `CacheStats` snapshot containing current on-disk entry count,
    # total bytes, and cumulative hit/miss counts.
    #
    # ```
    # stats = cache.stats
    # stats.hits # => 1_i64
    # ```
    def stats : CacheStats
      entry_count = 0_i64
      total_bytes = 0_i64

      @lock.read do
        if Dir.exists?(@directory)
          Dir.each_child(@directory) do |entry|
            next unless entry.ends_with?(".awsm-aot")
            full_path = File.join(@directory, entry)
            if info = File.info?(full_path)
              entry_count += 1_i64
              total_bytes += info.size.to_i64
            end
          end
        end
      end

      CacheStats.new(
        entry_count: entry_count,
        total_bytes: total_bytes,
        hits: @hits.get,
        misses: @misses.get,
      )
    end

    private def path_for(key : CacheKey) : String
      File.join(@directory, key.filename)
    end

    private def matches_key?(artifact : Artifact, key : CacheKey) : Bool
      artifact.arch == key.arch &&
        artifact.format_version == key.format_version &&
        artifact.module_sha256 == key.module_sha256 &&
        artifact.tier == key.tier &&
        artifact.gas_metering == key.gas_metering &&
        artifact.memory64 == key.memory64
    end

    private def evict_corrupt(path : String) : Nil
      @lock.write do
        File.delete?(path)
      end
    end

    private def touch_best_effort(path : String) : Nil
      now = Time.utc
      File.utime(now, now, path)
    rescue File::Error
      # Ignore if evicted concurrently
    end

    private def evict_to_budget_locked(limit : Int64, keep_path : String) : Nil
      return unless Dir.exists?(@directory)

      entries = Array({String, Int64, Time}).new
      total = 0_i64
      Dir.each_child(@directory) do |name|
        next unless name.ends_with?(".awsm-aot")
        full = File.join(@directory, name)
        if info = File.info?(full)
          size = info.size.to_i64
          total += size
          entries << {full, size, info.modification_time}
        end
      end

      return if total <= limit

      # Sort oldest mtime first (LRU eviction), keeping the newly written entry last
      entries.sort! do |a, b|
        a_keep = a[0] == keep_path ? 1 : 0
        b_keep = b[0] == keep_path ? 1 : 0
        cmp = a_keep <=> b_keep
        cmp != 0 ? cmp : (a[2] <=> b[2])
      end

      entries.each do |full, size, _|
        break if total <= limit
        if File.delete?(full)
          total -= size
        end
      end
    end
  end
end

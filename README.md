# awsm-aot

> [!WARNING]
> **Experimental.** Artifacts are **not authenticated**: anyone who can write to the cache directory can run native code. Functions that need runtime helpers do not work yet.

[![CI](https://github.com/awsm-cr/awsm-aot/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-aot/actions/workflows/ci.yml)

Pure-Crystal Ahead-of-Time (AOT) compiled code serializer and content-addressed disk cache for [`awsm-jit`](https://github.com/awsm-cr/awsm-jit) native WebAssembly machine code.

`awsm-aot` compiles WebAssembly modules once into compact, versioned `.awsm-aot` binary artifacts with SHA-256 integrity verification, caches them safely on disk across processes and `-Dmt` threads, and materializes them directly into W^X executable memory (`Awsm::Runtime::JIT::CompiledJitFunction`) without re-running the JIT compiler.

## Features

- **Content-Addressed Cache Keys (`Awsm::Aot::CacheKey`)**:
  - Combines target CPU architecture (`aarch64` / `x86_64`), ABI `format_version`, module SHA-256 digest, JIT `Tier`, `gas_metering`, and `memory64` flags into a deterministic SHA-256 digest
- **Versioned Binary `.awsm-aot` Format (`Awsm::Aot::Artifact`, `Serializer`)**:
  - Compact binary layout with `"AWSM_AOT"` magic header, ABI version, target architecture, flags, and per-function signature metadata + raw position-independent machine code
  - Trailing 32-byte SHA-256 integrity checksum detects truncated, corrupted, or tampered cache files
  - Zero-recompilation materialization (`Artifact#materialize` / `Artifact#materialize_all`) into fresh W^X `ExecutableBuffer`s
- **Fiber-Safe & `-Dmt`-Safe Disk Cache (`Awsm::Aot::DiskCache`)**:
  - Synchronized exclusively with `Sync::RWLock` and `Atomic(Int64)` (no `Mutex`)
  - Atomic writes via temporary file + `File.rename` so concurrent readers never see partial files
  - Automatic detection and eviction of corrupt or mismatched entries
  - Optional `max_bytes` budget with LRU/mtime-based eviction
  - Live `CacheStats` (`entry_count`, `total_bytes`, `hits`, `misses`)
- **Module-Level AOT Compiler (`Awsm::Aot::Compiler`)**:
  - Compiles all JIT-eligible functions in an `Awsm::AST::Module` (including cross-function signature tables) into a ready-to-serialize `Artifact`

## Installation

Add `awsm-aot` to your `shard.yml`:

```yaml
dependencies:
  awsm-aot:
    github: awsm-cr/awsm-aot
```

Run `shards install`.

## Usage

### Compile, Serialize, and Materialize

```crystal
require "awsm-aot"

# Compile an AST::Module to an AOT Artifact
artifact = Awsm::Aot::Compiler.compile_module(
  ast_module,
  wasm_bytes,
  tier: Awsm::Runtime::JIT::Tier::Optimized,
)

# Serialize to compact .awsm-aot bytes (with SHA-256 checksum)
bytes = artifact.to_bytes

# Deserialize and materialize into runnable JIT functions
loaded = Awsm::Aot::Artifact.from_bytes(bytes)
jit_fns = loaded.materialize_all

if add_fn = jit_fns[0]?
  results = Awsm::Runtime::JIT::Engine.run(
    add_fn,
    [Awsm::Runtime::Value.i32(19), Awsm::Runtime::Value.i32(23)],
  )
  puts results[0].as_i32 # => 42
end
```

### Content-Addressed Disk Cache

```crystal
require "awsm-aot"

cache = Awsm::Aot::DiskCache.new("/tmp/awsm-aot-cache", max_bytes: 64_i64 * 1024 * 1024)
key = Awsm::Aot::CacheKey.from_wasm_bytes(
  wasm_bytes,
  tier: Awsm::Runtime::JIT::Tier::Optimized,
)

# Cache-aside fetch: compiles on miss, loads from disk on hit
artifact = cache.fetch(key) do
  Awsm::Aot::Compiler.compile_module(ast_module, key.module_sha256, tier: key.tier)
end

stats = cache.stats
puts "Cached entries: #{stats.entry_count} (#{stats.total_bytes} bytes), hits: #{stats.hits}, misses: #{stats.misses}"
```

## Development & Testing

```bash
crystal spec
crystal spec -Dmt
crystal tool format --check
crystal docs
```

## License

MIT — see [LICENSE](LICENSE).

# awsm-aot

> [!WARNING]
> **Experimental.** Artifacts are **not authenticated**: anyone who can write to the cache directory can run native code. Functions that need runtime helpers do not work yet.

[![CI](https://github.com/awsm-cr/awsm-aot/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-aot/actions/workflows/ci.yml)

Ahead-of-time compilation for [`awsm-jit`](https://github.com/awsm-cr/awsm-jit): compiles WebAssembly modules to native code and keeps it in a cache on disk that processes can share.

## Installation

Add `awsm-aot` to your `shard.yml`:

```yaml
dependencies:
  awsm-aot:
    github: awsm-cr/awsm-aot
```

Run `shards install`.

## Usage

```crystal
require "awsm-aot"

# In ~/.cache/awsm/aot, with the secret in ~/.config/awsm/aot.key.
cache = Awsm::Aot::Cache.new

key = Awsm::Aot::Key.new(wasm, metered: false)
functions = cache.fetch(key) { Awsm::Aot.compile(info, metered: false) }
```

`info` is the `Awsm::JIT::ModuleInfo` of a validated module, and the result an array of `Awsm::JIT::CompiledFunction`. `Awsm::Aot::Artifact` converts such an array to bytes and back, for use without a cache.

## Security

Cached code runs with all rights of the process.

- Every entry carries an HMAC-SHA256 signature over its contents and its key. An entry that was changed, cut off, swapped with another or written by someone else is deleted, and the module compiled again.
- The secret for that is created on first use, in a file only its owner can read. It is refused if others can read it, or if it is inside the cache directory.
- Neither file is used if another user could write to its directory or replace a parent directory. Access control lists are not examined.
- The key covers the module, the version and tables of the code generator, the architecture, and gas metering. Generated code does not depend on optional CPU features.

This does not protect from other programs of the same user, who can read the secret.

## Development

```bash
crystal spec
crystal spec -Dmt
crystal tool format --check
```

`conformance/digests.cr` checks that native code does not depend on the process that generated it. It takes a directory of modules, such as the `json` directory that the conformance suite of [`awsm`](https://github.com/awsm-cr/awsm) creates.

## License

MIT — see [LICENSE](LICENSE).

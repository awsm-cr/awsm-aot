# Pure-Crystal Ahead-of-Time (AOT) compiled code serializer and content-addressed
# disk cache for `awsm-jit` native machine code.
#
# ```
# require "awsm-aot"
#
# key = Awsm::Aot::CacheKey.from_wasm_bytes(wasm_bytes)
# cache = Awsm::Aot::DiskCache.new("/tmp/awsm-aot-cache")
# artifact = cache.fetch(key) do
#   Awsm::Aot::Compiler.compile_module(ast_module, key.module_sha256)
# end
# functions = artifact.materialize_all
# ```
module Awsm::Aot
  # Base exception class for all `Awsm::Aot` errors.
  #
  # ```
  # begin
  #   Awsm::Aot::Artifact.from_bytes(Bytes[1, 2, 3])
  # rescue ex : Awsm::Aot::Error
  #   puts "AOT error: #{ex.message}"
  # end
  # ```
  class Error < Exception
  end

  # Raised when a serialized `.awsm-aot` binary artifact is malformed, truncated,
  # has an invalid magic header or unsupported ABI format version, or fails
  # SHA-256 integrity verification.
  #
  # ```
  # begin
  #   Awsm::Aot::Artifact.from_bytes("not an artifact".to_slice)
  # rescue ex : Awsm::Aot::InvalidArtifactError
  #   puts ex.message
  # end
  # ```
  class InvalidArtifactError < Error
  end

  # Raised when attempting to compile or materialize native machine code for an
  # unsupported CPU architecture or an architecture that does not match the host CPU.
  #
  # ```
  # begin
  #   artifact.materialize_all
  # rescue ex : Awsm::Aot::UnsupportedArchitectureError
  #   puts ex.message
  # end
  # ```
  class UnsupportedArchitectureError < Error
  end
end

require "digest/sha256"

module Awsm::Aot
  # Identifies the native code of a module by everything it depends on.
  struct Key
    # Version of the file format, and of the rules for what a key covers.
    VERSION = 3

    # SHA-256 digest of everything below.
    getter digest : Bytes

    # *wasm* is the binary module exactly as it is compiled. *metered* tells
    # whether the code counts gas.
    def initialize(wasm : Bytes, metered : Bool, architecture : JIT::Architecture = JIT::Architecture.host)
      digest = Digest::SHA256.new
      fields = {
        "awsm-aot", VERSION.to_s,
        # Version of the code generator. The names below change along with the
        # tables that generated code indexes, even if someone forgets this.
        JIT::ABI_VERSION.to_s,
        JIT::Helper.names.join(','), JIT::Stub.names.join(','), JIT::TrapCode.names.join(','),
        architecture.to_s, metered.to_s,
        # Guarded and unguarded code run alike, so that nothing else would notice.
        Asm::Speculation::GUARDED.to_s,
        JIT::Faults::ENABLED.to_s,
      }
      fields.each do |field|
        # The size keeps fields apart.
        digest.update("#{field.bytesize}:")
        digest.update(field)
      end
      digest.update(Digest::SHA256.digest(wasm))
      @digest = digest.final
    end

    # The digest in hexadecimal.
    def to_s(io : IO) : Nil
      io << @digest.hexstring
    end
  end
end

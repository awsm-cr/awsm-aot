require "crypto/subtle"
require "digest/sha256"
require "openssl/hmac"
require "random/secure"

module Awsm::Aot
  # Key that proves that a cache entry was written by the current user.
  #
  # It lives in a file only the user can read. Deleting the file invalidates
  # all entries.
  class Secret
    # Size of the key in bytes.
    SIZE = 32

    # Size of a signature in bytes.
    SIGNATURE_SIZE = 32

    # Real path of the file.
    getter path : String

    @key : Bytes

    # Where the key is unless told otherwise: `awsm/aot.key` below
    # `$XDG_CONFIG_HOME` or `~/.config`.
    def self.default_path : String
      File.join(ENV["XDG_CONFIG_HOME"]?.presence || Path.home.join(".config").to_s, "awsm", "aot.key")
    end

    # Reads the key at *path*, or creates one if there is no such file.
    #
    # Raises `InsecurePathError` if other users could read or replace it.
    def initialize(path : String = Secret.default_path)
      @path = File.join(PrivatePath.directory(File.dirname(path)), File.basename(path))
      @key = Secret.read(@path) || Secret.create(@path)
    end

    # Signs the concatenation of *parts*. The caller has to make sure that
    # different lists of parts cannot have the same concatenation.
    def sign(*parts : Bytes) : Bytes
      digest = Digest::SHA256.new
      parts.each { |part| digest.update(part) }
      OpenSSL::HMAC.digest(OpenSSL::Algorithm::SHA256, @key, digest.final)
    end

    # Whether *signature* is that of *parts*. Takes the same time wherever they
    # differ.
    def signed?(signature : Bytes, *parts : Bytes) : Bool
      Crypto::Subtle.constant_time_compare(signature, sign(*parts))
    end

    # Never reveals the key.
    def inspect(io : IO) : Nil
      io << "#<Awsm::Aot::Secret " << @path << '>'
    end

    protected def self.read(path : String) : Bytes?
      File.open(path) do |file|
        PrivatePath.check_file(file)
        raise Error.new("#{path} is damaged; delete it to start over") unless file.size == SIZE
        key = Bytes.new(SIZE)
        file.read_fully(key)
        key
      end
    rescue File::NotFoundError
      nil
    rescue error : IO::Error
      raise Error.new("Cannot read #{path}: #{error.message}", cause: error)
    end

    # Puts a complete key in place, unless another process was faster, and
    # returns the key that is there.
    protected def self.create(path : String) : Bytes
      temporary = "#{path}.#{Random::Secure.hex(8)}"
      begin
        File.open(temporary, "w", perm: 0o600) do |file|
          file.write(Random::Secure.random_bytes(SIZE))
          file.fsync
        end
        File.link(temporary, path)
      rescue File::AlreadyExistsError
      ensure
        File.delete?(temporary)
      end
      read(path) || raise Error.new("#{path} disappeared")
    rescue error : IO::Error
      raise Error.new("Cannot create #{path}: #{error.message}", cause: error)
    end
  end
end

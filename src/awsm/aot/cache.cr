require "random/secure"

module Awsm::Aot
  # Directory of compiled modules.
  #
  # An entry is used only if it carries a signature, made with the `Secret` of
  # the user, over its contents and its `Key`. So whoever can write to the
  # directory but does not know the secret can neither add code nor swap
  # entries. As a second line of defence, the directory itself must not be
  # writable by other users.
  #
  # Processes and threads can share a directory: entries appear in one step, and
  # a missing or damaged one only means compiling again.
  class Cache
    # Largest entry in bytes. Larger modules are not cached.
    MAX_ENTRY_SIZE = 256 * 1024 * 1024

    private MAGIC  = "awsm-aot".to_slice
    private HEADER = MAGIC.size + Secret::SIGNATURE_SIZE
    private SUFFIX = ".aot"
    # Unfinished files older than this were left behind by a crash.
    private ABANDONED = 1.hour

    # Real path of the directory.
    getter directory : String

    # Size in bytes the entries are kept below, by deleting those not used for
    # the longest time.
    getter max_bytes : Int64

    # Where entries are unless told otherwise: `awsm/aot` below
    # `$XDG_CACHE_HOME` or `~/.cache`.
    def self.default_directory : String
      File.join(ENV["XDG_CACHE_HOME"]?.presence || Path.home.join(".cache").to_s, "awsm", "aot")
    end

    # Creates *directory* if needed.
    #
    # Raises `InsecurePathError` if other users could write to it, and `Error`
    # if *secret* is kept inside of it.
    def initialize(directory : String = Cache.default_directory, @secret : Secret = Secret.new, @max_bytes : Int64 = 1_i64 << 30)
      @directory = PrivatePath.directory(directory)
      if Path[@secret.path].parents.includes?(Path[@directory])
        raise Error.new("The secret must not be in the cache directory")
      end
    end

    # Returns the code stored for *key*, if there is any. Deletes the entry if
    # it is damaged or was not written by the current user.
    def load(key : Key) : Array(JIT::CompiledFunction)?
      path = path(key)
      return unless data = read(path)
      if functions = open(data, key)
        # Entries are deleted by the time of their last use.
        File.touch(path)
        functions
      else
        File.delete?(path)
        nil
      end
    rescue File::Error
      # Deleted by another process, or not readable.
      nil
    end

    # Stores code for *key*, and makes room if necessary. Does nothing if the
    # code is larger than `MAX_ENTRY_SIZE` or `#max_bytes`.
    def store(key : Key, functions : Array(JIT::CompiledFunction)) : Nil
      data = Artifact.encode(functions)
      size = HEADER + data.size
      return if size > MAX_ENTRY_SIZE || size > @max_bytes
      temporary = File.join(@directory, "#{Random::Secure.hex(16)}.tmp")
      begin
        File.open(temporary, "w", perm: 0o600) do |file|
          file.write(MAGIC)
          file.write(@secret.sign(MAGIC, key.digest, data))
          file.write(data)
        end
        File.rename(temporary, path(key))
      ensure
        File.delete?(temporary)
      end
      trim
    rescue error : IO::Error
      raise Error.new("Cannot write to #{@directory}: #{error.message}", cause: error)
    end

    # Returns the code stored for *key*, or that returned by the block after
    # storing it. A full disk or the like does not keep the code from being
    # returned.
    def fetch(key : Key, & : -> Array(JIT::CompiledFunction)) : Array(JIT::CompiledFunction)
      load(key) || begin
        functions = yield
        begin
          store(key, functions)
        rescue Error
        end
        functions
      end
    end

    # Makes *code* run the functions stored for its module, after compiling and
    # storing them if necessary. *wasm* is the binary the module was parsed from.
    def install(code : JIT::ModuleCode, wasm : Bytes) : Nil
      key = Key.new(wasm, code.metered?)
      code.install(fetch(key) { Aot.compile(code.info, code.metered?) })
    end

    # Deletes all entries.
    def clear : Nil
      each_file { |path, _| File.delete?(path) }
    end

    private def path(key : Key) : String
      File.join(@directory, "#{key}#{SUFFIX}")
    end

    private def read(path : String) : Bytes?
      File.open(path) do |file|
        size = file.size
        # Reading nothing makes the entry invalid.
        return Bytes.empty if size > MAX_ENTRY_SIZE || !file.info.file?
        data = Bytes.new(size)
        file.read_fully?(data) ? data : Bytes.empty
      end
    end

    # Returns the functions in an entry if it is authentic.
    private def open(data : Bytes, key : Key) : Array(JIT::CompiledFunction)?
      return if data.size < HEADER || data[0, MAGIC.size] != MAGIC
      signature = data[MAGIC.size, Secret::SIGNATURE_SIZE]
      contents = data + HEADER
      return unless @secret.signed?(signature, MAGIC, key.digest, contents)
      Artifact.decode(contents)
    rescue InvalidArtifactError
      nil
    end

    private def trim : Nil
      entries = [] of {String, File::Info}
      each_file do |path, info|
        if path.ends_with?(SUFFIX)
          entries << {path, info}
        elsif Time.utc - info.modification_time > ABANDONED
          File.delete?(path)
        end
      end
      total = entries.sum(0_i64) { |_, info| info.size }
      entries.sort_by! { |_, info| info.modification_time }
      entries.each do |path, info|
        break if total <= @max_bytes
        File.delete?(path)
        total -= info.size
      end
    end

    # Yields the files this class creates.
    private def each_file(& : String, File::Info ->) : Nil
      Dir.each_child(@directory) do |name|
        next unless name.matches?(/\A([0-9a-f]{64}\.aot|[0-9a-f]{32}\.tmp)\z/)
        path = File.join(@directory, name)
        info = File.info?(path, follow_symlinks: false)
        yield path, info if info
      end
    end
  end
end

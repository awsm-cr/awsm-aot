module Awsm::Aot
  # Binary form of the native code of a module.
  #
  # Starts with the number of functions. Each has seven numbers (its index, the
  # size of its code, its number of sites, handlers, accesses and loops, and the register
  # with the quantum), followed by the code, sites, handlers, accesses and loops. All
  # numbers are 32-bit little endian.
  #
  # Decoding rejects malformed data, but cannot tell harmful code from good
  # code: only decode what `Cache` or another trusted source returned.
  module Artifact
    private LE = IO::ByteFormat::LittleEndian

    # Serializes *functions*.
    def self.encode(functions : Array(JIT::CompiledFunction)) : Bytes
      io = IO::Memory.new
      write(io, functions.size)
      functions.each do |function|
        write(io, function.index, function.code.size, function.sites.size, function.handlers.size, function.accesses.size, function.loops.size, function.quantum)
        io.write(function.code)
        function.sites.each { |site| write(io, site.offset, site.position) }
        function.handlers.each { |handler| write(io, handler.from, handler.to, handler.offset) }
        function.accesses.each { |access| write(io, access.offset, access.position) }
        function.loops.each { |entry| write(io, entry.offset, entry.position) }
      end
      io.to_slice
    end

    # Deserializes functions. Their code refers to *data*, which must not be
    # modified afterwards.
    #
    # Raises `InvalidArtifactError` if *data* is malformed.
    def self.decode(data : Bytes) : Array(JIT::CompiledFunction)
      reader = Reader.new(data)
      count = reader.number
      functions = [] of JIT::CompiledFunction
      count.times do
        index, code_size, sites, handlers, accesses, loops, quantum = reader.number, reader.number, reader.number, reader.number, reader.number, reader.number, reader.number
        if (last = functions.last?) && last.index >= index
          raise InvalidArtifactError.new("Functions are not in order")
        end
        code = reader.bytes(code_size)
        functions << JIT::CompiledFunction.new(
          index, code,
          reader.list(sites, 8) { JIT::CompiledFunction::Site.new(reader.offset(code), reader.number) },
          reader.list(handlers, 12) { JIT::CompiledFunction::Handler.new(reader.number, reader.number, reader.offset(code)) },
          reader.list(accesses, 8) { JIT::CompiledFunction::Site.new(reader.offset(code), reader.number) },
          quantum,
          reader.list(loops, 8) { JIT::CompiledFunction::Site.new(reader.offset(code), reader.number) },
        )
      end
      raise InvalidArtifactError.new("Unexpected data at the end") unless reader.empty?
      functions
    end

    private def self.write(io : IO, *numbers : Int) : Nil
      numbers.each { |number| LE.encode(number.to_u32, io) }
    end

    private class Reader
      def initialize(@data : Bytes)
      end

      def empty? : Bool
        @data.empty?
      end

      def bytes(size : Int) : Bytes
        raise InvalidArtifactError.new("Unexpected end of data") if size > @data.size
        bytes = @data[0, size]
        @data += size
        bytes
      end

      def number : UInt32
        LE.decode(UInt32, bytes(4))
      end

      # Reads a position in *code*.
      def offset(code : Bytes) : UInt32
        offset = number
        raise InvalidArtifactError.new("Offset #{offset} is outside of the code") if offset > code.size
        offset
      end

      # Reads *count* entries of *size* bytes with the block.
      def list(count : UInt32, size : Int32, & : -> T) : Array(T) forall T
        raise InvalidArtifactError.new("Unexpected end of data") if count.to_u64 * size > @data.size
        Array(T).new(count.to_i32) { yield }
      end
    end
  end
end

# Prints a digest of the native code of every valid module below a directory.
#
#   digests DIRECTORY [reverse] [metered]
#
# Two processes have to print the same digests, even if one compiles the modules
# in reverse. If not, generated code contains something that only holds for one
# process, such as an address, and must not be cached. Fails if a module cannot
# be compiled, or does not survive serialization.
require "awsm-wasm"
require "awsm-validator"
require "../src/awsm-aot"

directory = ARGV[0]
metered = ARGV.includes?("metered")
registry = Awsm::Types::TypeRegistry.new
paths = Dir.glob(File.join(directory, "**", "*.wasm")).sort!
paths.reverse! if ARGV.includes?("reverse")

lines = [] of String
functions = 0
failures = 0
paths.each do |path|
  begin
    mod = Awsm::Binary::Parser.parse(File.read(path).to_slice)
    Awsm::Validation::Validator.validate(mod)
  rescue Awsm::Error::Base
    next # The testsuite contains invalid modules on purpose.
  end
  begin
    info = Awsm::JIT::ModuleInfo.new(mod, registry.resolve(mod.types))
    code = Awsm::Aot.compile(info, metered)
    data = Awsm::Aot::Artifact.encode(code)
    raise "Decoding returned something else" unless Awsm::Aot::Artifact.decode(data) == code
    functions += code.size
    lines << "#{Digest::SHA256.hexdigest(data)}  #{Path[path].relative_to(directory)}"
  rescue error
    failures += 1
    STDERR.puts "FAIL #{path}: #{error.message}"
  end
end
lines.sort!.each { |line| puts line }
STDERR.puts "#{lines.size} modules, #{functions} functions, #{failures} failures"
exit 1 if failures > 0 || lines.empty?

require "spec"
require "file_utils"
require "awsm-wast"
require "../src/awsm-aot"

def parse_wat_module(wat : String) : Awsm::AST::Module
  Awsm::Script::Parser.parse(wat)
    .commands
    .first
    .as(Awsm::Script::ModuleCommand)
    .ast_module
    .not_nil!
end

def with_temp_cache_dir(& : String ->)
  dir = File.tempname("awsm_aot_spec_cache")
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

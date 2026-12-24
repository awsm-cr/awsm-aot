require "awsm-ast"
require "awsm-asm"
require "awsm-jit"

# Root namespace for the `awsm` pure-Crystal WebAssembly toolkit.
module Awsm
end

require "./awsm/aot/errors"
require "./awsm/aot/cache_key"
require "./awsm/aot/artifact"
require "./awsm/aot/disk_cache"
require "./awsm/aot/compiler"

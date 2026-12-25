require "awsm-jit"
require "./awsm/aot/errors"
require "./awsm/aot/private_path"
require "./awsm/aot/secret"
require "./awsm/aot/key"
require "./awsm/aot/artifact"
require "./awsm/aot/cache"
require "./awsm/aot/compiler"

# WebAssembly in pure Crystal, made of the shards at https://github.com/awsm-cr.
module Awsm
end

# Keeps the native code of WebAssembly modules between runs of a program.
#
# ```
# cache = Awsm::Aot::Cache.new
# key = Awsm::Aot::Key.new(wasm, metered: false)
# functions = cache.fetch(key) { Awsm::Aot.compile(info, metered: false) }
# ```
#
# Cached code runs with all rights of the process, so `Cache` only accepts
# entries authenticated with a `Secret` of the current user.
module Awsm::Aot
end

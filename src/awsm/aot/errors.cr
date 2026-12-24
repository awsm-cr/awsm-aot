module Awsm::Aot
  # Raised when the cache cannot be used.
  class Error < Awsm::Error::Base
  end

  # Raised when other users could change or read a file that has to be private.
  class InsecurePathError < Error
  end

  # Raised for data that is not a valid artifact.
  class InvalidArtifactError < Error
  end
end

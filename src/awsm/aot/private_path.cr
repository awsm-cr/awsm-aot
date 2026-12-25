lib LibC
  fun geteuid : UidT
end

module Awsm::Aot
  # :nodoc:
  #
  # Checks that nobody but the current user and root controls a path.
  #
  # Looks at owners and permission bits. Access control lists are not
  # examined.
  module PrivatePath
    WRITABLE_BY_OTHERS   = File::Permissions.new(0o022)
    ACCESSIBLE_BY_OTHERS = File::Permissions.new(0o077)

    # Creates *directory* if needed, and returns its real path.
    #
    # Raises `InsecurePathError` if another user could write to it, or replace
    # it by renaming one of its parents.
    def self.directory(directory : String) : String
      create(directory)
      real = File.realpath(directory)
      info = File.info(real)
      raise Error.new("#{real} is not a directory") unless info.directory?
      raise InsecurePathError.new("#{real} belongs to another user") unless own?(info)
      raise InsecurePathError.new("#{real} can be written to by other users") if exposed?(info, WRITABLE_BY_OTHERS)
      Path[real].each_parent { |parent| check_parent(parent.to_s) }
      real
    rescue error : File::Error
      raise Error.new("Cannot use #{directory}: #{error.message}", cause: error)
    end

    # Raises `InsecurePathError` unless *file* is accessible by its owner, the
    # current user, only.
    def self.check_file(file : File) : Nil
      info = file.info
      raise Error.new("#{file.path} is not a regular file") unless info.file?
      raise InsecurePathError.new("#{file.path} belongs to another user") unless own?(info)
      raise InsecurePathError.new("#{file.path} can be accessed by other users") if exposed?(info, ACCESSIBLE_BY_OTHERS)
    end

    # Other processes may be creating the same directories. `Dir.mkdir_p` fails
    # if one of them appears after it looked, so it has to look again: at most
    # once for each of them.
    private def self.create(directory : String) : Nil
      attempts = Path[directory].parts.size
      loop do
        return Dir.mkdir_p(directory, 0o700)
      rescue error : File::AlreadyExistsError
        attempts -= 1
        raise error if attempts < 0
      end
    end

    private def self.check_parent(path : String) : Nil
      info = File.info(path)
      unless own?(info) || info.owner_id == "0"
        raise InsecurePathError.new("#{path} belongs to another user")
      end
      # In a sticky directory, like /tmp, users can only rename what they own.
      if exposed?(info, WRITABLE_BY_OTHERS) && !info.flags.sticky?
        raise InsecurePathError.new("#{path} can be written to by other users")
      end
    end

    private def self.own?(info : File::Info) : Bool
      info.owner_id == LibC.geteuid.to_s
    end

    private def self.exposed?(info : File::Info, permissions : File::Permissions) : Bool
      info.permissions.value & permissions.value != 0
    end
  end
end

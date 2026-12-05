# frozen_string_literal: true

require "open3"

module Flexr
  module Source
    class GitRevision < Data.define(:commit, :source)
      def self.read(path, ref)
        git = ["git", "-C", File.dirname(File.expand_path(path))]
        sha, _, status = Open3.capture3(*git, "rev-parse", "--verify", "--end-of-options", "#{ref}^{commit}")
        raise CompileError, "cannot resolve Git revision #{ref.inspect}" unless status.success?

        commit = sha.chomp
        bytes, _, status = Open3.capture3(*git, "cat-file", "blob", "#{commit}:./#{File.basename(path)}", binmode: true)
        raise CompileError, "cannot read #{path.inspect} at #{ref.inspect}" unless status.success?

        new(commit, bytes.force_encoding(Encoding::UTF_8))
      end
    end
  end
end

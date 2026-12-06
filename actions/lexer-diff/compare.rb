# frozen_string_literal: true

require "open3"
require "stringio"
require_relative "../../lib/flexr"

patterns = ENV.fetch("FLEXR_SPECS").lines.map(&:strip).reject(&:empty?)
abort "specs must contain at least one repository-relative glob" if patterns.empty?
ref = ENV.fetch("FLEXR_BASE")
commit, _, status = Open3.capture3("git", "rev-parse", "--verify", "--end-of-options", "#{ref}^{commit}")
abort "Cannot resolve base commit #{ref.inspect}. Fetch the base before running lexer-diff." unless status.success?
base = commit.chomp
list, status = Open3.capture2("git", "ls-tree", "-r", "-z", "--name-only", base)
abort "Cannot list files at #{base}" unless status.success?
flags = File::FNM_PATHNAME | File::FNM_EXTGLOB | File::FNM_DOTMATCH
old = list.split("\0").select { |path| patterns.any? { |glob| File.fnmatch?(glob, path, flags) } }
current = Dir.glob(patterns, File::FNM_DOTMATCH).select { |path| File.file?(path) }
paths = (old | current).sort
changed = false
inconclusive = false

File.open(ENV.fetch("GITHUB_STEP_SUMMARY"), "a") do |summary|
  summary.puts "## Lexer comparison", ""
  summary.puts "No specifications matched." if paths.empty?
  paths.each do |path|
    summary.puts "    #{path.dump}", ""
    if File.symlink?(path)
      summary.puts "Cannot compare a symbolic link.", ""
      inconclusive = true
      next
    end
    if !old.include?(path) || !current.include?(path)
      summary.puts(old.include?(path) ? "Specification removed." : "Specification added.", "")
      changed = true
      next
    end

    if system("git", "diff", "--quiet", "--no-ext-diff", base, "--", path)
      summary.puts "Specification unchanged.", ""
      next
    end

    error = StringIO.new
    status = Flexr::CLI.run(["diff", "--format", "markdown", "--base", base, "--", path], out: summary, err: error)
    error.string.each_line { |line| summary.print "    ", line }
    summary.puts
    changed ||= status == 1
    inconclusive ||= status == 2
  end
end
File.open(ENV.fetch("GITHUB_OUTPUT"), "a") { |out| out.puts "changed=#{changed}" }
exit(2) if inconclusive

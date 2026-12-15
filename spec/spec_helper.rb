# frozen_string_literal: true

require "flexr"
require "fileutils"
require "tmpdir"

module LexerFiles
  def load_fixture(path)
    scope = Module.new
    load path, scope
    scope
  end

  def runtime_file(spec)
    path = "#{spec}.rb"
    File.write(path, Flexr::Source.ruby_source(spec))
    path
  end
end

RSpec.configure do |config|
  config.include LexerFiles

  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = ".rspec_status"

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end
end

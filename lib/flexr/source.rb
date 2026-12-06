# frozen_string_literal: true

require_relative "runtime" unless defined?(Flexr::Lexer)
require_relative "source/static_eval"
require_relative "source/prism_reader"
require_relative "source/passthrough"

module Flexr
  module Source
    def self.ruby_source(path, source = nil)
      source ||= File.binread(path).force_encoding(Encoding::UTF_8)
      return source unless File.extname(path) == ".flexr"

      require_relative "source/rule_file"
      file = RuleFile.new(source, path: path)
      ruby = file.to_ruby
      yield file if block_given?
      ruby
    end

    autoload :RougeExporter, File.expand_path("source/rouge_exporter", __dir__)
  end
end

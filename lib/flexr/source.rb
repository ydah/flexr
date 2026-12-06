# frozen_string_literal: true

require_relative "runtime" unless defined?(Flexr::Lexer)
require_relative "source/static_eval"
require_relative "source/prism_reader"
require_relative "source/passthrough"

module Flexr
  module Source
    autoload :RougeExporter, File.expand_path("source/rouge_exporter", __dir__)
  end
end

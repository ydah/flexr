# frozen_string_literal: true

require "digest"
require "fileutils"
require "net/http"
require "uri"
require "prism"
require "rouge"
require_relative "../lib/flexr"
require_relative "../lib/flexr/source/static_eval"

module RegexpCorpus
  SOURCES = {
    rexical: ["sparklemotion/rexical", "5a4ed385bc52da0b529ff6659d58f0e6ff43be45",
              { "sample/sample1.rex" => "663503de2be40c62e6b9125a0529e0e5ba54c9d2afb928f74f4a3cc9441555e2",
                "sample/xhtmlparser.rex" => "0160f44d9fa4cf599e648f30bbe7364bc65a9853754bb5dfc428a9a7557dde5a" }],
    oedipus_lex: ["rubocop/rubocop-ast", "903739e106f6df67c9a0f087b7c7d53db9b7a442",
                  { "lib/rubocop/ast/node_pattern/lexer.rex" => "6047de760c91275b87c01766e78112f80648ba27a40a8bd7fa4c7e4663d3b2b3" }]
  }.freeze

  SLASH_LITERAL = %r{\A(/(?:\\.|[^/\\])*/[a-z]*)(?=\s|\z)}m

  module_function

  def run(directory)
    reports = SOURCES.to_h do |format, (repository, revision, paths)|
      files = paths.to_h do |path, sha256|
        body = read_source(directory, repository, revision, path, sha256)
        [path, { sha256: sha256, **measure_rex(body, format) }]
      end
      [format, { repository: repository, revision: revision, files: files }]
    end
    { schema: 1, rouge: measure_rouge, **reports }
  end

  def read_source(directory, repository, revision, path, sha256)
    cache = File.join(directory, repository, revision, path)
    cached = File.file?(cache)
    if cached
      body = File.binread(cache)
    else
      location = URI("https://raw.githubusercontent.com/#{repository}/#{revision}/#{path}")
      response = Net::HTTP.get_response(location)
      response.value
      body = response.body
    end
    raise "source checksum mismatch for #{repository}/#{path}" unless Digest::SHA256.hexdigest(body) == sha256

    unless cached
      FileUtils.mkdir_p(File.dirname(cache))
      File.binwrite(cache, body)
    end
    body.force_encoding(Encoding::UTF_8)
  end

  def measure_rouge
    lexers = Rouge::Lexer.all.sort_by(&:name)
    patterns = []
    excluded_lexers = []
    excluded_states = {}
    lexers.each do |lexer|
      unless lexer <= Rouge::RegexLexer
        excluded_lexers << lexer.name
        next
      end

      lexer.state_definitions.keys.sort.each do |name|
        rules = lexer.get_state(name).rules.grep(Rouge::RegexLexer::Rule)
        patterns.concat(rules.map(&:re))
      rescue StandardError, SystemStackError => e
        excluded_states["#{lexer.name}:#{name}"] = "#{e.class}: #{e.message.gsub(/:0x[0-9a-f]+/i, '')}"
      end
    end
    {
      version: Rouge.version, registered_lexers: lexers.size, excluded_lexers: excluded_lexers,
      excluded_states: excluded_states, **measure(patterns, [])
    }
  end

  def measure_rex(source, format)
    sections = Hash.new { |hash, key| hash[key] = [] }
    section = nil
    source.each_line do |line|
      content = line.strip
      next if content.empty? || content.start_with?("#")
      break if content == "end"

      if (heading = content[/\A(options?|macros?|rules?|inner|start)\z/])
        section = heading.delete_suffix("s")
      elsif section
        sections[section] << content
      end
    end
    raise ArgumentError, "no rules found in #{format} source" if sections["rule"].empty?

    patterns = []
    excluded = []
    macros = resolve_macros(sections["macro"], format)
    rule_literals(sections["rule"], format).each do |literal|

        pattern = if format == :rexical
          value = literal.gsub(/\{([a-zA-Z_]\w*)\}/) { macros.fetch(Regexp.last_match(1)) }
          flags = sections["option"].include?("ignorecase") ? Regexp::IGNORECASE : 0
          Regexp.new(value, flags)
        else
          static_regexp(literal, macros)
        end
        patterns << pattern
      rescue KeyError, RegexpError, Flexr::StaticResolutionError, ArgumentError => e
        excluded << e.class.name

    end
    measure(patterns, excluded)
  end

  def resolve_macros(definitions, format)
    definitions.each_with_object({}) do |line, macros|
      name, value = line.split(/\s+/, 2)
      macros[name] = format == :rexical ? value : static_regexp(value, macros)
    rescue RegexpError, Flexr::StaticResolutionError, ArgumentError
      # Rules that use this macro will fail to resolve and are counted as exclusions.
      next
    end
  end

  def rule_literals(lines, format)
    pending = nil
    rules = []
    lines.each do |line|
      content = line.sub(/\A(?::\w+|\w+[?!])\s+/, "")
      if format == :rexical
        rules << content.split.first
      else
        pending = pending ? "#{pending}\n#{content}" : content
        if (literal = pending[SLASH_LITERAL, 1])
          rules << literal
          pending = nil
        elsif !pending.start_with?("/")
          rules << pending
          pending = nil
        end
      end
    end
    rules << pending if pending
    rules
  end

  def static_regexp(literal, macros)
    match = SLASH_LITERAL.match(literal)
    raise ArgumentError, "missing regexp literal" unless match

    parsed = Prism.parse(match[1])
    node = parsed.value.statements.body.first
    raise ArgumentError, "invalid regexp literal" unless parsed.success? && (node.is_a?(Prism::RegularExpressionNode) || node.is_a?(Prism::InterpolatedRegularExpressionNode))

    Flexr::Source::StaticEval.new(match[1], constants: macros).call(node)
  end

  def measure(patterns, exclusions)
    rejected = Hash.new { |hash, code| hash[code] = Hash.new(0) }
    count = 0
    patterns.each do |pattern|
      Flexr.parse_pattern(pattern)
    rescue Flexr::CompileError => e
      count += 1
      rejected[e.diagnostic&.code || e.class.name][e.diagnostic&.message || e.message] += 1
    end
    measured = patterns.size
    accepted = measured - count
    {
      measured: measured, accepted: accepted, rejected: count, excluded: exclusions.size,
      acceptance_rate: measured.positive? ? accepted.fdiv(measured) : nil,
      rejection_reasons: rejected, exclusion_reasons: exclusions.tally
    }
  end
end

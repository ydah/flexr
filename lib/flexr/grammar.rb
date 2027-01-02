# frozen_string_literal: true

module Flexr
  module Grammar
    RACC_WORD = %r{\#[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[a-zA-Z_]\w*|.}m
    RACC_SECTIONS = %w[convert end expect options preclow prechigh start token].freeze
    PRECEDENCE = %w[%left %right %nonassoc %precedence].freeze
    private_constant :RACC_WORD, :RACC_SECTIONS, :PRECEDENCE

    module_function

    def tokens(source, directives = ["%token"])
      return racc_tokens(source) if racc?(source)

      names = []
      declaration = false
      source.scan(%r{%\{.*?%\}|/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|<[^>]*>|%%|%[a-zA-Z][\w-]*|[a-zA-Z_]\w*|.}m).each do |token|
        break if token == "%%"
        if token.start_with?("%") && !token.start_with?("%{")
          declaration = directives.include?(token)
        elsif declaration && token.match?(/\A[A-Za-z_]\w*\z/)
          names << token
        end
      end
      names.uniq
    end

    # A Racc grammar starts with its class, and a yacc grammar cannot.
    def racc?(source) = source.match?(%r{\A(?:\s|\#[^\n]*|/\*.*?\*/)*class\s}m)

    def racc_tokens(source)
      words = source.scan(RACC_WORD).grep(/\A\w+\z/).take_while { |word| word != "rule" }
      words.slice_before { |word| RACC_SECTIONS.include?(word) }
        .flat_map { |section, *names| section == "token" ? names : [] }.uniq
    end

    def diagnostics(parsed, path)
      source = File.read(path)
      expected = tokens(source)
      # A precedence also declares a token, but the name can be one that only %prec uses.
      # Racc does not need declarations: a name without a rule is a token.
      known = expected.empty? && racc?(source) ? source.scan(/\w+/) : expected | tokens(source, PRECEDENCE)
      emitted = Array(parsed.config[:declared_tokens]).map(&:to_s)
      location = [parsed.first_dsl_offset, parsed.first_dsl_offset]
      (expected - emitted).map do |name|
        Diagnostics.warning("FLEXR-W017", "grammar token #{name} is not declared by emits",
                            location: location, note: "grammar: #{path}", help: "declare and emit #{name}, or remove it from the grammar")
      end + (emitted - known).map do |name|
        Diagnostics.warning("FLEXR-W018", "emitted token #{name} is not declared by the grammar",
                            location: location, note: "grammar: #{path}", help: "add a #{racc?(source) ? 'token' : '%token'} declaration or remove #{name} from emits")
      end
    end

    def declarations(tokens)
      names = tokens.map(&:to_s).uniq
      raise ArgumentError, "Lrama token names must be identifiers" unless names.all? { |name| name.match?(/\A[A-Za-z_]\w*\z/) }

      names.empty? ? "" : "%token #{names.join(' ')}"
    end
  end
end

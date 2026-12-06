# frozen_string_literal: true

require "flexr"

module RegexpParserParity
  class Unsupported < StandardError; end

  class Scanner < Flexr::Lexer
    OPENERS = {
      "(" => %i[group capture], "(?:" => %i[group passive], "(?>" => %i[group atomic],
      "(?~" => %i[group absence], "(?=" => %i[assertion lookahead], "(?!" => %i[assertion nlookahead],
      "(?<=" => %i[assertion lookbehind], "(?<!" => %i[assertion nlookbehind]
    }.freeze
    METACHARS = { "." => %i[meta dot], "^" => %i[anchor bol], "$" => %i[anchor eol] }.freeze
    QUANTIFIERS = { "?" => "zero_or_one", "*" => "zero_or_more", "+" => "one_or_more" }.freeze
    ASCII_ESCAPES = %i[bell backspace escape form_feed newline carriage tab vertical_tab].zip(%w[a b e f n r t v]).to_h.invert.freeze
    SYMBOL_ESCAPES = %i[dot alternation bol eol zero_or_one zero_or_more one_or_more group_open group_close
      interval_open interval_close set_open set_close backslash].zip('.|^$?*+(){}[]\\'.chars).to_h.invert.freeze
    ESCAPED_ANCHORS = %i[bos eos eos_ob_eol word_boundary nonword_boundary match_start].zip(%w[A z Z b B G]).to_h.invert.freeze
    TYPES = %i[digit nondigit hex nonhex space nonspace word nonword linebreak xgrapheme].zip(%w[d D h H s S w W R X]).to_h.invert.freeze
    SET_SYMBOL_ESCAPES = SYMBOL_ESCAPES.slice("[", "]", "\\").freeze
    SET_TYPES = TYPES.except("R", "X").freeze
    POSIX_CLASSES = %w[alnum alpha ascii blank cntrl digit graph lower print punct space upper word xdigit].freeze

    state :extended, inclusive: true do
      rule(/#[^\n]*\n?/) { piece(:free_space, :comment) }
      rule(/[ \t\r\n\f\v]+/) { piece(:free_space, :whitespace) }
    end

    OPENERS.each { |spelling, (type, name)| rule(spelling) { open_group(type, name) } }
    METACHARS.each { |spelling, (type, name)| rule(spelling) { piece(type, name) } }
    rule(/\(\?<[^=0-9!>-][^>]*>/) { open_group(:group, :named_ab) }
    rule(/\(\?'[^0-9'-][^']*'/) { open_group(:group, :named_sq) }
    rule(pattern("(?#") + upto(")")) { piece(:group, :comment) }
    rule(/\(\?\((?:-?[0-9]+|<[^>]*>|'[^']*')\)/) { conditional }
    rule("(?(") { unsupported!("invalid conditional reference") }
    rule("|") do
      @conditionals.last == @group_depth ? piece(:conditional, :separator) : piece(:meta, :alternation)
    end
    rule(/\(\?[mixdau]*(?:-[mix]*)*[:)]/) { inline_options }
    rule("(?") { unsupported!("invalid group prefix") }
    rule(")") do
      unsupported!("unbalanced groups") if @group_depth.zero?
      @group_depth -= 1
      if @conditionals.last == @group_depth + 1
        @conditionals.pop
        piece(:conditional, :close)
      else
        if @spacing_stack.last.first == @group_depth + 1
          @spacing_stack.pop
          apply_spacing(@spacing_stack.last.last)
        end
        piece(:group, :close)
      end
    end
    rule("[") { open_set }
    rule(/[?*+](?<modifier>[?+])?/) do
      base = QUANTIFIERS.fetch(text[0])
      suffix = { "?" => "_reluctant", "+" => "_possessive" }[captures[:modifier]]
      piece(:quantifier, :"#{base}#{suffix}")
    end
    rule(/\{[0-9]+\}|\{(?:[0-9]+,[0-9]*|,[0-9]+)\}\??/) do
      piece(:quantifier, text.end_with?("?") ? :interval_reluctant : :interval)
    end
    rule(/\\[1-9][0-9]*/) { numeric_escape }
    rule(/\\[kg](?:<[^>]+>|'[^']+')/) { group_reference }
    rule(/\\[kg][<']/) { unsupported!("incomplete backreference or call") }
    rule(/\\0[0-7]{0,2}/) { piece(:escape, :octal) }
    rule(/\\./m) { escape(set: false) }
    rule(/[^\\\[().|?*+{^$# \t\r\n\f\v]+/) { piece(:literal_run, :literal) }
    rule(/[ \t\r\n\f\v]+|[{#]/) { piece(:literal_run, :literal) }

    state :set do
      rule("[") { open_set }
      rule("]") do
        pop
        piece(:set, :close)
      end
      rule("&&") { piece(:set, :intersection) }
      rule("^") { @previous == %i[set open] ? piece(:set, :negate) : piece(:literal, :literal) }
      rule("-", followed_by: /\]|&&/) { piece(:literal, :literal) }
      rule("-") { @previous.first == :set ? piece(:literal, :literal) : piece(:set, :range) }
      rule(/\[:(?<negated>\^)?(?<name>[^\[\]]*):\]/) do
        name = captures.fetch(:name)
        unsupported!("unknown POSIX classes") unless POSIX_CLASSES.include?(name)
        piece(captures[:negated] ? :nonposixclass : :posixclass, name.to_sym)
      end
      rule(/\\[0-7]{1,3}/) { piece(:escape, :octal) }
      rule(/\\./m) { escape(set: true) }
      rule(/[^\\]/) { piece(:literal, :literal) }
    end

    all_states do
      rule(/\\[pP]\{\^?[A-Za-z0-9_ .=\-\t\r\n\f\v]+\}/) { property }
      rule(/\\(?:c|C-)(?:\\M-)?(?:\\[\x00-\x7f]|[\x00-\x5b\x5d-\x7f])/) { control_escape(:control) }
      rule(/\\M-(?:\\(?:c|C-))?(?:\\[\x00-\x7f]|[\x00-\x5b\x5d-\x7f])/) { control_escape(:meta_sequence) }
      rule(/\\u\{[0-9A-Fa-f]{1,6}(?:[ \t\r\n\f\v][0-9A-Fa-f]{1,6})*\}/) { piece(:escape, :codepoint_list) }
      rule(/\\u[0-9A-Fa-f]{4}/) { piece(:escape, :codepoint) }
      rule(/(?:\\x[89A-Fa-f][0-9A-Fa-f])+/) do
        piece(:escape, @binary ? :binary_hex_run : :utf8_hex)
      end
      rule(/\\x[0-9A-Fa-f]{1,2}/) { piece(:escape, :hex) }
    end

    def self.scan(input, options, property_aliases: {})
      binary = (options || 0).anybits?(Regexp::NOENCODING)
      if input.is_a?(Regexp)
        raise Unsupported, "options with Regexp inputs" unless options.nil?

        options = input.options
        binary = input.encoding == Encoding::BINARY
        input = input.source
      end
      source = input.dup.force_encoding(Encoding::UTF_8).freeze
      raise Unsupported, "invalid UTF-8 bytes" unless source.valid_encoding?

      new(source).scan(extended: (options || 0).anybits?(Regexp::EXTENDED), binary: binary, property_aliases: property_aliases)
    end

    def scan(extended:, binary:, property_aliases:)
      @binary = binary
      @property_aliases = property_aliases
      @group_depth = 0
      @capture_count = 0
      @conditionals = []
      @spacing_stack = [[0, extended]]
      apply_spacing(extended)
      pieces = tokens
      unsupported!("unbalanced groups") unless @group_depth.zero?
      unsupported!("unbalanced sets") if state == :set

      position = 0
      output = []
      previous_run = false
      pieces.each do |(type, name), lexeme|
        finish = position + lexeme.length
        if type == :split_condition
          output.push(
            [:conditional, :open, "(?", position, position + 2],
            [:conditional, :condition_open, "(", position + 2, position + 3],
            [:conditional, :condition, lexeme[3...-1], position + 3, finish - 1],
            [:conditional, :condition_close, ")", finish - 1, finish]
          )
          previous_run = false
          position = finish
          next
        elsif type == :split_options
          output << [:group, :options_switch, lexeme[0...-1], position, finish - 1]
          output << [:group, :close, ")", finish - 1, finish]
          previous_run = false
          position = finish
          next
        elsif name == :binary_hex_run
          lexeme.scan(/.{4}/).each do |part|
            output << [:escape, :hex, part, position, position + 4]
            position += 4
          end
          previous_run = false
          next
        elsif type == :split_number
          output << [:escape, :literal, lexeme[0, 2], position, position + 2]
          output << [:literal, :literal, lexeme[2..], position + 2, finish]
          previous_run = false
          position = finish
          next
        end
        run = type == :literal_run
        if run && previous_run
          output.last[2] << lexeme
          output.last[4] = finish
        else
          output << [run ? :literal : type, name, lexeme.dup, position, finish]
        end
        previous_run = run
        position = finish
      end
      output
    rescue Flexr::LexError
      unsupported!("unrecognized input")
    end

    private

    def open_group(type, name)
      @group_depth += 1
      @capture_count += 1 if name == :capture
      piece(type, name)
    end

    def open_set
      push(:set)
      piece(:set, :open)
    end

    def conditional
      unsupported!("zero conditional reference") if text[3...-1].match?(/\A0+\z/)

      @group_depth += 1
      @conditionals << @group_depth
      piece(:split_condition, :condition)
    end

    def inline_options
      local = text.end_with?(":")
      flags = text[2...-1]
      unsupported!("empty inline option list") if flags.empty?

      enabled, *groups = flags.split("-", -1)
      extended = state == :extended || enabled.include?("x")
      extended = false if groups.last&.include?("x")
      apply_spacing(extended)
      if local
        @group_depth += 1
        @spacing_stack << [@group_depth, extended]
        piece(:group, :options)
      else
        @spacing_stack.last[1] = extended
        piece(:split_options, :options_switch)
      end
    end

    def apply_spacing(extended)
      begin_state(extended ? :extended : :initial)
    end

    def control_escape(kind)
      short_prefixes = kind == :control ? ['\c\M', '\C-\M'] : ['\M-\c', '\M-\C']
      unsupported!("incomplete control or meta escape") if short_prefixes.include?(text)

      piece(:escape, kind)
    end

    def numeric_escape
      digits = text[1..]
      if digits.size == 1 || digits.to_i <= @capture_count
        piece(:backref, :number)
      elsif digits.match?(/\A[0-7]+\z/)
        piece(:escape, :octal)
      else
        piece(:split_number, :literal)
      end
    end

    def group_reference
      body = text[3...-1]
      kind = if text[1] == "k"
        case body
        when /\A0*[1-9][0-9]*\z/ then :number_ref
        when /\A-0*[1-9][0-9]*\z/ then :number_rel_ref
        when /\A-?0*[1-9][0-9]*[+-][0-9]+\z/ then :number_recursion_ref
        when /\A[^0-9-].*[+-][0-9]+\z/ then :name_recursion_ref
        when /\A[^0-9-][^+-]*\z/ then :name_ref
        end
      else
        case body
        when /\A(?:0|0*[1-9][0-9]*)\z/ then :number_call
        when /\A[+-]0*[1-9][0-9]*\z/ then :number_rel_call
        when /\A[^0-9+-]/ then :name_call
        end
      end
      unsupported!("invalid backreference or call") unless kind

      piece(:backref, :"#{kind}_#{text[2] == '<' ? 'ab' : 'sq'}")
    end

    def property
      name = text[3...-1]
      token = @property_aliases[name.gsub(/[\^\s_-]/, "").downcase]
      unsupported!("unknown Unicode property alias") unless token

      negated = (text[1] == "P") ^ name.start_with?("^")
      piece(negated ? :nonproperty : :property, token)
    end

    def escape(set:)
      letter = text[1]
      unsupported!("incomplete Unicode property") if %w[p P].include?(letter) && input.getbyte(byte_pos) == 0x7b
      unsupported!("control, meta or incomplete escapes") if %w[C M c u x].include?(letter)
      return piece(:keep, :mark) if letter == "K" && !set
      return piece(:anchor, ESCAPED_ANCHORS[letter]) if !set && ESCAPED_ANCHORS.key?(letter)

      type = (set ? SET_TYPES : TYPES)[letter]
      return piece(:type, type) if type

      symbol = (set ? SET_SYMBOL_ESCAPES : SYMBOL_ESCAPES)[letter]
      piece(:escape, ASCII_ESCAPES[letter] || symbol || :literal)
    end

    def piece(type, name)
      @previous = [type, name]
      emit(@previous, text)
    end

    def unsupported!(reason)
      raise Unsupported, reason
    end
  end
end

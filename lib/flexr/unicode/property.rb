# frozen_string_literal: true

module Flexr
  module Unicode
    module Property
      ALIASES = {
        "L" => "L", "Letter" => "L", "N" => "N", "Number" => "N", "Nd" => "Nd",
        "Hiragana" => "Hiragana", "Greek" => "Greek", "ASCII" => "ASCII",
        "Any" => "Any", "Assigned" => "Assigned", "Cased_Letter" => "LC",
        "digit" => "Nd", "alpha" => "Alphabetic", "alnum" => "Alnum",
        "word" => "Word", "space" => "Space", "Alnum" => "Alnum", "Word" => "Word",
        "Space" => "Space", "XDigit" => "XDigit", "Cntrl" => "Cntrl",
        "Lower" => "Lowercase", "Lowercase" => "Lowercase",
        "Upper" => "Uppercase", "Uppercase" => "Uppercase",
        "Blank" => "POSIX_blank", "Graph" => "POSIX_graph", "Print" => "POSIX_print"
      }.freeze
      ASCII_WORD = [[0x30, 0x39], [0x41, 0x5a], [0x5f, 0x5f], [0x61, 0x7a]].each(&:freeze).freeze
      CACHE = {} # rubocop:disable Style/MutableConstant
      module_function

      def ranges(name, negate: false)
        canonical = canonical_name(name)
        key = [canonical, negate]
        return CACHE[key] if CACHE.key?(key)

        ranges = if canonical.start_with?("POSIX_")
          posix_ranges(canonical.delete_prefix("POSIX_"))
        else
          property_ranges(canonical, name)
        end
        ranges = complement(ranges) if negate
        CACHE[key] = ranges.map { |range| range.dup.freeze }.freeze
      end

      def boundary_word_ranges(binary: false)
        return ASCII_WORD if binary

        CACHE[:boundary_word] ||= begin
          groups = %w[Alphabetic M Nd Pc].flat_map { |name| Data::PROPERTIES.fetch(name) }
          # Onigmo uses its Latin-1 ctype table below U+0100.
          latin1_numbers = Data::PROPERTIES.fetch("No").select { |_, hi| hi < 0x100 }
          merge_ranges(groups + latin1_numbers + [[0x200c, 0x200d]]).each(&:freeze).freeze
        end
      end

      def known?(name)
        canonical = canonical_name(name)
        canonical.start_with?("POSIX_") || Data::PROPERTIES.key?(canonical) || extended_properties.key?(canonical)
      end

      def canonical_name(name)
        raw = name.to_s.strip
        prefix, value = raw.split("=", 2)
        raw = value if value && normalize_name(prefix) != "age"
        normalized = normalize_name(raw)
        alias_entry = ALIASES.find { |candidate, _canonical| normalize_name(candidate) == normalized }
        return alias_entry.last if alias_entry

        Data::PROPERTIES.keys.find { |candidate| normalize_name(candidate) == normalized } ||
          extended_names.fetch(normalized, raw)
      end

      def extended_properties
        extended_names
        Data::EXTENDED_PROPERTIES
      end

      def extended_names
        @extended_names ||= begin
          require_relative "data/extended_properties" unless defined?(Data::EXTENDED_PROPERTIES)
          names = Data::PROPERTY_ALIASES.to_h { |name, canonical| [normalize_name(name), canonical] }
          names.merge(Data::EXTENDED_PROPERTIES.keys.to_h { |name| [normalize_name(name), name] }).freeze
        end
      end

      def normalize_name(name)
        name.to_s.delete("-_ ").downcase
      end

      def property_ranges(canonical, original_name)
        case canonical
        when "Alnum"
          posix_ranges("alnum")
        else
          Data::PROPERTIES.fetch(canonical) { extended_properties.fetch(canonical) }
        end
      rescue KeyError
        raise CompileError, "unknown Unicode property: #{original_name}"
      end

      def complement(ranges)
        result = []
        cursor = 0
        ranges.each do |lo, hi|
          result << [cursor, lo - 1] if cursor < lo
          cursor = hi + 1
        end
        result << [cursor, 0x10ffff] if cursor <= 0x10ffff
        result
      end

      def posix_ranges(name)
        return complement(posix_ranges(name.delete_prefix("^"))) if name.start_with?("^")

        alpha = Data::PROPERTIES.fetch("Alphabetic")
        case name
        when "alnum" then merge_ranges(alpha + Data::PROPERTIES.fetch("Nd"))
        when "alpha" then alpha
        when "blank"
          [[0x09, 0x09], [0x20, 0x20], [0xa0, 0xa0], [0x1680, 0x1680],
           [0x2000, 0x200a], [0x202f, 0x202f], [0x205f, 0x205f], [0x3000, 0x3000]]
        when "cntrl" then Data::PROPERTIES.fetch("Cntrl")
        when "digit" then Data::PROPERTIES.fetch("Nd")
        when "graph" then complement(merge_ranges(%w[Space Cc Cn Cs].flat_map { |category| Data::PROPERTIES.fetch(category) }))
        when "lower" then merge_ranges(Data::PROPERTIES.fetch("Ll") + Data::PROPERTIES.fetch("Lowercase"))
        when "print" then merge_ranges(posix_ranges("graph") + Data::PROPERTIES.fetch("Zs"))
        when "punct" then merge_ranges(Data::PROPERTIES.fetch("P") + "$+<=>^`|~".bytes.map { |byte| [byte, byte] })
        when "space" then Data::PROPERTIES.fetch("Space")
        when "upper" then merge_ranges(Data::PROPERTIES.fetch("Lu") + Data::PROPERTIES.fetch("Uppercase"))
        when "word" then Data::PROPERTIES.fetch("Word")
        when "xdigit" then [[0x30, 0x39], [0x41, 0x46], [0x61, 0x66]]
        else raise CompileError, "unknown POSIX character class: #{name}"
        end
      end

      def merge_ranges(ranges)
        ranges.sort_by(&:first).each_with_object([]) do |range, merged|
          if merged.empty? || range.first > merged.last.last + 1
            merged << range.dup
          else
            merged.last[1] = [merged.last.last, range.last].max
          end
        end
      end
    end
  end
end

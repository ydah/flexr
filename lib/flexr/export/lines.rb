# frozen_string_literal: true

require_relative "regexp_source"

module Flexr
  module Export
    # Checks for editor engines that match one line at a time (TextMate, Monarch). An engine sees a line
    # and its line feed, never bytes after it, so a rule that continues past a line feed needs a region:
    # an opening literal, a body, and a closing literal that the engine searches for on later lines.
    module Lines
      LINE_FEED = 0x0a
      # Region forms:
      # - upto: `open(?~close)close`. The token ends at the first close after open, which is where an editor's end
      #   search stops, or at a later close that overlaps the first one. After `"""`, that is one or two more quotes.
      # - first: the same, but the token always ends at the first close. In both forms, E X can hide a close.
      # - delimited: `D(?:E X|C)*D` with single code points D and E, and code point sets C and X where C
      #   excludes D and E. The token ends at the first D that is not part of an escape. E may be D when X is D, as
      #   in 'It''s'.
      Region = Data.define(:kind, :open, :close, :escape, :escaped, :body) do
        # What can follow the first close so that the text ends with a close that overlaps it, longest first.
        def tails
          return [] unless kind == :upto

          (1...close.length).select { |size| close.start_with?(close[size..]) }.reverse.map { |size| close[-size..] }
        end
      end

      module_function

      # Shortest UTF-8 string accepted by the DFA that has a line feed before its last byte.
      def crossing_witness(dfa)
        paths = shortest_paths(dfa)
        live = live_states(dfa)
        best = nil
        paths.each do |state, prefix|
          following = step(dfa, state, LINE_FEED)
          next unless following && live.include?(following)

          completion = shortest_completion(dfa, following, live, nonempty: true)
          next unless completion

          candidate = prefix + LINE_FEED.chr + completion
          best = candidate if best.nil? || candidate.bytesize < best.bytesize
        end
        best&.force_encoding(Encoding::UTF_8)
      end

      def terminal_line_feed_witness(dfa)
        shortest_paths(dfa, nonempty: true).each do |state, prefix|
          following = step(dfa, state, LINE_FEED)
          return "#{prefix}\n".force_encoding(Encoding::UTF_8) if following && accepting?(dfa, following)
        end
        nil
      end

      def line_feed?(dfa)
        shortest_paths(dfa).any? do |state, _|
          following = step(dfa, state, LINE_FEED)
          following && accepting?(dfa, following)
        end
      end

      # Shortest input that starts with `prefix` and also starts with a string the DFA accepts, if any.
      def shared_start(dfa, prefix)
        live = live_states(dfa)
        state = dfa.start
        prefix.each_byte do |byte|
          state = step(dfa, state, byte)
          return nil unless state && live.include?(state)
          return prefix.dup if accepting?(dfa, state)
        end
        completion = shortest_completion(dfa, state, live, nonempty: false)
        (prefix.b + completion).force_encoding(Encoding::UTF_8) if completion
      end

      # The region with the language of `dfa`, however its regexp is written. With nothing between them, the opening and
      # the closing literal are the shortest text. The block gives the DFA of a region.
      def equivalent_region(dfa)
        text = shortest_completion(dfa, dfa.start, live_states(dfa), nonempty: true).force_encoding(Encoding::UTF_8)
        (1...text.length).each do |size|
          open = text[0, size]
          close = text[size..]
          next unless line_literal?(open) && line_literal?(close) && accept?(dfa, "#{open}a#{close}")

          escape = "\\" unless close.include?("\\") || accept?(dfa, "#{open}\\#{close}")
          escaped = accept?(dfa, "#{open}\\\n#{close}") ? RegexpSource::ANY : RegexpSource.complement([[LINE_FEED, LINE_FEED]]) if escape
          %i[first upto].each do |kind|
            region = Region.new(kind: kind, open: open, close: close, escape: escape, escaped: escaped, body: nil)
            return region if same_language?(dfa, yield(region))
          end
        end
        nil
      end

      def accept?(dfa, text)
        state = text.each_byte.inject(dfa.start) { |current, byte| step(dfa, current, byte) || (return false) }
        accepting?(dfa, state)
      end

      def same_language?(left, right)
        lives = [left, right].map { |dfa| live_states(dfa) }
        seen = { [left.start, right.start] => true }
        queue = seen.keys
        until queue.empty?
          pair = queue.shift
          return false unless accepting?(left, pair[0]) == accepting?(right, pair[1])

          256.times do |byte|
            following = [step(left, pair[0], byte), step(right, pair[1], byte)]
            alive = following.zip(lives).map { |state, live| live.include?(state) }
            return false unless alive[0] == alive[1]
            next if !alive.first || seen[following]

            seen[following] = true
            queue << following
          end
        end
        true
      end

      # A string accepted by `dfa` whose first character is accepted by `first`, a one-character DFA.
      def start_within(dfa, first)
        live = live_states(dfa)
        seen = { [dfa.start, first.start] => true }
        queue = [[dfa.start, first.start, "".b]]
        until queue.empty?
          state, character, prefix = queue.shift
          256.times do |byte|
            following = step(dfa, state, byte)
            next_character = step(first, character, byte)
            next unless following && next_character && live.include?(following)

            text = prefix + byte.chr
            if accepting?(first, next_character)
              completion = shortest_completion(dfa, following, live, nonempty: false)
              return (text + completion).force_encoding(Encoding::UTF_8) if completion
            elsif !seen[[following, next_character]]
              seen[[following, next_character]] = true
              queue << [following, next_character, text]
            end
          end
        end
      end

      # Ranges X when the regexp is `X+` and X contains a line feed. Its longest match is a maximal run of X, so
      # after a line feed the rest of the run is again a maximal run of X on the next line.
      def run(ast)
        return unless ast.is_a?(Regexp::AST::Repeat) && ast.minimum == 1 && ast.maximum.nil?

        ranges = set(ast.child)
        ranges if ranges && RegexpSource.include?(ranges, LINE_FEED)
      end

      def regexp_region(ast)
        return unless ast.is_a?(Regexp::AST::Seq)

        upto_region(ast.children) || delimited_region(ast.children)
      end

      def upto_region(children)
        index = children.index { |child| child.is_a?(Regexp::AST::Absence) }
        return unless index

        open = literal_nodes(children.first(index))
        close = literal_nodes(children.drop(index + 1))
        inner = children.fetch(index).child
        inner = literal_nodes(inner.is_a?(Regexp::AST::Seq) ? inner.children : [inner])
        return unless open && close && inner == close && line_literal?(open) && line_literal?(close)

        Region.new(kind: :upto, open: open, close: close, escape: nil, escaped: nil, body: nil)
      end

      def delimited_region(children)
        return unless children.length == 3

        first, repeat, last = children
        delimiter = literal_nodes([first])
        return unless delimiter && delimiter == literal_nodes([last]) && delimiter != "\n"
        return unless repeat.is_a?(Regexp::AST::Repeat) && repeat.minimum.zero? && repeat.maximum.nil?

        branches = repeat.child.is_a?(Regexp::AST::Alt) ? repeat.child.children : [repeat.child]
        sets, escapes = branches.partition { |branch| set(branch) }
        return unless sets.one? && escapes.length <= 1

        body = set(sets.first)
        escape, escaped = escape_branch(escapes.first) if escapes.any?
        return if escapes.any? && !(escape && escaped && (escape != delimiter || escaped == [[delimiter.ord, delimiter.ord]]))
        return if [delimiter, escape].compact.any? { |character| RegexpSource.include?(body, character.ord) }

        Region.new(kind: :delimited, open: delimiter, close: delimiter, escape: escape, escaped: escaped, body: body)
      end

      def escape_branch(branch)
        return unless branch.is_a?(Regexp::AST::Seq) && branch.children.length == 2

        [literal_nodes([branch.children.first]), set(branch.children.last)]
      end

      def set(node)
        RegexpSource.ranges(node) if node.is_a?(Regexp::AST::CharClass) || node.is_a?(Regexp::AST::CodepointRange)
      rescue RegexpSource::Unrenderable
        nil
      end

      def literal_nodes(nodes)
        return if nodes.empty?
        return unless nodes.all? { |node| node.is_a?(Regexp::AST::CodepointRange) && node.lo == node.hi }

        nodes.map { |node| node.lo.chr(Encoding::UTF_8) }.join
      end

      def line_literal?(text)
        text && !text.empty? && !text.include?("\n")
      end

      def shortest_paths(dfa, nonempty: false)
        paths = nonempty ? {} : { dfa.start => "".b }
        queue = [[dfa.start, "".b]]
        until queue.empty?
          state, prefix = queue.shift
          256.times do |byte|
            following = step(dfa, state, byte)
            next if following.nil? || paths.key?(following)

            path = paths[following] = prefix + byte.chr
            queue << [following, path]
          end
        end
        paths
      end

      def live_states(dfa)
        reverse = Hash.new { |hash, key| hash[key] = [] }
        dfa.transitions.each_with_index do |row, from|
          row.each { |to| reverse[to] << from if to }
        end
        live = dfa.states.times.select { |state| accepting?(dfa, state) }
        queue = live.dup
        until queue.empty?
          reverse[queue.shift].each do |from|
            next if live.include?(from)

            live << from
            queue << from
          end
        end
        live
      end

      def shortest_completion(dfa, state, live, nonempty:)
        return "".b if !nonempty && accepting?(dfa, state)

        seen = { state => true }
        queue = [[state, "".b]]
        until queue.empty?
          current, suffix = queue.shift
          256.times do |byte|
            following = step(dfa, current, byte)
            next unless following && live.include?(following)

            text = suffix + byte.chr
            return text if accepting?(dfa, following)
            next if seen[following]

            seen[following] = true
            queue << [following, text]
          end
        end
      end

      def step(dfa, state, byte) = dfa.transitions.fetch(state)[dfa.ec.fetch(byte)]

      def accepting?(dfa, state) = !dfa.accepts.fetch(state).empty?
    end
  end
end

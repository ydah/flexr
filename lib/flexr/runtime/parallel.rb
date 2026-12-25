# frozen_string_literal: true

module Flexr
  module Runtime
    class Parallel
      Mark = Data.define(:boundary, :token_index)
      Tape = Data.define(:tokens, :marks, :eof) do
        def join(boundary)
          index = marks.bsearch_index { |mark| mark.boundary.position >= boundary.position }
          while index && (mark = marks[index]) && mark.boundary.position == boundary.position
            candidate = mark.boundary
            return mark if boundary.converges?(candidate, delta: 0) &&
              boundary.line == candidate.line && boundary.column == candidate.column

            index += 1
          end
        end
      end
      private_constant :Mark, :Tape

      def self.tokens(lexer_class, input, workers:, min_bytes:, filename:)
        raise ArgumentError, "parallel input must be a String" unless input.is_a?(String)
        raise ArgumentError, "workers must be a positive Integer" unless workers.is_a?(Integer) && workers.positive?
        raise ArgumentError, "min_bytes must be a nonnegative Integer" unless min_bytes.is_a?(Integer) && min_bytes >= 0

        return lexer_class.new(input, filename: filename).tokens if
          workers == 1 || input.bytesize < min_bytes || !eligible?(lexer_class, input, filename)

        source = String.new(input).freeze
        plan = ParallelPlan.new(lexer_class, source, workers: workers)
        return lexer_class.new(source, filename: filename).tokens if plan.chunks.size <= 1

        new(lexer_class, source, filename).run(plan)
      end

      def self.eligible?(lexer_class, input, filename)
        return false unless defined?(Ractor) && RUBY_ENGINE == "ruby"

        # CRuby 4.0.6 fixes crashes during parallel super dispatch (Ruby #22075 and #22084).
        version = RUBY_VERSION.split(".").map(&:to_i)
        return false if (version <=> [4, 0, 6]).negative?
        # Before CRuby 4.1 (ruby/ruby#18552), Windows can wait forever for a Ractor while another thread is alive.
        return false if (version <=> [4, 1]).negative? && RUBY_PLATFORM.match?(/mswin|mingw/) && Thread.list.size > 1
        return false unless input.instance_of?(String) && input.singleton_methods.empty?
        return false unless filename.nil? || (filename.instance_of?(String) && filename.singleton_methods.empty?)
        return false unless Boundary.standard_lexer?(lexer_class)

        spec = lexer_class.__flexr_spec
        spec.backend != :firstmatch && spec.eof_rules.empty? && !spec.options[:input_stack] &&
          spec.rules.all? { |rule| rule.emit? || rule.skip? } &&
          (spec.encoding != Encoding::UTF_8 || input.b.force_encoding(Encoding::UTF_8).valid_encoding?)
      end
      private_class_method :eligible?

      def self.scan_chunk(lexer_class, source, chunk, filename, type_ids)
        # Layout and the previous token are unknown at a seed, so those lexers
        # keep every mark to let the coordinator join once the context agrees.
        contextual = lexer_class.__flexr_config.options[:indentation] || lexer_class.__flexr_token_filters
        tapes = []
        chunk.seeds.each do |seed|
          next if !contextual && tapes.any? { |tape| tape.marks.any? { |mark| mark.boundary.position == seed.position } }

          scanner = RelexScanner.new(lexer_class, source, filename: filename, error_mode: :raise, track_reads: false)
          origin = scanner.start_at(seed.position, line: seed.line, column: seed.column)
          tapes << scan_tape(scanner, origin, chunk.limit, compact: chunk.certified && !contextual, type_ids: type_ids)
        end
        tapes
      end

      def self.scan_tape(scanner, origin, limit, compact:, type_ids:)
        tape_lexer = scanner.extend(TokenTape::WorkerCursor).tape_lexer if type_ids
        tokens = []
        marks = [Mark.new(origin, 0)]
        loop do
          token = scanner.next_token
          unless token
            boundary = scanner.boundary
            marks << Mark.new(boundary, tokens.size) if boundary
            return Tape.new(tokens, marks, true)
          end

          if tape_lexer
            tape_lexer.append_tape_row(tokens, type_ids.fetch(token))
          else
            tokens << token
          end
          at_limit = limit && scanner.position >= limit
          next if compact && marks.size > 1 && !at_limit

          boundary = scanner.boundary
          next unless boundary

          marks << Mark.new(boundary, tokens.size)
          return Tape.new(tokens, marks, false) if at_limit
        end
      rescue LexError
        Tape.new(tokens.take(marks.last.token_index), marks, false)
      end
      private_class_method :scan_tape

      def initialize(lexer_class, source, filename)
        @source = source
        @filename = filename.is_a?(String) ? String.new(filename).freeze : filename
        @worker_tokens = TokenTape::WorkerTokens.new(lexer_class, source, @filename) if
          TokenTape::FastScan.eligible?(lexer_class, source)
        @scanner = RelexScanner.new(lexer_class, source, filename: @filename, error_mode: :raise, track_reads: false)
        @boundary = @scanner.boundary
        @tokens = []
      end

      def run(plan)
        # Workers give instances of these classes singleton classes. Before ruby/ruby#20736, CRuby published a
        # class's superclasses array unsafely when its first singleton class was made, so make one here first.
        [plan.lexer_class, RelexScanner, Buffer, Interpreter].each { |klass| klass.allocate.singleton_class }
        running = []
        type_ids = @worker_tokens&.type_ids
        plan.chunks.each_with_object(running) do |chunk, pending|
          worker = Ractor.new(plan.lexer_class, @source, chunk, @filename, type_ids) do |lexer_class, source, fragment, filename, type_ids|
            Parallel.scan_chunk(lexer_class, source, fragment, filename, type_ids)
          end
          pending << [worker, chunk.limit]
        end

        until running.empty?
          worker, limit = running.shift
          break if merge(worker.value, limit)
        end
        @tokens
      ensure
        running.each do |job|
          job.first.value
        rescue Ractor::RemoteError
          next
        end
      end

      private

      def append_tokens(tokens, offset)
        if @worker_tokens
          @worker_tokens.append_to(@tokens, tokens, offset)
        else
          @tokens.concat(offset.zero? ? tokens : tokens.drop(offset))
        end
      end

      def merge(tapes, limit)
        positioned = false
        loop do
          if @boundary
            return false if limit && @boundary.position >= limit

            mark = nil
            if (joined = tapes.find { |tape| mark = tape.join(@boundary) })
              append_tokens(joined.tokens, mark.token_index)
              return true if joined.eof

              @boundary = joined.marks.last.boundary
              tapes.delete(joined)
              positioned = false
              next
            end

            @scanner.restore(@boundary) unless positioned
            positioned = true
          end

          token = @scanner.next_token
          return true unless token

          @tokens << token
          @boundary = @scanner.boundary
        end
      end
    end
  end
end

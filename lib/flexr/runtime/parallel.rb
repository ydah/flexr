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

        source = Buffer.new(input, max_buffer_size: input.bytesize, freeze_input: true, encoding: lexer_class.__flexr_config.encoding).source
        tokens = slice_tokens(lexer_class, source, workers, filename) if sliceable?(lexer_class)
        return tokens if tokens
        return lexer_class.new(source, filename: filename).tokens if batched?(lexer_class)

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
          (spec.rules.all? { |rule| rule.emit? || rule.skip? } || simple_actions?(lexer_class)) &&
          (spec.encoding != Encoding::UTF_8 || input.b.force_encoding(Encoding::UTF_8).valid_encoding?)
      end

      # The generated loop has a type for each action that only emits the text or a plain conversion of it.
      def self.simple_actions?(lexer_class)
        return false unless lexer_class.const_defined?(:FLEXR_BATCH_TYPES) && String.instance_method(:upcase).source_location.nil?

        types = lexer_class.const_get(:FLEXR_BATCH_TYPES)
        lexer_class.__flexr_rules.each_with_index.all? { |rule, index| rule.skip? || types[index] }
      end

      # A serial scan collects these tokens in one loop, which is faster than joining worker tapes.
      def self.batched?(lexer_class)
        return lexer_class.private_method_defined?(:__flexr_generated_token_batch) if lexer_class.__flexr_generated?

        !lexer_class.__flexr_token_filters && context_free?(lexer_class)
      end

      # Workers can scan separate slices when no match depends on text outside its own bytes.
      # Struct tokens hold locations, so they need the generated loop, which accepts a start position.
      def self.sliceable?(lexer_class)
        config = lexer_class.__flexr_config
        supported = config.token_kind == :array ||
          (config.token_kind == :struct && lexer_class.private_method_defined?(:__flexr_generated_token_chunk))
        lexer_class.__flexr_generated? && supported && !config.options[:indentation] &&
          !lexer_class.__flexr_token_filters && context_free?(lexer_class)
      end

      def self.context_free?(lexer_class)
        compiled = lexer_class.compile!
        dfa = compiled.machines.fetch(:initial).dfa
        !dfa.starts && !dfa.context_dependent_end? && compiled.rules.none? do |rule|
          rule.trailing || rule.capture_patterns ||
            rule.pattern_conditions.any? { |condition| condition&.bol_only || condition&.end_anchor }
        end
      end

      # Every token ends at a certified cut, so the tokens of the slices are the tokens of the input.
      # Returns nil after a lexical error or without such a cut.
      def self.slice_tokens(lexer_class, source, workers, filename)
        plan = ParallelPlan.new(lexer_class, source, workers: workers)
        seeds = plan.chunks.select(&:certified).map { |chunk| chunk.seeds.first }
        return if seeds.size <= 1

        filename = String.new(filename).freeze if filename
        limits = seeds.drop(1).map(&:position) << source.bytesize
        running = seeds.zip(limits).map do |seed, limit|
          Ractor.new(plan.lexer_class, source, filename, seed, limit) do |*slice|
            Parallel.scan_slice(*slice)
          rescue StandardError
            nil
          end
        end
        batches = running.map(&:value)
        batches.flatten(1) if batches.all?
      end

      def self.scan_slice(lexer_class, source, filename, seed, limit)
        return lexer_class.new(source.byteslice(seed.position...limit)).tokens if lexer_class.__flexr_config.token_kind == :array

        lexer = lexer_class.new(source, filename: filename)
        return if lexer.token_limit_required? || lexer.scan_steps_guarded? || !TokenBatch.default_hooks?(lexer)

        tables = lexer_class.__flexr_generated_tables.fetch(:initial)
        progress = [seed.position, nil, nil, seed.line, seed.column, seed.position]
        tokens = []
        nil while lexer.__send__(:__flexr_generated_token_chunk, source, limit, tables, tokens, progress)
        tokens if progress.first == limit
      end
      private_class_method :eligible?, :simple_actions?, :batched?, :sliceable?, :context_free?, :slice_tokens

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

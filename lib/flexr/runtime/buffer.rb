# frozen_string_literal: true

module Flexr
  module Runtime
    class Buffer
      DEFAULT_CHUNK_SIZE = 64 * 1024

      attr_reader :base_offset, :chunk_size, :max_buffer_size, :push_source

      def initialize(input, chunk_size: DEFAULT_CHUNK_SIZE, max_buffer_size: 64 * 1024 * 1024,
                     retain_input: true, freeze_input: false, filename: nil, encoding: Encoding::BINARY)
        raise ArgumentError, "chunk_size must be positive" unless chunk_size.to_i.positive?
        raise ArgumentError, "max_buffer_size must be non-negative" if max_buffer_size.to_i.negative?

        @chunk_size = chunk_size.to_i
        @max_buffer_size = max_buffer_size.to_i
        @retain_input = retain_input
        @filename = filename
        @base_offset = 0
        @window_start = 0
        @io = input.is_a?(String) ? nil : input
        # Pathname#read always restarts.
        raise ArgumentError, "input must be a String or IO, not #{input.class}" if @io && (!@io.respond_to?(:read) || @io.respond_to?(:cleanpath))
        @push_source = input if @io && input.is_a?(Push::Source)
        @native_io = native_reader?
        @converting = @native_io && encoding == Encoding::UTF_8 && @io.internal_encoding == Encoding::UTF_8
        @short_read_ends = @native_io && !@converting

        @source = input.is_a?(String) ? input : String.new(encoding: encoding)
        @eof = @io.nil?
        ensure_buffer_size!(@source.bytesize)
        return unless freeze_input && input.is_a?(String)

        # File.read does this under LANG=C.
        mislabeled = encoding == Encoding::UTF_8 && input.encoding == Encoding::US_ASCII && !input.ascii_only?
        return if input.frozen? && !mislabeled

        @source = input.dup
        @source.force_encoding(encoding) if mislabeled
        @source.freeze
        ensure_buffer_size!(@source.bytesize)
      end

      def bytesize
        return @source.bytesize if @window_start.zero? && base_offset.zero?

        @base_offset + @source.bytesize - @window_start
      end

      def retained_bytesize
        @source.bytesize - @window_start
      end

      def source
        return @source if @window_start.zero?

        retained = @source.byteslice(@window_start..).to_s
        @source.frozen? ? retained.freeze : retained
      end

      alias acceleration_source source
      private :acceleration_source

      def stable_source
        @source if @retain_input && @window_start.zero? && base_offset.zero?
      end

      def scan_source
        @source if @retain_input && @source.frozen? && @window_start.zero? && base_offset.zero?
      end

      def getbyte(position)
        return @source.getbyte(position) if @window_start.zero? && base_offset.zero? && position < @source.bytesize

        index = position - @base_offset + @window_start
        return @source.getbyte(index) if position >= @base_offset && index < @source.bytesize

        ensure_available?(position + 1)
        @source.getbyte(storage_position(position))
      end

      def byteslice(range, length = nil)
        ensure_range(range, length) unless @eof
        if @window_start.zero? && base_offset.zero?
          return length ? @source.byteslice(range, length) : @source.byteslice(range)
        end

        if length
          @source.byteslice(storage_position(range), length)
        else
          @source.byteslice(storage_range(range))
        end
      end

      def ensure_available?(end_position)
        return true if end_position <= bytesize
        return false if @eof

        while bytesize < end_position && !@eof
          chunk = read_chunk
          if chunk.nil? || chunk.empty?
            @eof = true
            break
          end

          @source << (chunk.encoding == @source.encoding ? chunk : chunk.b.force_encoding(@source.encoding))
        end
        bytesize >= end_position
      end

      def read_to_end
        ensure_available?(Float::INFINITY)
        source
      end

      def eof_loaded?
        @eof
      end

      # Returns the frozen input of a retained IO once it is loaded. Files and StringIO never
      # wait for data, so they load at once. A caller may still change exposed bytes.
      def load_source
        load_all = @native_io && (!@io.respond_to?(:stat) || @io.stat.file?)
        @native_io = false
        ensure_available?(bytesize + 1) until !load_all || @eof || bytesize >= max_buffer_size
        @source.freeze if @eof && !@push_source && !@source_exposed
      end

      def eof?(position)
        !ensure_available?(position + 1)
      end

      def utf8_boundary?(position)
        return false if position < base_offset
        return true if position == base_offset
        return true unless ensure_available?(position)

        following = getbyte(position)
        return true if following.nil? || (following & 0xc0) != 0x80

        # A stray continuation byte may follow a complete character.
        ([position - 3, base_offset].max...position).none? { |start| start + utf8_character_length(start) > position }
      end

      def valid_utf8_at?(position)
        first = getbyte(position)
        return false unless first
        return true if first <= 0x7f

        length = if first.between?(0xc2, 0xdf)
          2
        elsif first.between?(0xe0, 0xef)
          3
        elsif first.between?(0xf0, 0xf4)
          4
        end
        return false unless length
        return false unless ensure_available?(position + length)

        byteslice(position, length).dup.force_encoding(Encoding::UTF_8).valid_encoding?
      end

      def utf8_character_length(position)
        first = getbyte(position)
        return 0 unless first
        return 1 if first <= 0x7f

        length = if first <= 0xdf
          2
        elsif first <= 0xef
          3
        else
          4
        end
        valid_utf8_at?(position) ? length : 1
      end

      def discard_before(position)
        return if @retain_input || position <= base_offset

        ending = [position, bytesize].min
        removed = ending - base_offset
        prune_backup_memos(ending) if @backup_memos
        @window_start += removed
        @base_offset = ending
        compact_storage!
      end

      private

      def native_reader?
        type = [::IO, *(::StringIO if defined?(::StringIO))].find { |candidate| @io.is_a?(candidate) }
        type && @io.method(:read).owner.equal?(type)
      end

      def ensure_range(range, length)
        if length
          ensure_available?(range + length)
          return
        end

        unless range.is_a?(Range)
          ensure_available?(range + 1)
          return
        end

        return read_to_end if range.end.nil?

        ending = range.end + (range.exclude_end? ? 0 : 1)
        ensure_available?(ending)
      end

      def storage_position(position)
        local = position - base_offset
        return @window_start + local unless local.negative?

        raise RangeError, "byte #{position} has been discarded from the streaming buffer"
      end

      def storage_range(range)
        return storage_position(range) unless range.is_a?(Range)

        ending = range.end
        Range.new(storage_position(range.begin), ending.nil? ? nil : storage_position(ending), range.exclude_end?)
      end

      def ensure_buffer_size!(size)
        return if size <= max_buffer_size

        raise BufferTooLargeError.new(filename: @filename, byte_pos: bytesize)
      end

      def read_chunk
        capacity = max_buffer_size - retained_bytesize
        if capacity.zero?
          probe = read_io(1)
          if probe.nil? || probe.empty?
            @eof = true
            return nil
          end

          raise BufferTooLargeError.new(filename: @filename, byte_pos: bytesize)
        end

        size = [@chunk_size, capacity].min
        chunk = read_io(size)
        # IO#read(size) returns fewer bytes only at the end of the input.
        @eof = true if @short_read_ends && chunk && chunk.bytesize < size
        chunk
      end

      # IO#read(size) returns the bytes from before a conversion such as "r:Shift_JIS:UTF-8".
      def read_io(size)
        return @io.read(size) unless @converting

        # gets completes the last character, which can exceed the size.
        @io.gets(nil, size)&.tap { |chunk| ensure_buffer_size!(retained_bytesize + chunk.bytesize) }
      end

      def compact_storage!
        return if @window_start.zero?

        frozen_source = @source.frozen?
        if @window_start == @source.bytesize
          @source = String.new(encoding: @source.encoding)
          @window_start = 0
        elsif @window_start >= @chunk_size || @window_start * 2 >= @source.bytesize
          @source = @source.byteslice(@window_start..)
          @window_start = 0
        end
        @source.freeze if frozen_source
      end
    end

    BUFFER_BYTESLICE = Buffer.instance_method(:byteslice).source_location.map(&:freeze).freeze
    private_constant :BUFFER_BYTESLICE
  end
end

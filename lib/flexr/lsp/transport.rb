# frozen_string_literal: true

require "json"

module Flexr
  module LSP
    class Transport
      class FrameError < StandardError; end

      def initialize(input, output)
        @input = input.binmode
        @output = output.binmode
      end

      def read
        size = nil
        while (line = @input.gets("\n", 8192))
          break if line == "\r\n"

          match = /\AContent-Length:\s*(\d+)\r\n\z/i.match(line)
          next unless match

          raise FrameError, "duplicate Content-Length" if size

          size = Integer(match[1], 10)
        end
        return :eof unless line

        raise FrameError, "invalid Content-Length" unless size&.between?(1, 16 * 1024 * 1024)

        bytes = @input.read(size)
        raise FrameError, "truncated message body" unless bytes&.bytesize == size

        JSON.parse(bytes)
      end

      def write(message)
        body = JSON.generate(message)
        @output.write("Content-Length: #{body.bytesize}\r\n\r\n", body)
        @output.flush
      end
    end
  end
end

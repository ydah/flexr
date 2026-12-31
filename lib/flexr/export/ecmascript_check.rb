# frozen_string_literal: true

require "json"
require "open3"

module Flexr
  module Export
    # Runs regexps in Node.js and in Onigmo and reports the first input where their anchored match lengths differ.
    # Each regexp is applied to every suffix of every input, the way Monarch applies `^(?:regexp)` to the rest
    # of a line.
    class EcmascriptCheck
      Pair = Data.define(:onigmo, :ecmascript)
      Difference = Data.define(:pair_index, :input, :offset, :onigmo, :ecmascript)
      class Unavailable < StandardError; end
      class Rejected < StandardError
        attr_reader :pair_index

        def initialize(pair_index, message)
          @pair_index = pair_index
          super(message)
        end
      end

      SCRIPT = <<~JS
        const fs = require("fs");
        const request = JSON.parse(fs.readFileSync(0, "utf8"));
        const regexps = [];
        for (const [index, source] of request.regexps.entries()) {
          try { regexps.push(new RegExp(`^(?:${source})`, "u")); }
          catch (error) { process.stdout.write(JSON.stringify({ rejected: index, message: error.message })); process.exit(0); }
        }
        const suffixes = request.inputs.map((input) => {
          const characters = Array.from(input);
          return characters.map((_, offset) => characters.slice(offset).join(""));
        });
        const lengths = regexps.map((regexp) => suffixes.map((texts) => texts.map((text) => {
          const match = regexp.exec(text);
          return match ? Array.from(match[0]).length : null;
        })));
        process.stdout.write(JSON.stringify({ lengths }));
      JS
      private_constant :SCRIPT

      def initialize(node: ENV.fetch("FLEXR_NODE", "node"))
        @node = node
      end

      def first_difference(pairs, inputs)
        inputs = inputs.uniq.reject(&:empty?)
        return if pairs.empty? || inputs.empty?

        lengths = node_lengths(pairs.map(&:ecmascript), inputs)
        suffixes = inputs.map { |input| Array.new(input.length) { |offset| input[offset..] } }
        pairs.each_with_index do |pair, pair_index|
          regexp = ::Regexp.new("\\A(?:#{pair.onigmo})")
          inputs.each_with_index do |input, input_index|
            suffixes.fetch(input_index).each_with_index do |suffix, offset|
              match = regexp.match(suffix)
              onigmo = match && match[0].length
              ecmascript = lengths.fetch(pair_index).fetch(input_index).fetch(offset)
              next if onigmo == ecmascript

              return Difference.new(pair_index: pair_index, input: input, offset: offset, onigmo: onigmo, ecmascript: ecmascript)
            end
          end
        end
        nil
      end

      private

      def node_lengths(regexps, inputs)
        output, errors, status = Open3.capture3(@node, "-e", SCRIPT, stdin_data: JSON.generate(regexps: regexps, inputs: inputs))
        raise Unavailable, "#{@node} exited with #{status.exitstatus}: #{errors.strip}" unless status.success?

        result = JSON.parse(output)
        raise Rejected.new(result.fetch("rejected"), result.fetch("message")) if result.key?("rejected")

        result.fetch("lengths")
      rescue SystemCallError => e
        raise Unavailable, "#{@node}: #{e.message}"
      end
    end
  end
end

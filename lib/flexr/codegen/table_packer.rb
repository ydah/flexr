# frozen_string_literal: true

module Flexr
  module Codegen
    module TablePacker
      module_function

      def pack(rows, compression: :rows)
        full = compression.to_sym == :full
        base = []
        default = rows.map { |row| row.tally.max_by { |_value, count| count }&.first }
        fallback = full ? Array.new(rows.length) : nil
        next_table = []
        check = []
        next_offset = {}
        occupied = 0
        rows.each_with_index do |row, state|
          if full
            candidate, matches = rows.each_index.take(state).map do |other_state|
              [other_state, row.each_index.count { |class_id| row[class_id] == rows[other_state][class_id] }]
            end.max_by(&:last)
            fallback[state] = candidate if candidate && matches > row.count { |value| value == default[state] }
          end
          inherited = fallback && fallback[state] ? rows.fetch(fallback.fetch(state)) : nil
          entries = row.each_index.reject do |class_id|
            row[class_id] == (inherited ? inherited[class_id] : default[state])
          end
          offset = next_offset.fetch(entries, 0)
          # Bit n is set if an entry collides at offset + n, so the first clear bit is the first offset that fits.
          collisions = entries.reduce(0) { |bits, class_id| bits | (occupied >> (offset + class_id)) }
          offset += (~collisions & (collisions + 1)).bit_length - 1
          # Slots never become free, so this shape can resume past its last placement.
          next_offset[entries] = offset + 1 unless entries.empty?
          base[state] = offset
          entries.each do |class_id|
            index = offset + class_id
            next_table[index] = row[class_id]
            check[index] = state
          end
          occupied |= entries.reduce(0) { |bits, class_id| bits | (1 << class_id) } << offset
        end
        result = { base: base.freeze, default: default.freeze, next: next_table.freeze, check: check.freeze }
        result[:fallback] = fallback.freeze if fallback
        result.freeze
      end

      # Base64 tables hold little-endian integers with nil stored as -1. They
      # use 16 bits when every value fits, and :bits records the width.
      def encode(packed)
        encode_tables(%i[base default next check fallback].filter_map { |name| [name, packed[name]] if packed[name] })
      end

      def encode_direct(direct)
        encode_tables([[:nxt, direct.fetch(:nxt)]]).merge(classes: direct.fetch(:classes)).freeze
      end

      def encode_tables(tables)
        tables = tables.map { |name, values| [name, values.map { |value| value.nil? ? -1 : value }] }
        bits = tables.all? { |_name, values| values.all? { |value| value.between?(-1, 0x7fff) } } ? 16 : 32
        directive = bits == 16 ? "s<*" : "l<*"
        { encoding: :base64, bits: bits, **tables.to_h { |name, values| [name, [values.pack(directive)].pack("m0")] } }.freeze
      end
    end
  end
end

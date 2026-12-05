# frozen_string_literal: true

require_relative "../errors"

module Flexr
  module Grammar
    module Racc
      module_function

      def read(path)
        terminal_rows(read_states(path))
      end

      # A state without an action pointer reduces without reading a lookahead,
      # so Racc never asks the lexer for a token there. Leave its path out.
      def read_with_paths(path)
        states = read_states(path)
        reads = states.state_transition_table.action_pointer
        paths = viable_prefixes(states).each_with_index.map { |prefix, state| prefix if reads[state] }
        [terminal_rows(states), paths.freeze]
      end

      def read_states(path)
        load_racc
        build_states(File.read(path), path.to_s)
      end

      def load_racc
        require "racc/static"
      rescue LoadError => e
        raise CompileError, "parser-state generation requires the racc gem (#{e.message})"
      end

      def build_states(source, path)
        result = ::Racc::GrammarFileParser.new.parse(source, File.basename(path))
        states = ::Racc::States.new(result.grammar).nfa
        states.dfa
        if states.should_error_on_expect_mismatch?
          raise CompileError, "#{states.grammar.n_expected_srconflicts} shift/reduce conflicts are expected " \
                              "but #{states.n_srconflicts} shift/reduce conflicts exist"
        end
        states
      rescue StandardError => e
        raise CompileError.new("cannot build Racc parser states: #{e.message}", filename: path)
      end

      # Mirror Racc::Parser#_racc_do_parse_rb: an LR state accepts a lookahead
      # unless its compressed action resolves to the error action. Default
      # reductions therefore admit terminals without explicit actions, while
      # %nonassoc errors stay excluded.
      def terminal_rows(states)
        table = states.state_transition_table
        error = -table.reduce_n
        terms = table.token_table.filter_map do |symbol, number|
          next if number.zero? || symbol.value == :error

          [number, token_kind(symbol)]
        end

        table.action_pointer.map.with_index do |base, state|
          terms.filter_map do |number, kind|
            position = base && (base + number)
            action = if position && position >= 0 && table.action_check[position] == state && table.action_table[position]
              table.action_table[position]
            else
              table.action_default.fetch(state)
            end
            kind unless action == error
          end.uniq.freeze
        end.freeze
      end

      def viable_prefixes(states)
        paths = Array.new(states.size)
        paths[0] = [].freeze
        queue = [states[0]]
        queue.each do |state|
          state.goto_table.sort_by { |symbol, _target| symbol.ident }.each do |symbol, target|
            next if paths[target.ident]

            paths[target.ident] = (paths.fetch(state.ident) + [symbol.to_s]).freeze
            queue << target
          end
        end
        paths.freeze
      end

      # Racc compares lexer kinds with Symbol names and String character
      # literals. flexr kinds are Symbols, so a literal such as '+' becomes :"+".
      def token_kind(symbol)
        value = symbol.value
        default = case value
        when Symbol then value.inspect
        when String then value.dump
        end
        unless default && symbol.serialize == default
          raise CompileError, "Racc terminal #{symbol} converts to #{symbol.serialize}; " \
                              "parser-state generation supports Symbol and String terminals"
        end

        value.to_sym
      end

      private_class_method :read_states, :load_racc, :build_states, :terminal_rows, :viable_prefixes, :token_kind
    end
  end
end

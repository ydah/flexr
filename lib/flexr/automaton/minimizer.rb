# frozen_string_literal: true

module Flexr
  module Automaton
    module Minimizer
      module_function

      def minimize(dfa, &)
        dead = dfa.states
        rows = dfa.transitions.map { |row| row.map { |destination| destination.nil? ? dead : destination } }
        rows << Array.new(dfa.class_count, dead)
        partitions = initial_partitions(dfa, dead)
        predecessors = predecessor_index(rows, dfa.class_count)
        partitions = refine(partitions, predecessors, dfa.class_count)
        rebuild(dfa, partitions, dead, &)
      end

      def initial_partitions(dfa, dead)
        (0..dead).group_by { |state| state == dead ? [] : dfa.accepts[state] }.values
      end

      def predecessor_index(rows, class_count)
        Array.new(class_count) { Array.new(rows.length) { [] } }.tap do |index|
          rows.each_with_index do |row, state|
            row.each_with_index { |destination, class_id| index[class_id][destination] << state }
          end
        end
      end

      def refine(partitions, predecessors, class_count)
        blocks = partitions.dup
        block_of = []
        blocks.each_with_index { |block, id| block.each { |state| block_of[state] = id } }
        worklist = (0...blocks.length).to_a
        pending = Array.new(blocks.length, true)
        cursor = 0
        while cursor < worklist.length
          splitter_id = worklist.fetch(cursor)
          cursor += 1
          next unless pending[splitter_id]

          pending[splitter_id] = false
          splitter = blocks.fetch(splitter_id)
          class_count.times do |class_id|
            marked = {}
            splitter.each do |state|
              predecessors[class_id][state].each { |predecessor| marked[predecessor] = true }
            end
            next if marked.empty?

            touched = marked.each_key.group_by { |state| block_of[state] }
            split_blocks(touched, marked, blocks, block_of, worklist, pending)
          end
        end
        blocks
      end

      def split_blocks(touched, marked, blocks, block_of, worklist, pending)
        touched.each do |id, states|
          block = blocks.fetch(id)
          next if states.length == block.length

          inside, outside = block.partition { |state| marked[state] }
          new_id = blocks.length
          blocks[id] = outside
          blocks << inside
          inside.each { |state| block_of[state] = new_id }
          if pending[id]
            enqueue(new_id, worklist, pending)
          else
            enqueue(inside.length <= outside.length ? new_id : id, worklist, pending)
          end
        end
      end

      def enqueue(id, worklist, pending)
        worklist << id
        pending[id] = true
      end

      def rebuild(dfa, partitions, dead)
        groups = group_ids(partitions)
        dead_group = groups.fetch(dead)
        start_groups = (dfa.starts || [dfa.start]).map { |start| groups.fetch(start) }
        representatives = partitions.map { |partition| partition.find { |state| state != dead } }
        order = reachable_groups(dfa, groups, representatives, start_groups, dead_group)
        yield order.map { |group| representatives.fetch(group) } if block_given?
        index = order.each_with_index.to_h
        transitions = order.map do |group|
          representative = representatives.fetch(group)
          dfa.transitions.fetch(representative).map do |destination|
            next nil if destination.nil? || groups.fetch(destination) == dead_group

            index.fetch(groups.fetch(destination))
          end
        end
        accepts = order.map { |group| dfa.accepts.fetch(representatives.fetch(group)) }
        rule_ids = accepts.flatten.map(&:rule_index).uniq.sort
        DFA.new(transitions: transitions, accepts: accepts, ec: dfa.ec, class_count: dfa.class_count,
                start: 0, starts: dfa.starts && start_groups.map { |group| index.fetch(group) },
                left_context: dfa.left_context, rule_ids: rule_ids)
      end

      def group_ids(partitions)
        partitions.each_with_index.with_object({}) do |(partition, group), result|
          partition.each { |state| result[state] = group }
        end
      end

      def reachable_groups(dfa, groups, representatives, start_groups, dead_group)
        result = []
        queue = start_groups.uniq
        seen = {}
        cursor = 0
        while cursor < queue.length
          group = queue.fetch(cursor)
          cursor += 1
          next if seen[group] || (group == dead_group && !start_groups.include?(group))

          seen[group] = true
          result << group
          representative = representatives.fetch(group)
          dfa.transitions.fetch(representative).compact.each { |destination| queue << groups.fetch(destination) }
        end
        result
      end
    end
  end
end

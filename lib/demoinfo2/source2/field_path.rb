# frozen_string_literal: true

module Demoinfo2
  module Source2
    # Entity updates list the changed fields as "field paths" (up to 7 nested
    # indices), encoded as a Huffman-coded stream of operations on the
    # previous path. Ported from dotabuff/manta field_path.go / huffman.go (MIT).
    module FieldPath
      # [name, weight] in op-id order; weights define the Huffman tree.
      OPS = [
        [:plus_one, 36_271], [:plus_two, 10_334], [:plus_three, 1375], [:plus_four, 646],
        [:plus_n, 4128],
        [:push_one_left_delta_zero_right_zero, 35], [:push_one_left_delta_zero_right_non_zero, 3],
        [:push_one_left_delta_one_right_zero, 521], [:push_one_left_delta_one_right_non_zero, 2942],
        [:push_one_left_delta_n_right_zero, 560], [:push_one_left_delta_n_right_non_zero, 471],
        [:push_one_left_delta_n_right_non_zero_pack6_bits, 10_530],
        [:push_one_left_delta_n_right_non_zero_pack8_bits, 251],
        [:push_two_left_delta_zero, 0], [:push_two_pack5_left_delta_zero, 0],
        [:push_three_left_delta_zero, 0], [:push_three_pack5_left_delta_zero, 0],
        [:push_two_left_delta_one, 0], [:push_two_pack5_left_delta_one, 0],
        [:push_three_left_delta_one, 0], [:push_three_pack5_left_delta_one, 0],
        [:push_two_left_delta_n, 0], [:push_two_pack5_left_delta_n, 0],
        [:push_three_left_delta_n, 0], [:push_three_pack5_left_delta_n, 0],
        [:push_n, 0], [:push_n_and_non_topological, 310],
        [:pop_one_plus_one, 2], [:pop_one_plus_n, 0],
        [:pop_all_but_one_plus_one, 1837], [:pop_all_but_one_plus_n, 149],
        [:pop_all_but_one_plus_n_pack3_bits, 300], [:pop_all_but_one_plus_n_pack6_bits, 634],
        [:pop_n_plus_one, 0], [:pop_n_plus_n, 0], [:pop_n_and_non_topographical, 1],
        [:non_topo_complex, 76], [:non_topo_penultimate_plus_one, 271],
        [:non_topo_complex_pack4_bits, 99], [:finish, 25_474]
      ].freeze
      FINISH = OPS.size - 1

      # Builds the tree exactly like manta: repeatedly merge the two lightest
      # nodes (ties: higher value first); zero weights count as 1. Leaves are
      # op ids, internal nodes get values 40, 41, ...
      def self.build_tree
        nodes = OPS.each_with_index.map { |(_, w), v| { weight: [w, 1].max, value: v, leaf: true } }
        next_value = OPS.size
        while nodes.size > 1
          nodes.sort_by! { |n| [n[:weight], -n[:value]] }
          a = nodes.shift
          b = nodes.shift
          nodes << { weight: a[:weight] + b[:weight], value: next_value, left: a, right: b }
          next_value += 1
        end
        nodes.first
      end

      # Flattened tree: LEFT[node]/RIGHT[node] are child node ids, or
      # -(op + 1) for leaves.
      LEFT = []
      RIGHT = []
      flatten = lambda do |node|
        idx = LEFT.size
        LEFT << 0
        RIGHT << 0
        LEFT[idx] = node[:left][:leaf] ? -(node[:left][:value] + 1) : flatten.(node[:left])
        RIGHT[idx] = node[:right][:leaf] ? -(node[:right][:value] + 1) : flatten.(node[:right])
        idx
      end
      flatten.(build_tree)
      LEFT.freeze
      RIGHT.freeze

      # 8-bit lookup: [op, bits consumed] or [node to continue from, 0].
      LOOKUP_BITS = 8
      LOOKUP = Array.new(1 << LOOKUP_BITS) do |v|
        node = 0
        result = nil
        LOOKUP_BITS.times do |bit|
          child = ((v >> bit) & 1) == 1 ? RIGHT[node] : LEFT[node]
          if child.negative?
            result = [-child - 1, bit + 1]
            break
          end
          node = child
        end
        result || [node, 0]
      end.freeze

      module_function

      # Reads all field paths of one entity update. Each path is a frozen
      # Array of indices.
      def read_all(r)
        path = [-1]
        out = []
        loop do
          op = read_op(r)
          return out if op == FINISH

          apply(op, r, path)
          out << path.dup.freeze
        end
      end

      def read_op(r)
        op, consumed = LOOKUP[r.peek_bits(LOOKUP_BITS)]
        if consumed.positive?
          r.skip_bits(consumed)
          return op
        end

        r.skip_bits(LOOKUP_BITS)
        node = op
        loop do
          child = r.read_bits(1) == 1 ? RIGHT[node] : LEFT[node]
          return -child - 1 if child.negative?

          node = child
        end
      end

      def pop(path, n)
        n.times { path.pop }
      end

      # rubocop:disable Metrics
      def apply(op, r, p)
        case op
        when 0 then p[-1] += 1
        when 1 then p[-1] += 2
        when 2 then p[-1] += 3
        when 3 then p[-1] += 4
        when 4 then p[-1] += r.read_ubit_var_fp + 5
        when 5 then p << 0
        when 6 then p << r.read_ubit_var_fp
        when 7 then p[-1] += 1
                    p << 0
        when 8 then p[-1] += 1
                    p << r.read_ubit_var_fp
        when 9 then p[-1] += r.read_ubit_var_fp
                    p << 0
        when 10 then p[-1] += r.read_ubit_var_fp + 2
                     p << (r.read_ubit_var_fp + 1)
        when 11 then p[-1] += r.read_bits(3) + 2
                     p << (r.read_bits(3) + 1)
        when 12 then p[-1] += r.read_bits(4) + 2
                     p << (r.read_bits(4) + 1)
        when 13 then 2.times { p << r.read_ubit_var_fp }
        when 14 then 2.times { p << r.read_bits(5) }
        when 15 then 3.times { p << r.read_ubit_var_fp }
        when 16 then 3.times { p << r.read_bits(5) }
        when 17 then p[-1] += 1
                     2.times { p << r.read_ubit_var_fp }
        when 18 then p[-1] += 1
                     2.times { p << r.read_bits(5) }
        when 19 then p[-1] += 1
                     3.times { p << r.read_ubit_var_fp }
        when 20 then p[-1] += 1
                     3.times { p << r.read_bits(5) }
        when 21 then p[-1] += r.read_ubit_var + 2
                     2.times { p << r.read_ubit_var_fp }
        when 22 then p[-1] += r.read_ubit_var + 2
                     2.times { p << r.read_bits(5) }
        when 23 then p[-1] += r.read_ubit_var + 2
                     3.times { p << r.read_ubit_var_fp }
        when 24 then p[-1] += r.read_ubit_var + 2
                     3.times { p << r.read_bits(5) }
        when 25
          n = r.read_ubit_var
          p[-1] += r.read_ubit_var
          n.times { p << r.read_ubit_var_fp }
        when 26
          p.each_index { |i| p[i] += r.read_var_int32 + 1 if r.read_bool }
          r.read_ubit_var.times { p << r.read_ubit_var_fp }
        when 27 then pop(p, 1)
                     p[-1] += 1
        when 28 then pop(p, 1)
                     p[-1] += r.read_ubit_var_fp + 1
        when 29 then pop(p, p.size - 1)
                     p[0] += 1
        when 30 then pop(p, p.size - 1)
                     p[0] += r.read_ubit_var_fp + 1
        when 31 then pop(p, p.size - 1)
                     p[0] += r.read_bits(3) + 1
        when 32 then pop(p, p.size - 1)
                     p[0] += r.read_bits(6) + 1
        when 33 then pop(p, r.read_ubit_var_fp)
                     p[-1] += 1
        when 34 then pop(p, r.read_ubit_var_fp)
                     p[-1] += r.read_var_int32
        when 35
          pop(p, r.read_ubit_var_fp)
          p.each_index { |i| p[i] += r.read_var_int32 if r.read_bool }
        when 36 then p.each_index { |i| p[i] += r.read_var_int32 if r.read_bool }
        when 37 then p[-2] += 1
        when 38 then p.each_index { |i| p[i] += r.read_bits(4) - 7 if r.read_bool }
        else raise BitReader::Error, "unknown field path op #{op}"
        end
      end
      # rubocop:enable Metrics
    end
  end
end

# frozen_string_literal: true

require_relative "bit_reader"
require_relative "field_path"
require_relative "serializers"

module Demoinfo2
  module Source2
    # Tracks string tables and entity state from Source 2 packet messages.
    # Ported from dotabuff/manta string_table.go, class.go, entity.go (MIT).
    class Entities
      Klass = Struct.new(:id, :name, :serializer)

      # A nested table in entity state. Distinct from Array because vector
      # field values are plain Arrays.
      class Table < Array; end

      # One networked entity. +state+ is a nested Array indexed by field path.
      class Entity
        attr_reader :index, :serial, :klass, :state

        def initialize(index, serial, klass, state)
          @index = index
          @serial = serial
          @klass = klass
          @state = state
        end

        def name = @klass.name

        # Value of a field by its dotted name ("CBodyComponent.m_cellX"), or nil.
        def [](field_name)
          path = (@klass.paths ||= {})[field_name] ||= @klass.serializer.path_for_name(field_name) || false
          return nil unless path

          path.reduce(@state) { |node, i| node.is_a?(Table) ? node[i] : nil }
        end
      end

      Klass.class_eval { attr_accessor :paths }

      StringTable = Struct.new(:index, :name, :items, :user_data_fixed_size, :user_data_size_bits,
                               :flags, :varint_bit_counts)
      KEY_HISTORY = 32

      attr_reader :entities, :classes, :string_tables, :game_build

      def initialize
        @serializers = {}
        @classes = {}
        @class_id_bits = nil
        @baselines = {}
        @baseline_states = {}
        @entities = {}
        @string_tables = []
        @full_packets = 0
        @game_build = nil
      end

      def server_info(msg)
        @class_id_bits = Math.log2(msg.max_classes).floor + 1
        @game_build = msg.game_dir[%r{/dota_v(\d+)/}, 1]&.to_i
      end

      def send_tables(msg)
        data = msg.data
        size, pos = Demoinfo2.read_var_int32(data, 0)
        fs = CSVCMsg_FlattenedSerializer.decode(data.byteslice(pos, size))
        @serializers = Serializers.build(fs, game_build: @game_build)
      end

      def class_info(msg)
        msg.classes.each do |c|
          @classes[c.class_id] = Klass.new(c.class_id, c.network_name, @serializers[c.network_name])
        end
        update_baselines
      end

      def create_string_table(msg)
        table = StringTable.new(@string_tables.size, msg.name, {}, msg.user_data_fixed_size,
                                msg.user_data_size_bits, msg.flags, msg.using_varint_bitcounts)
        @string_tables << table
        data = msg.string_data
        data = Snappy.decompress(data) if msg.data_compressed && data.byteslice(0, 4) != "LZSS"
        parse_string_table(table, data, msg.num_entries).each { |item| table.items[item[0]] = item }
        update_baselines if table.name == "instancebaseline"
      end

      def update_string_table(msg)
        table = @string_tables[msg.table_id] or return
        parse_string_table(table, msg.string_data, msg.num_changed_entries).each do |index, key, value|
          if (existing = table.items[index])
            existing[1] = key if !key.empty? && key != existing[1]
            existing[2] = value unless value.empty?
          else
            table.items[index] = [index, key, value]
          end
        end
        update_baselines if table.name == "instancebaseline"
      end

      def string_table(name) = @string_tables.find { |t| t.name == name }

      # Applies a CSVCMsg_PacketEntities. Yields (entity, op) for each change,
      # op being :created, :updated, :left or :deleted.
      def packet_entities(msg)
        unless msg.legacy_is_delta
          return if @full_packets.positive?

          @full_packets += 1
        end

        r = BitReader.new(msg.entity_data)
        index = -1
        msg.updated_entries.times do
          index += r.read_ubit_var + 1
          cmd = r.read_bits(2)
          if (cmd & 1).zero?
            if (cmd & 2) != 0
              class_id = r.read_bits(@class_id_bits)
              serial = r.read_bits(17)
              r.read_var_uint32
              klass = @classes[class_id] or raise BitReader::Error, "unknown class #{class_id}"
              entity = Entity.new(index, serial, klass, deep_dup(baseline_state(klass)))
              @entities[index] = entity
              read_fields(r, klass.serializer, entity.state)
              yield entity, :created if block_given?
            else
              entity = @entities[index] or raise BitReader::Error, "unknown entity #{index}"
              read_fields(r, entity.klass.serializer, entity.state)
              yield entity, :updated if block_given?
            end
          else
            entity = @entities[index] or raise BitReader::Error, "unknown entity #{index}"
            if (cmd & 2) != 0
              @entities.delete(index)
              yield entity, :deleted if block_given?
            elsif block_given?
              yield entity, :left
            end
          end
        end
      end

      private

      def read_fields(r, serializer, state)
        FieldPath.read_all(r).each do |path|
          set(state, path, serializer.decoder_for(path).call(r))
        end
      end

      def set(state, path, value)
        node = state
        last = path.size - 1
        path.each_with_index do |i, depth|
          if depth == last
            node[i] = value unless node[i].is_a?(Table)
            return
          end
          node[i] = Table.new unless node[i].is_a?(Table)
          node = node[i]
        end
      end

      def deep_dup(state)
        Table.new(state.map { |v| v.is_a?(Table) ? deep_dup(v) : v })
      end

      def update_baselines
        return if @classes.empty?

        table = string_table("instancebaseline") or return
        table.items.each_value { |_, key, value| @baselines[Integer(key, 10)] = value }
        @baseline_states.clear
      end

      def baseline_state(klass)
        @baseline_states[klass.id] ||= begin
          raw = @baselines[klass.id] or raise BitReader::Error, "no baseline for class #{klass.id}"
          state = Table.new
          read_fields(BitReader.new(raw), klass.serializer, state)
          state
        end
      end

      def parse_string_table(table, data, count)
        items = []
        return items if data.nil? || data.empty?

        r = BitReader.new(data)
        index = -1
        history = []
        count.times do
          index = r.read_bool ? index + 1 : index + r.read_var_uint32 + 2

          key = ""
          if r.read_bool
            if r.read_bool
              pos = r.read_bits(5)
              size = r.read_bits(5)
              if pos >= history.size
                key = r.read_string
              else
                prev = history[pos]
                key = (size > prev.bytesize ? prev : prev.byteslice(0, size)) + r.read_string
              end
            else
              key = r.read_string
            end
            history.shift if history.size >= KEY_HISTORY
            history << key
          end

          value = "".b
          if r.read_bool
            compressed = false
            if table.user_data_fixed_size
              bits = table.user_data_size_bits
            else
              compressed = r.read_bool if (table.flags & 1) != 0
              bits = table.varint_bit_counts ? r.read_ubit_var * 8 : r.read_bits(17) * 8
            end
            value = r.read_bits_as_bytes(bits)
            value = Snappy.decompress(value) if compressed
          end

          items << [index, key, value]
        end
        items
      end
    end
  end
end

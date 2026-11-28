# frozen_string_literal: true

require "json"

module Demoinfo2
  # The dumpers decode a demo and report what they find to a writer.
  # A writer turns that into output:
  #   TextWriter  - the original demoinfo2 text format
  #   JsonlWriter - one JSON object per line
  #
  # Events:
  #   frame(frame_number, tick, command_name, size, uncompressed_size)
  #   message(msg, size)                    - any decoded protobuf message
  #   game_event(msg, size, descriptor)     - legacy game event + its descriptor
  #   string_table(index, table, entries)   - entries: [{index:, item:, modifier:, player:}]
  #   unknown(text, id:, name:, size:, data:) - a message with no known class
  module Writers
    def self.for(name, out)
      case name.to_s
      when "text" then TextWriter.new(out)
      when "jsonl", "json" then JsonlWriter.new(out)
      else raise ArgumentError, "unknown output format #{name.inspect} (use jsonl or text)"
      end
    end

    class TextWriter
      def initialize(out)
        @out = out
      end

      def frame(frame_number, tick, command_name, size, uncompressed_size)
        emit("==== ##{frame_number}: Tick:#{tick} '#{command_name}' Size:#{size} " \
             "UncompressedSize:#{uncompressed_size} ====\n")
      end

      def message(msg, size)
        emit("---- #{msg.class.descriptor.name} (#{size} bytes) -----------------\n")
        emit(TextFormat.debug_string(msg))
      end

      def game_event(msg, _size, descriptor)
        unless descriptor
          emit(TextFormat.debug_string(msg))
          return
        end

        event_name = msg.has_event_name? ? msg.event_name : ""
        emit("#{descriptor.name} eventid:#{msg.eventid} #{event_name}\n")

        msg.keys.each_with_index do |value, i|
          line = +" #{descriptor.keys[i]&.name}: "
          line << "#{value.val_string} " if value.has_val_string?
          line << format("%f ", value.val_float) if value.has_val_float?
          line << "#{value.val_long} " if value.has_val_long?
          line << "#{value.val_short} " if value.has_val_short?
          line << "#{value.val_byte} " if value.has_val_byte?
          line << "#{value.val_bool ? 1 : 0} " if value.has_val_bool?
          line << "#{Writers.signed64(value.val_uint64)} " if value.has_val_uint64?
          emit(line << "\n")
        end
      end

      def string_table(index, table, entries)
        emit(format("#%d %s flags:0x%x (%d Items) %d bytes\n",
                    index, table.table_name, table.table_flags,
                    table.items.size + table.items_clientside.size, Proto.byte_size(table)))

        entries.each do |e|
          if e[:modifier]
            emit("    ##{e[:index]} #{TextFormat.debug_string(e[:modifier])}")
            next
          end
          if e[:player]
            fields = e[:player].map { |k, v| "#{k}:#{v == true ? 1 : v == false ? 0 : v}" }
            emit("    #{fields.join(" ")}\n")
          end
          emit("    ##{e[:index]} '#{e[:item].str}' (#{e[:item].data.bytesize} bytes)\n")
        end

        table.items_clientside.each_with_index do |item, item_id|
          emit("    #{item_id}. '#{item.str}' (#{item.data.bytesize} bytes)\n")
        end
      end

      def unknown(text, **)
        emit(text)
      end

      def flush = @out.flush

      private

      # Fragments are written separately so strings with different encodings
      # (UTF-8 from protobuf, raw bytes from structs) are never concatenated.
      def emit(str)
        @out.write(str)
      end
    end

    # Every record has the frame it came from:
    #   {"frame":3,"tick":-1,"cmd":"DEM_SignonPacket","msg":"CNETMsg_Tick","size":3,"data":{...}}
    # plus "event"/"eventid" for game events (data maps key names to values),
    # "table" for string tables, and "id"/"name" for unknown messages.
    class JsonlWriter
      def initialize(out)
        @out = out
        @context = {}
      end

      def frame(frame_number, tick, command_name, _size, _uncompressed_size)
        @context = { "frame" => frame_number, "tick" => tick, "cmd" => command_name }
      end

      def message(msg, size)
        write(msg: msg.class.descriptor.name, size: size, data: JsonFormat.to_h(msg))
      end

      def game_event(msg, size, descriptor)
        return message(msg, size) unless descriptor

        data = {}
        msg.keys.each_with_index do |value, i|
          name = descriptor.keys[i]&.name || i.to_s
          data[name] = game_event_value(value)
        end
        record = { msg: msg.class.descriptor.name, size: size, event: descriptor.name, eventid: msg.eventid }
        record[:event_name] = msg.event_name if msg.has_event_name?
        write(**record, data: data)
      end

      def string_table(index, table, entries)
        items = entries.map do |e|
          item = { "index" => e[:index], "str" => JsonFormat.utf8(e[:item].str),
                   "size" => e[:item].data.bytesize }
          if e[:modifier]
            item["modifier"] = JsonFormat.to_h(e[:modifier])
          elsif e[:player]
            item["player"] = e[:player].transform_values { |v| v.is_a?(String) ? JsonFormat.utf8(v) : v }
          end
          item["data"] = Base64.strict_encode64(e[:item].data) unless e[:item].data.empty?
          item
        end
        clientside = table.items_clientside.each_with_index.map do |item, i|
          entry = { "index" => i, "str" => JsonFormat.utf8(item.str), "size" => item.data.bytesize }
          entry["data"] = Base64.strict_encode64(item.data) unless item.data.empty?
          entry
        end

        write(msg: "string_table", size: Proto.byte_size(table), index: index,
              table: JsonFormat.utf8(table.table_name), flags: table.table_flags,
              items: items, items_clientside: clientside)
      end

      def unknown(_text, id:, name:, size:, data:)
        write(msg: nil, id: id, name: name, size: size, data: data && Base64.strict_encode64(data))
      end

      def flush = @out.flush

      private

      def write(**fields)
        @out.write(JSON.generate(@context.merge(fields.transform_keys(&:to_s))) << "\n")
      end

      def game_event_value(value)
        return JsonFormat.utf8(value.val_string) if value.has_val_string?
        return JsonFormat.number(TextFormat.format_float(value.val_float, 6, 9, "f")) if value.has_val_float?
        return value.val_long if value.has_val_long?
        return value.val_short if value.has_val_short?
        return value.val_byte if value.has_val_byte?
        return value.val_bool if value.has_val_bool?
        return value.val_uint64 if value.has_val_uint64?

        nil
      end
    end

    def self.signed64(value)
      value >= 2**63 ? value - 2**64 : value
    end
  end
end

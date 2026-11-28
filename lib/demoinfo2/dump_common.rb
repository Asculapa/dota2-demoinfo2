# frozen_string_literal: true

module Demoinfo2
  # Logic shared by the Source 1 and Source 2 dumpers: the frame loop, string
  # tables and legacy game events. Ported from CDemoFileDump. Output goes
  # through a writer (see writers.rb).
  #
  # Including classes define:
  #   FORMAT               - Demoinfo2::Format
  #   DEMO_MESSAGES        - { demo command => message class }
  #   dump_demo_packet(buf)
  #   user_info(data)      - ordered Hash for a "userinfo" string table entry, or nil
  module DumpCommon
    attr_reader :demofile, :game_event_list, :frame_number, :writer

    def initialize(out: $stdout, format: :text)
      @writer = Writers.for(format, out)
      @demofile = DemoFile.new(self.class::FORMAT)
      @game_event_list = nil
      @frame_number = 0
    end

    def open(filename)
      return true if @demofile.open(filename)

      warn "Couldn't open '#{filename}'"
      false
    end

    def do_dump
      @frame_number = 0
      loop do
        break if @demofile.done?

        command, tick, compressed = @demofile.read_message_type

        case command
        when EDemoCommands::DEM_FullPacket
          result = @demofile.read_message(CDemoFullPacket, compressed)
          if result.ok?
            print_demo_header(command, tick, result)
            dump_demo_string_table(result.msg.string_table || CDemoStringTables.new)
            dump_demo_packet(result.msg.packet&.data || "".b)
          end
        when EDemoCommands::DEM_Packet, EDemoCommands::DEM_SignonPacket
          result = @demofile.read_message(CDemoPacket, compressed)
          if result.ok?
            print_demo_header(command, tick, result)
            dump_demo_packet(result.msg.data)
          end
        when EDemoCommands::DEM_StringTables
          result = @demofile.read_message(CDemoStringTables, compressed)
          if result.ok?
            print_demo_header(command, tick, result)
            dump_demo_string_table(result.msg)
          end
        else
          klass = self.class::DEMO_MESSAGES[command]
          fatal_error("Shouldn't ever get this demo command?!? #{command}\n") unless klass

          result = @demofile.read_message(klass, compressed)
          if result.ok?
            print_demo_header(command, tick, result)
            @writer.message(result.msg, result.size)
          end
        end

        @frame_number += 1
      end
      @writer.flush
    end

    # A game event, with its descriptor from the last game event list (nil if unknown).
    def print_game_event(msg, size)
      descriptor = @game_event_list&.descriptors&.find { |d| d.eventid == msg.eventid }
      @writer.game_event(msg, size, descriptor)
    end

    def dump_demo_string_table(string_tables)
      string_tables.tables.each_with_index do |table, i|
        active_modifiers = table.table_name == "ActiveModifiers"
        user_info = table.table_name == "userinfo"

        entries = table.items.each_with_index.map do |item, item_id|
          entry = { index: item_id, item: item, modifier: nil, player: nil }
          if active_modifiers
            entry[:modifier] = Proto.parse(CDOTAModifierBuffTableEntry, item.data)
          elsif user_info
            entry[:player] = user_info(item.data)
          end
          entry
        end

        @writer.string_table(i, table, entries)
      end
      true
    end

    def print_demo_header(command, tick, result)
      name = Proto.enum_name(EDemoCommands, command) || ""
      @writer.frame(@frame_number, tick, name, result.size, result.uncompressed_size)
    end

    private

    def fatal_error(message)
      @writer.flush
      $stderr.write("\nERROR: #{message}\n")
      exit(-1)
    end
  end
end

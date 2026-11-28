# frozen_string_literal: true

require_relative "entities"

module Demoinfo2
  module Source2
    # Streams a Source 2 replay through the entity system, decoding only the
    # messages that affect entity state. Requires the Source 2 protos.
    #
    #   Replay.new(path).run do |event, *args|
    #     # :entity, entity, op, tick  - entity created/updated/left/deleted
    #     # :tick, tick                - end of a demo packet
    #     # :file_info, CDemoFileInfo  - end of the replay
    #   end
    class Replay
      SVC = ->(name) { SVC_Messages.resolve(name) }
      SERVER_INFO = SVC.(:svc_ServerInfo)
      CREATE_STRING_TABLE = SVC.(:svc_CreateStringTable)
      UPDATE_STRING_TABLE = SVC.(:svc_UpdateStringTable)
      PACKET_ENTITIES = SVC.(:svc_PacketEntities)
      NET_TICK = NET_Messages.resolve(:net_Tick)

      # manta's processing order within one packet: string tables first,
      # entities after everything else at the same tick.
      PRIORITY = { NET_TICK => -10, CREATE_STRING_TABLE => -10, UPDATE_STRING_TABLE => -10,
                   PACKET_ENTITIES => 5 }.freeze

      # +tick+ is the demo frame tick (0 when recording started); +server_tick+
      # is the game server's tick from net_Tick, which game-rule times such as
      # m_flGameStartTime are based on (server time = server_tick / 30).
      attr_reader :entities, :tick, :server_tick

      def initialize(path)
        @path = path
        @entities = Entities.new
        @tick = 0
      end

      def run(&block)
        demo = DemoFile.new(SOURCE2)
        raise ArgumentError, "not a Source 2 demo: #{@path}" unless demo.open(@path)

        until demo.done?
          command, tick, compressed = demo.read_message_type
          @tick = tick
          case command
          when EDemoCommands::DEM_SendTables
            msg = demo.read_message(CDemoSendTables, compressed).msg and @entities.send_tables(msg)
          when EDemoCommands::DEM_ClassInfo
            msg = demo.read_message(CDemoClassInfo, compressed).msg and @entities.class_info(msg)
          when EDemoCommands::DEM_Packet, EDemoCommands::DEM_SignonPacket
            msg = demo.read_message(CDemoPacket, compressed).msg and packet(msg.data, &block)
          when EDemoCommands::DEM_FullPacket
            msg = demo.read_message(CDemoFullPacket, compressed).msg
            packet(msg.packet.data, &block) if msg&.packet
          when EDemoCommands::DEM_FileInfo
            msg = demo.read_message(CDemoFileInfo, compressed).msg and block&.call(:file_info, msg)
          when DEM_ERROR
            break
          else
            demo.read_message(nil, compressed)
          end
        end
      end

      private

      def packet(data, &block)
        r = BitReader.new(data)
        messages = []
        while r.bits_left >= 8
          cmd = r.read_ubit_var
          size = r.read_var_uint32
          payload = r.read_bytes(size)
          messages << [PRIORITY.fetch(cmd, 0), messages.size, cmd, payload] if wanted?(cmd)
        end

        messages.sort!.each { |_, _, cmd, payload| dispatch(cmd, payload, &block) }
        block&.call(:tick, @tick)
      end

      def wanted?(cmd)
        cmd == PACKET_ENTITIES || cmd == CREATE_STRING_TABLE || cmd == UPDATE_STRING_TABLE ||
          cmd == SERVER_INFO || cmd == NET_TICK
      end

      def dispatch(cmd, payload, &block)
        case cmd
        when NET_TICK then @server_tick = CNETMsg_Tick.decode(payload).tick
        when SERVER_INFO then @entities.server_info(CSVCMsg_ServerInfo.decode(payload))
        when CREATE_STRING_TABLE then @entities.create_string_table(CSVCMsg_CreateStringTable.decode(payload))
        when UPDATE_STRING_TABLE then @entities.update_string_table(CSVCMsg_UpdateStringTable.decode(payload))
        when PACKET_ENTITIES
          @entities.packet_entities(CSVCMsg_PacketEntities.decode(payload)) do |entity, op|
            block&.call(:entity, entity, op, @tick)
          end
        end
      end
    end
  end
end

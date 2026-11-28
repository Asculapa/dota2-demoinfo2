# frozen_string_literal: true

require_relative "bit_reader"

module Demoinfo2
  module Source2
    # Dumper for Source 2 ("PBDEMS2") demos. Same output layout as the
    # Source 1 tool. The differences are in how packets are framed and in the
    # message IDs.
    class Dump
      include DumpCommon

      FORMAT = SOURCE2

      # DEM_X -> CDemoX (DEM_SignonPacket is handled with DEM_Packet).
      DEMO_MESSAGES = EDemoCommands.constants.filter_map do |name|
        klass = Proto.lookup("CDemo#{name.to_s.delete_prefix("DEM_")}")
        [EDemoCommands.const_get(name), klass] if klass
      end.to_h.freeze

      # Message-ID enums found in packets, with the class naming patterns
      # Valve uses for each (tried in order).
      ID_ENUMS = {
        "NET_Messages" => ["net_", %w[CNETMsg_%s]],
        "SVC_Messages" => ["svc_", %w[CSVCMsg_%s]],
        "Bidirectional_Messages" => ["bi_", %w[CBidirMsg_%s]],
        "EBaseUserMessages" => ["UM_", %w[CUserMessage%s CUserMessage_%s CUserMsg_%s]],
        "EBaseEntityMessages" => ["EM_", %w[CEntityMessage%s]],
        "EBaseGameEvents" => ["GE_", %w[CMsg%s]],
        "ETEProtobufIds" => ["TE_", %w[CMsgTE%s CMsgTE_%s]],
        "EDotaUserMessages" => ["DOTA_UM_", %w[CDOTAUserMsg_%s CDOTAUserMessage_%s]]
      }.freeze

      # IDs whose class name doesn't follow the pattern of their enum.
      IRREGULAR = {
        "svc_UserCmds" => "CSVCMsg_UserCommands",
        "UM_UtilActionResponse" => "CUserMessage_UtilMsg_Response",
        "UM_DllStatusResponse" => "CUserMessage_DllStatus",
        "UM_InventoryResponse" => "CUserMessage_Inventory_Response",
        "UM_DiagnosticResponse" => "CUserMessage_Diagnostic_Response",
        "DOTA_UM_ParticleManager" => "CUserMsg_ParticleManager",
        "DOTA_UM_CombatLogDataHLTV" => "CMsgDOTACombatLogEntry",
        "DOTA_UM_CombatLogBulkData" => "CDOTAUserMsg_CombatLogBulkData",
        "DOTA_UM_StatsHeroDetails" => "CDOTAUserMsg_StatsHeroMinuteDetails",
        "DOTA_UM_MatchDetails" => "CDOTAUserMsg_StatsMatchDetails"
      }.freeze

      # { id => [enum value name, message class or nil] }
      PACKET_MESSAGES = ID_ENUMS.each_with_object({}) do |(enum_name, (prefix, patterns)), table|
        enum = Google::Protobuf::DescriptorPool.generated_pool.lookup(enum_name)
        next unless enum

        enum.each do |name, id|
          name = name.to_s
          suffix = name.delete_prefix(prefix)
          suffix = suffix.delete_suffix("Id") if enum_name == "ETEProtobufIds"
          candidates = [IRREGULAR[name], *patterns.map { |p| format(p, suffix) }].compact
          table[id] ||= [name, candidates.lazy.filter_map { |c| Proto.lookup(c) }.first]
        end
      end.freeze

      GE_GAME_EVENT_LIST = EBaseGameEvents.resolve(:GE_Source1LegacyGameEventList)
      GE_GAME_EVENT = EBaseGameEvents.resolve(:GE_Source1LegacyGameEvent)

      # Each message: UBitVar cmd, bit-varint size, payload (not byte-aligned).
      def dump_demo_packet(buf)
        reader = BitReader.new(buf)
        while reader.bits_left >= 8
          cmd = reader.read_ubit_var
          size = reader.read_var_uint32
          name, klass = PACKET_MESSAGES[cmd]

          if size * 8 > reader.bits_left
            fatal_error("buf.ReadBytes() failed. Cmd:#{cmd} '#{name || "NETMSG_???"}' \n")
          end
          data = reader.read_bytes(size)

          if klass.nil?
            @writer.unknown("WARNING. DumpDemoPacket(): Unknown netmessage #{cmd} '#{name}' (#{size} bytes).\n",
                            id: cmd, name: name, size: size, data: data)
          elsif (msg = Proto.parse(klass, data))
            if cmd == GE_GAME_EVENT
              print_game_event(msg, size)
            else
              @game_event_list = msg if cmd == GE_GAME_EVENT_LIST
              @writer.message(msg, size)
            end
          end
        end
      rescue BitReader::Error => e
        fatal_error("packet read failed: #{e.message}\n")
      end

      # Source 2 stores player info as a CMsgPlayerInfo protobuf.
      def user_info(data)
        info = Proto.parse(CMsgPlayerInfo, data)
        return nil unless info

        { "xuid" => info.xuid, "name" => info.name, "userID" => info.userid,
          "steamid" => info.steamid, "fakeplayer" => info.fakeplayer, "ishltv" => info.ishltv }
      end
    end
  end
end

# frozen_string_literal: true

module Demoinfo2
  module Source1
    # Mirrors `struct player_info_s` (x86-64 layout, 144 bytes) stored in the
    # "userinfo" string table.
    module PlayerInfo
      SIZE = 144
      # xuid, name[32], userID, guid[33], pad, friendsID, friendsName[32],
      # fakeplayer, ishltv, pad, customFiles[4], filesDownloaded, pad
      LAYOUT = "q< Z32 l< Z33 x3 l< Z32 C C x2 L<4 C x7"
      FIELDS = %i[xuid name user_id guid friends_id friends_name fakeplayer ishltv
                  cf0 cf1 cf2 cf3 files_downloaded].freeze

      def self.unpack(data)
        FIELDS.zip(data.unpack(LAYOUT)).to_h
      end
    end

    # Dumper for Source 1 ("PBUFDEM") demos; a port of CDemoFileDump.
    class Dump
      include DumpCommon

      FORMAT = SOURCE1

      def self.message_table(names, enum, enum_prefix, class_prefix)
        names.to_h do |name|
          [enum.resolve(:"#{enum_prefix}#{name}"), Object.const_get("#{class_prefix}#{name}")]
        end.freeze
      end

      # Same handled sets as the C++ switch statements (commented-out entries in
      # the original are left out here too).
      DEMO_MESSAGES = message_table(
        %w[FileHeader FileInfo Stop SyncTick ConsoleCmd SendTables ClassInfo StringTables
           UserCmd CustomDataCallbacks CustomData],
        EDemoCommands, "DEM_", "CDemo"
      )

      NET_MESSAGES = message_table(
        %w[NOP Disconnect File SplitScreenUser Tick StringCmd SetConVar SignonState],
        NET_Messages, "net_", "CNETMsg_"
      ).merge(message_table(
        %w[ServerInfo SendTable ClassInfo SetPause CreateStringTable UpdateStringTable
           VoiceInit VoiceData Print Sounds SetView FixAngle CrosshairAngle BSPDecal
           SplitScreen UserMessage GameEvent PacketEntities TempEntities Prefetch Menu
           GameEventList GetCvarValue],
        SVC_Messages, "svc_", "CSVCMsg_"
      )).freeze

      USER_MESSAGES = message_table(
        %w[AchievementEvent CloseCaption CurrentTimescale DesiredTimescale Fade GameTitle
           Geiger HintText HudMsg HudText KeyHintText MessageText RequestState ResetHUD
           Rumble SayText SayText2 SayTextChannel Shake ShakeDir StatsCrawlMsg
           StatsSkipState TextMsg Tilt Train VGUIMenu VoiceMask VoiceSubtitle SendAudio],
        EBaseUserMessages, "UM_", "CUserMsg_"
      ).merge(message_table(
        %w[AIDebugLine ChatEvent CombatHeroPositions CombatLogData CombatLogShowDeath
           CreateLinearProjectile DestroyLinearProjectile DodgeTrackingProjectiles
           GlobalLightColor GlobalLightDirection InvalidCommand LocationPing MapLine
           MiniKillCamInfo MinimapDebugPoint MinimapEvent NevermoreRequiem OverheadEvent
           SetNextAutobuyItem SharedCooldown SpectatorPlayerClick TutorialTipInfo UnitEvent
           ParticleManager BotChat HudError ItemPurchased Ping],
        EDotaUserMessages, "DOTA_UM_", "CDOTAUserMsg_"
      )).freeze

      # Lowercase enum values (svc_*) cannot be Ruby constants; resolve them once.
      SVC_USER_MESSAGE = SVC_Messages.resolve(:svc_UserMessage)
      SVC_GAME_EVENT = SVC_Messages.resolve(:svc_GameEvent)
      SVC_GAME_EVENT_LIST = SVC_Messages.resolve(:svc_GameEventList)

      # Net messages are byte-aligned: varint cmd, varint size, payload.
      def dump_demo_packet(buf)
        index = 0
        while index < buf.bytesize
          cmd, index = Demoinfo2.read_var_int32(buf, index)
          cmd = Demoinfo2.to_int32(cmd)
          size, index = Demoinfo2.read_var_int32(buf, index)

          if index + size > buf.bytesize
            fatal_error("buf.ReadBytes() failed. Cmd:#{cmd} '#{net_msg_name(cmd)}' \n")
          end

          data = buf.byteslice(index, size)
          if cmd == SVC_USER_MESSAGE
            dump_user_message(data)
          elsif cmd == SVC_GAME_EVENT
            (msg = Proto.parse(CSVCMsg_GameEvent, data)) && print_game_event(msg, size)
          elsif (klass = NET_MESSAGES[cmd])
            if (msg = Proto.parse(klass, data))
              @game_event_list = msg if cmd == SVC_GAME_EVENT_LIST
              @writer.message(msg, size)
            end
          else
            @writer.unknown("WARNING. DumpUserMessage(): Unknown netmessage #{cmd}.\n",
                            id: cmd, name: net_msg_name(cmd), size: size, data: data)
          end

          index += size
        end
      end

      def dump_user_message(data)
        user_message = Proto.parse(CSVCMsg_UserMessage, data)
        return unless user_message

        cmd = user_message.msg_type
        klass = USER_MESSAGES[cmd]
        um_data = user_message.msg_data
        unless klass
          @writer.unknown("WARNING. DumpUserMessage(): Unknown user message #{cmd}.\n",
                          id: cmd, name: "user_message", size: um_data.bytesize, data: um_data)
          return
        end

        msg = Proto.parse(klass, um_data)
        @writer.message(msg, um_data.bytesize) if msg
      end

      def user_info(data)
        return nil unless data.bytesize == PlayerInfo::SIZE

        info = PlayerInfo.unpack(data)
        { "xuid" => info[:xuid], "name" => info[:name], "userID" => info[:user_id],
          "guid" => info[:guid], "friendsID" => info[:friends_id],
          "friendsName" => info[:friends_name], "fakeplayer" => info[:fakeplayer],
          "ishltv" => info[:ishltv], "filesDownloaded" => info[:files_downloaded] }
      end

      private

      def net_msg_name(cmd)
        Proto.enum_name(NET_Messages, cmd) || Proto.enum_name(SVC_Messages, cmd) || "NETMSG_???"
      end
    end
  end
end

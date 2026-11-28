# frozen_string_literal: true

require_relative "replay"

module Demoinfo2
  module Source2
    # Samples hero positions from a Source 2 replay: who, when, where.
    #
    #   HeroTracker.new(path, interval: 30).each_sample { |row| ... }
    #
    # Each row is a Hash:
    #   tick, time (game clock in seconds, negative before the horn),
    #   hero (npc name), player, steamid, player_slot, team (radiant/dire),
    #   x, y, z (world units), alive, health, max_health, mana, max_mana, level,
    #   kills, deaths, assists, last_hits, denies, net_worth, gold,
    #   earned_gold, earned_xp, hero_damage, tower_damage
    #
    # Only real heroes are included: no illusions, and no summons that use a
    # hero class (Beastmaster's boar).
    class HeroTracker
      HERO_PREFIX = "CDOTA_Unit_Hero_"
      CELL_SIZE = 128     # world units per CBodyComponent cell
      MAP_OFFSET = 16_384 # cells start at the map's corner
      NO_HANDLE = 0xFFFFFF
      TICKS_PER_SECOND = 30.0
      TEAMS = { 2 => "radiant", 3 => "dire" }.freeze
      LIFE_ALIVE = 0

      # After each_sample: { match_id:, winner: "radiant"/"dire" } from the
      # replay's file info (empty if the replay has none).
      attr_reader :match_info

      # After each_sample: fixed map objects ({ kind:, team:, x:, y: }) seen at
      # the horn: towers, barracks, ancients, fountains, neutral camps,
      # wisdom shrines, lotus pools, watchers, Roshan's pit.
      attr_reader :landmarks

      LANDMARK_KINDS = {
        "CDOTA_BaseNPC_Tower" => "tower", "CDOTA_BaseNPC_Barracks" => "barracks",
        "CDOTA_BaseNPC_Fort" => "ancient", "CDOTA_Unit_Fountain" => "fountain",
        "CDOTA_NeutralSpawner" => "camp", "CDOTA_BaseNPC_XP_Fountain" => "wisdom_shrine",
        "CDOTA_BaseNPC_LotusPool" => "lotus_pool", "CDOTA_BaseNPC_Watch_Tower" => "watcher",
        "CDOTA_RoshanSpawner" => "roshan"
      }.freeze

      # +min_time+: only keep samples from this game time (seconds) on; the
      # replay is still decoded from the start, since entity state builds up.
      def initialize(path, interval: 30, min_time: nil)
        @path = path
        @interval = interval
        @min_time = min_time
        @match_info = {}
        @landmarks = []
      end

      # Yields one row per hero every +interval+ ticks (only while the hero
      # exists). Hero names come from the replay's file info at the end, so
      # rows are collected first and yielded once the replay is read.
      def each_sample(&block)
        rows = []
        next_sample = nil
        file_info = nil
        replay = Replay.new(@path)

        replay.run do |event, *args|
          case event
          when :tick
            tick = args[0]
            next if tick.negative?

            next_sample ||= tick
            next if tick < next_sample

            next_sample = tick + @interval
            sample(replay.entities, tick, replay.server_tick || tick, rows)
            record_landmarks(replay.entities) if @landmarks.empty? && rows.last && rows.last[:time].to_f >= 0
          when :file_info
            file_info = args[0]
          end
        end

        rows.reject! { |r| r[:time].nil? || r[:time] < @min_time } if @min_time
        dota = file_info&.game_info&.dota
        @match_info = dota ? { match_id: dota.match_id, winner: TEAMS[dota.game_winner] }.compact : {}
        names = hero_names(file_info)
        rows.each do |row|
          row[:hero] = names[row[:steamid]] || row[:hero]
          block.call(row)
        end
      end

      private

      def sample(entities, tick, server_tick, rows)
        all = entities.entities.values
        rules = all.find { |e| e.name == "CDOTAGamerulesProxy" }
        resource = all.find { |e| e.name == "CDOTA_PlayerResource" }
        return unless resource

        team_data = team_data_by_steamid(all)
        players = player_slots(resource)
        time = game_time(rules, server_tick)

        all.each do |hero|
          next unless hero.name.start_with?(HERO_PREFIX)
          next unless hero["m_hReplicatingOtherHeroModel"] == NO_HANDLE # illusion or summon

          slot = players[hero.index] or next
          row = row(hero, slot, resource, tick, time)
          row.merge!(stats(resource, slot, team_data[row[:steamid]]))
          rows << row
        end
      end

      # { hero entity index => player slot }, from each player's selected hero.
      def player_slots(resource)
        slots = {}
        24.times do |slot|
          handle = resource[format("m_vecPlayerTeamData.%04d.m_hSelectedHero", slot)]
          break if handle.nil?

          slots[handle & 0x3FFF] = slot unless handle == NO_HANDLE
        end
        slots
      end

      def row(hero, slot, resource, tick, time)
        data = format("m_vecPlayerData.%04d.", slot)
        {
          tick: tick,
          time: time,
          hero: hero.name.delete_prefix(HERO_PREFIX),
          player: resource["#{data}m_iszPlayerName"],
          steamid: resource["#{data}m_iPlayerSteamID"],
          player_slot: slot,
          team: TEAMS.fetch(hero["m_iTeamNum"], hero["m_iTeamNum"]),
          x: coord(hero["CBodyComponent.m_cellX"], hero["CBodyComponent.m_vecX"]),
          y: coord(hero["CBodyComponent.m_cellY"], hero["CBodyComponent.m_vecY"]),
          z: coord(hero["CBodyComponent.m_cellZ"], hero["CBodyComponent.m_vecZ"]),
          alive: hero["m_lifeState"] == LIFE_ALIVE,
          health: hero["m_iHealth"],
          max_health: hero["m_iMaxHealth"],
          mana: hero["m_flMana"]&.round,
          max_mana: hero["m_flMaxMana"]&.round,
          level: hero["m_iCurrentLevel"]
        }
      end

      def record_landmarks(entities)
        @landmarks = entities.entities.values.filter_map do |e|
          kind = LANDMARK_KINDS[e.name] or next
          x = coord(e["CBodyComponent.m_cellX"], e["CBodyComponent.m_vecX"]) or next
          y = coord(e["CBodyComponent.m_cellY"], e["CBodyComponent.m_vecY"]) or next
          { kind: kind, team: TEAMS.fetch(e["m_iTeamNum"], "neutral"), x: x.round, y: y.round }
        end
      end

      TEAM_DATA_CLASSES = %w[CDOTA_DataRadiant CDOTA_DataDire].freeze

      # { steamid => [team data entity, "m_vecDataTeam.%04d."] } for every player.
      def team_data_by_steamid(all)
        all.select { |e| TEAM_DATA_CLASSES.include?(e.name) }.each_with_object({}) do |entity, out|
          10.times do |i|
            prefix = format("m_vecDataTeam.%04d.", i)
            steamid = entity["#{prefix}m_iPlayerSteamID"] or break
            out[steamid] = [entity, prefix]
          end
        end
      end

      # Scoreboard numbers: K/D/A from the player resource; farm, gold and
      # damage from the team data entities.
      def stats(resource, slot, team_data)
        team = format("m_vecPlayerTeamData.%04d.", slot)
        out = {
          kills: resource["#{team}m_iKills"],
          deaths: resource["#{team}m_iDeaths"],
          assists: resource["#{team}m_iAssists"]
        }
        return out unless team_data

        data, prefix = team_data
        reliable = data["#{prefix}m_iReliableGold"]
        unreliable = data["#{prefix}m_iUnreliableGold"]
        out.merge(
          last_hits: data["#{prefix}m_iLastHitCount"],
          denies: data["#{prefix}m_iDenyCount"],
          net_worth: data["#{prefix}m_iNetWorth"],
          gold: reliable && unreliable ? reliable + unreliable : nil,
          earned_gold: data["#{prefix}m_iTotalEarnedGold"],
          earned_xp: data["#{prefix}m_iTotalEarnedXP"],
          hero_damage: data["#{prefix}m_flHeroDamage"]&.round,
          tower_damage: data["#{prefix}m_flTowerDamage"]&.round
        )
      end

      def coord(cell, offset)
        return nil unless cell && offset

        ((cell * CELL_SIZE) + offset - MAP_OFFSET).round(1)
      end

      # Seconds on the in-game clock: 0 at the horn, negative before it,
      # excluding pauses. Game-rule times are server time (server tick / 30),
      # not demo ticks: a replay starts recording mid-way (here at server tick
      # 750), so the demo tick would put the clock 25 s behind.
      def game_time(rules, server_tick)
        return nil unless rules

        start = rules["m_pGameRules.m_flGameStartTime"].to_f
        if start.zero?
          pregame = rules["m_pGameRules.m_flPreGameStartTime"].to_f
          return nil if pregame.zero?

          start = pregame + 90 # pregame lasts 90 s
        end
        paused = rules["m_pGameRules.m_nTotalPausedTicks"].to_i
        (((server_tick - paused) / TICKS_PER_SECOND) - start).round(2)
      end

      # { steamid => "npc_dota_hero_..." } from CDemoFileInfo.
      def hero_names(file_info)
        players = file_info&.game_info&.dota&.player_info || []
        players.to_h { |p| [p.steamid, p.hero_name] }
      end
    end
  end
end

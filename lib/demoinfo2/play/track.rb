# frozen_string_literal: true

require "json"
require "csv"

module Demoinfo2
  module Play
    # Hero position samples for playback: loads the output of hero-positions
    # (or a replay directly) and answers "where was everyone at time t".
    class Track
      Hero = Struct.new(:key, :slot, :hero, :name, :short, :player, :team, :steamid, keyword_init: true)
      STAT_KEYS = %i[kills deaths assists last_hits denies net_worth gold earned_gold earned_xp hero_damage
                     tower_damage].freeze
      # +stats+: Hash of STAT_KEYS (scoreboard numbers at that moment).
      State = Struct.new(:x, :y, :alive, :health, :max_health, :mana, :max_mana, :level, :stats)

      # Internal hero names whose display name isn't just the words capitalised.
      DISPLAY_NAMES = {
        "abyssal_underlord" => "Underlord", "antimage" => "Anti-Mage", "centaur" => "Centaur Warrunner",
        "doom_bringer" => "Doom", "furion" => "Nature's Prophet", "life_stealer" => "Lifestealer",
        "magnataur" => "Magnus", "necrolyte" => "Necrophos", "nevermore" => "Shadow Fiend",
        "obsidian_destroyer" => "Outworld Destroyer", "queenofpain" => "Queen of Pain",
        "rattletrap" => "Clockwerk", "shredder" => "Timbersaw", "skeleton_king" => "Wraith King",
        "treant" => "Treant Protector", "vengefulspirit" => "Vengeful Spirit", "windrunner" => "Windranger",
        "wisp" => "Io", "zuus" => "Zeus", "keeper_of_the_light" => "Keeper of the Light"
      }.freeze

      # +meta+: { "match_id" => ..., "winner" => "radiant"/"dire" } when known.
      attr_reader :heroes, :times, :ticks, :grid, :grid_size, :meta

      # +rows+: Hashes with string or symbol keys as written by hero-positions.
      # A row with a "meta" key carries match info instead of a sample.
      def initialize(rows, meta: {})
        rows = rows.map { |r| r.transform_keys(&:to_s) }
        @meta = meta.transform_keys(&:to_s)
        rows.each { |r| @meta = r["meta"].transform_keys(&:to_s).merge(@meta) if r["meta"] }
        rows = rows.reject { |r| r["meta"] || r["time"].nil? }
        raise ArgumentError, "no samples with a game time" if rows.empty?

        build_heroes(rows)
        build_frames(rows)
        build_grid(rows)
      end

      def self.load(path, cache: true, interval: 15)
        # replay files are usually named <match_id>_<salt>.dem
        guess = File.basename(path)[/\A(\d{6,})/, 1]&.to_i
        meta = guess ? { "match_id" => guess } : {}
        case File.extname(path).downcase
        when ".csv" then new(read_csv(path), meta: meta)
        when ".jsonl", ".json" then new(File.foreach(path).map { JSON.parse(_1) }, meta: meta)
        when ".dem" then new(from_replay(path, cache: cache, interval: interval))
        else raise ArgumentError, "#{path}: expected a .dem replay or hero-positions .csv/.jsonl"
        end
      end

      def self.read_csv(path)
        CSV.foreach(path, headers: true).map do |r|
          h = r.to_h
          (%w[tick player_slot health max_health mana max_mana level] + STAT_KEYS.map(&:to_s)).each do |k|
            h[k] = h[k]&.to_i
          end
          %w[time x y z].each { |k| h[k] = h[k]&.to_f }
          h["steamid"] = h["steamid"]&.to_i
          h["alive"] = h["alive"] == "true"
          h
        end
      end

      # Bump when the sample format or values change, so old caches are ignored.
      CACHE_VERSION = 4

      # Decodes the replay (about a minute) and caches the samples next to it
      # as <replay>.positions-v<N>.jsonl.
      def self.from_replay(path, cache:, interval:)
        cache_path = "#{path}.positions-v#{CACHE_VERSION}.jsonl"
        if cache && File.exist?(cache_path) && File.mtime(cache_path) >= File.mtime(path)
          return File.foreach(cache_path).map { JSON.parse(_1) }
        end

        unless Demoinfo2.detect_format(path) == Demoinfo2::SOURCE2
          raise ArgumentError, "#{path}: not a Source 2 replay"
        end

        Demoinfo2.load_format(Demoinfo2::SOURCE2)
        require_relative "../source2/hero_tracker"
        warn "Decoding #{File.basename(path)} (about a minute)..."
        tracker = Source2::HeroTracker.new(path, interval: interval)
        rows = [{ meta: tracker.match_info }]
        tracker.each_sample { rows << _1 }
        rows[0] = { meta: tracker.match_info } # known once the replay is read
        if cache
          File.write(cache_path, rows.map { JSON.generate(_1) << "\n" }.join)
          warn "Cached positions in #{cache_path}"
        end
        rows.map { |r| r.transform_keys(&:to_s) }
      end

      def self.display_name(npc)
        base = npc.to_s.delete_prefix("npc_dota_hero_")
        DISPLAY_NAMES[base] || base.split("_").map(&:capitalize).join(" ")
      end

      def self.short_name(display)
        words = display.split(/[\s-]+/)
        words.size > 1 ? words.map { _1[0] }.join.upcase : display[0, 4]
      end

      def start_time = @times.first
      def end_time = @times.last

      # Frame index at or before time t.
      def frame_at(t)
        i = @times.bsearch_index { |x| x > t } || @times.size
        (i - 1).clamp(0, @times.size - 1)
      end

      def tick_at(t) = @ticks[frame_at(t)]

      # { hero key => State } at time t, interpolating positions between samples
      # (no interpolation across a death or respawn).
      def states_at(t)
        i = frame_at(t)
        j = [i + 1, @times.size - 1].min
        span = @times[j] - @times[i]
        f = span.positive? ? ((t - @times[i]) / span).clamp(0.0, 1.0) : 0.0

        @heroes.each_with_object({}) do |hero, out|
          a = @frames[hero.key][i]
          next unless a

          b = @frames[hero.key][j]
          out[hero.key] = if b && a.alive == b.alive && f.positive?
                            State.new(a.x + ((b.x - a.x) * f), a.y + ((b.y - a.y) * f), a.alive, a.health,
                                      a.max_health, a.mana, a.max_mana, a.level, a.stats)
                          else
                            a
                          end
        end
      end

      # Positions of one hero over the +seconds+ before t (alive samples only).
      def trail(key, t, seconds)
        last = frame_at(t)
        first = frame_at(t - seconds)
        (first..last).filter_map do |i|
          s = @frames[key][i]
          [s.x, s.y] if s&.alive
        end
      end

      private

      def build_heroes(rows)
        seen = {}
        rows.each do |r|
          key = r["steamid"] || r["player_slot"]
          next if seen.key?(key)

          display = self.class.display_name(r["hero"])
          seen[key] = Hero.new(key: key, slot: r["player_slot"].to_i, hero: r["hero"], name: display,
                               short: self.class.short_name(display), player: r["player"].to_s,
                               team: r["team"].to_s, steamid: r["steamid"])
        end
        @heroes = seen.values.sort_by(&:slot)
      end

      def build_frames(rows)
        by_tick = rows.group_by { _1["tick"] }.sort_by(&:first)
        @ticks = by_tick.map(&:first)
        @times = by_tick.map { |_, rs| rs.first["time"].to_f }
        @frames = @heroes.to_h { |h| [h.key, Array.new(@ticks.size)] }
        by_tick.each_with_index do |(_, rs), i|
          rs.each do |r|
            key = r["steamid"] || r["player_slot"]
            next unless r["x"] && r["y"]

            stats = STAT_KEYS.to_h { |k| [k, r[k.to_s]] }
            @frames[key][i] = State.new(r["x"].to_f, r["y"].to_f, r["alive"], r["health"],
                                        r["max_health"], r["mana"], r["max_mana"], r["level"], stats)
          end
        end
      end

      GRID_CELLS = 64
      MAP_MIN = -8400.0
      MAP_MAX = 8400.0

      # Visit counts per map cell, for drawing where heroes walked.
      def build_grid(rows)
        @grid_size = GRID_CELLS
        @grid = Hash.new(0)
        rows.each do |r|
          next unless r["alive"] && r["x"] && r["y"]

          cx = (((r["x"] - MAP_MIN) / (MAP_MAX - MAP_MIN)) * GRID_CELLS).floor.clamp(0, GRID_CELLS - 1)
          cy = (((r["y"] - MAP_MIN) / (MAP_MAX - MAP_MIN)) * GRID_CELLS).floor.clamp(0, GRID_CELLS - 1)
          @grid[[cx, cy]] += 1
        end
      end
    end
  end
end

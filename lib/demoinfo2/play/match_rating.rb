# frozen_string_literal: true

require "json"

module Demoinfo2
  module Play
    # Looks a match up in an OpenDota-style JSONL file (one match per line, as
    # written by ../run.rb: match_id, avg_rank_tier, num_rank_tier,
    # radiant_win, duration, game_mode, lobby_type...).
    module MatchRating
      MEDALS = %w[Uncalibrated Herald Guardian Crusader Archon Legend Ancient Divine Immortal].freeze
      # Medal colours, roughly as in the client.
      MEDAL_COLORS = {
        "Herald" => [0.55, 0.50, 0.40], "Guardian" => [0.55, 0.62, 0.55], "Crusader" => [0.45, 0.70, 0.65],
        "Archon" => [0.45, 0.62, 0.85], "Legend" => [0.75, 0.70, 0.35], "Ancient" => [0.60, 0.80, 0.55],
        "Divine" => [0.75, 0.60, 0.95], "Immortal" => [0.95, 0.75, 0.30]
      }.freeze
      GAME_MODES = { 1 => "All Pick", 2 => "Captains Mode", 3 => "Random Draft", 4 => "Single Draft",
                     5 => "All Random", 16 => "Captains Draft", 18 => "Ability Draft", 22 => "All Pick",
                     23 => "Turbo" }.freeze
      LOBBY_TYPES = { 0 => "Unranked", 7 => "Ranked" }.freeze
      FILE_NAME = "ta_matches.jsonl"

      module_function

      # Finds the match in +file+, or in ta_matches.jsonl next to +near+, one
      # directory up, or in the current directory. Returns the row Hash or nil.
      def find(match_id, file: nil, near: nil)
        return nil unless match_id

        candidates = file ? [file] : search_paths(near)
        candidates.each do |path|
          next unless File.file?(path)

          File.foreach(path) do |line|
            next unless line.include?(match_id.to_s)

            row = JSON.parse(line)
            return row if row["match_id"].to_i == match_id.to_i
          rescue JSON::ParserError
            next
          end
        end
        nil
      end

      def search_paths(near)
        dirs = []
        if near
          dir = File.dirname(File.expand_path(near))
          dirs << dir << File.dirname(dir)
        end
        dirs << Dir.pwd << File.dirname(Dir.pwd)
        dirs.uniq.map { File.join(_1, FILE_NAME) }
      end

      # 75 -> "Divine 5"; 80 -> "Immortal".
      def medal(rank_tier)
        return nil unless rank_tier

        tier = rank_tier.to_i
        name = MEDALS[tier / 10] || "Unknown"
        stars = tier % 10
        stars.positive? && name != "Immortal" ? "#{name} #{stars}" : name
      end

      def medal_color(rank_tier)
        MEDAL_COLORS[MEDALS[rank_tier.to_i / 10]]
      end

      # Summary line for the viewer's banner.
      def summary(row, meta)
        parts = []
        match_id = row&.dig("match_id") || meta["match_id"]
        parts << "Match #{match_id}" if match_id
        if row
          mode = [LOBBY_TYPES[row["lobby_type"]], GAME_MODES[row["game_mode"]]].compact.join(" ")
          parts << mode unless mode.empty?
          parts << "#{row["duration"] / 60}:#{format("%02d", row["duration"] % 60)}" if row["duration"]
        end
        winner = meta["winner"] || (row && !row["radiant_win"].nil? && (row["radiant_win"] ? "radiant" : "dire"))
        parts << "#{winner.capitalize} victory" if winner
        parts.join("  ·  ")
      end
    end
  end
end

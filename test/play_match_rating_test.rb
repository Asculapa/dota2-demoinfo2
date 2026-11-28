# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "json"
require_relative "../lib/demoinfo2/play/match_rating"

class PlayMatchRatingTest < Minitest::Test
  MatchRating = Demoinfo2::Play::MatchRating

  def test_medal_names
    assert_equal "Divine 5", MatchRating.medal(75)
    assert_equal "Herald 1", MatchRating.medal(11)
    assert_equal "Immortal", MatchRating.medal(80)
    assert_nil MatchRating.medal(nil)
  end

  def test_finds_match_in_ta_matches_next_to_replay
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "ta_matches.jsonl"),
                 "#{JSON.generate(match_id: 1, avg_rank_tier: 50)}\n" \
                 "#{JSON.generate(match_id: 9_107_928_247, avg_rank_tier: 75, num_rank_tier: 7, radiant_win: false,
                                  duration: 1775, game_mode: 22, lobby_type: 7)}\n")
      replay = File.join(dir, "replays", "9107928247_1.dem")
      row = MatchRating.find(9_107_928_247, near: replay)
      assert_equal 75, row["avg_rank_tier"]
      assert_equal "Match 9107928247  ·  Ranked All Pick  ·  29:35  ·  Dire victory", MatchRating.summary(row, {})
      assert_nil MatchRating.find(42, file: File.join(dir, "ta_matches.jsonl"))
    end
  end
end

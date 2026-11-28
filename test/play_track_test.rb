# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/demoinfo2"
require_relative "../lib/demoinfo2/play/track"

class PlayTrackTest < Minitest::Test
  Track = Demoinfo2::Play::Track

  def row(tick, time, slot, x, y, alive: true, hero: "npc_dota_hero_templar_assassin")
    { tick: tick, time: time, hero: hero, player: "p#{slot}", steamid: 100 + slot, player_slot: slot,
      team: slot < 5 ? "radiant" : "dire", x: x, y: y, z: 0.0, alive: alive, health: alive ? 500 : 0 }
  end

  def track
    Track.new([
      row(30, 0.0, 6, 0.0, 0.0), row(30, 0.0, 0, 100.0, 100.0, hero: "npc_dota_hero_nevermore"),
      row(60, 1.0, 6, 300.0, -300.0), row(60, 1.0, 0, 100.0, 100.0, alive: false, hero: "npc_dota_hero_nevermore"),
      row(90, 2.0, 6, 600.0, -600.0), row(90, 2.0, 0, -7000.0, -6500.0, hero: "npc_dota_hero_nevermore")
    ])
  end

  def test_heroes_sorted_by_slot_with_display_names
    t = track
    assert_equal [0, 6], t.heroes.map(&:slot)
    assert_equal ["Shadow Fiend", "Templar Assassin"], t.heroes.map(&:name)
    assert_equal %w[SF TA], t.heroes.map(&:short)
    assert_equal [0.0, 2.0, [30, 60, 90]], [t.start_time, t.end_time, t.ticks]
  end

  def test_interpolates_between_samples_but_not_across_death
    s = track.states_at(0.5)
    assert_equal [150.0, -150.0], [s[106].x, s[106].y]
    assert_equal [100.0, 100.0], [s[100].x, s[100].y] # dies at 1.0: no blending
    s = track.states_at(1.5)
    refute s[100].alive
    assert_equal 60, track.tick_at(1.2)
  end

  def test_stats_follow_the_sample_before_t
    rows = [row(30, 0.0, 6, 0.0, 0.0).merge(kills: 1, deaths: 0, assists: 2, net_worth: 900),
            row(60, 1.0, 6, 10.0, 0.0).merge(kills: 2, deaths: 0, assists: 2, net_worth: 1500)]
    t = Track.new(rows)
    assert_equal({ kills: 1, net_worth: 900 }, t.states_at(0.9)[106].stats.slice(:kills, :net_worth))
    assert_equal 2, t.states_at(1.0)[106].stats[:kills]
  end

  def test_trail_skips_dead_samples
    assert_equal [[0.0, 0.0], [300.0, -300.0], [600.0, -600.0]], track.trail(106, 2.0, 5)
    assert_equal [[100.0, 100.0], [-7000.0, -6500.0]], track.trail(100, 2.0, 5)
  end

  def test_loads_hero_positions_csv
    Dir.mktmpdir do |dir|
      path = File.join(dir, "p.csv")
      File.write(path, <<~CSV)
        tick,time,hero,player,steamid,player_slot,team,x,y,z,alive,health
        4202,-114.67,npc_dota_hero_sven,foks,76561198231303140,0,radiant,-7104.0,-6088.0,384.0,true,820
        4232,-113.67,npc_dota_hero_sven,foks,76561198231303140,0,radiant,-7000.0,-6000.0,384.0,false,0
      CSV
      t = Track.load(path)
      assert_equal "Sven", t.heroes.first.name
      s = t.states_at(-113.67)[76561198231303140]
      assert_equal [-7000.0, false], [s.x, s.alive]
    end
  end
end

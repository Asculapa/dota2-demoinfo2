# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "json"
require "zlib"
require_relative "../lib/demoinfo2/heatmap/aggregate"
require_relative "../lib/demoinfo2/heatmap/render"

class HeatmapTest < Minitest::Test
  # Towers and ancients from a 7.42 replay (one tier-4 per team is enough).
  LANDMARKS = [
    ["ancient", "radiant", -5920, -5352], ["ancient", "dire", 5528, 5000],
    ["tower", "radiant", -5712, -4864],
    ["tower", "radiant", -6592, -3408], ["tower", "radiant", -6501, -872], ["tower", "radiant", -6336, 1856],
    ["tower", "radiant", -4640, -4144], ["tower", "radiant", -3008, -2744], ["tower", "radiant", -1234, -1232],
    ["tower", "radiant", -3952, -6112], ["tower", "radiant", -360, -6256], ["tower", "radiant", 4860, -6379],
    ["tower", "dire", 4944, 4776],
    ["tower", "dire", -5275, 6036], ["tower", "dire", -128, 6016], ["tower", "dire", 3552, 5776],
    ["tower", "dire", 832, 848], ["tower", "dire", 2704, 2272], ["tower", "dire", 4272, 3759],
    ["tower", "dire", 6269, -2240], ["tower", "dire", 6400, 384], ["tower", "dire", 6336, 3032],
    ["camp", "neutral", 3000, -2000], ["wisdom_shrine", "neutral", 8167, -1142]
  ].map { |k, t, x, y| { "kind" => k, "team" => t, "x" => x, "y" => y } }.freeze
  BOUNDS = { left: -9379.3, right: 10_027.0, bottom: -8602.4, top: 9673.4 }.freeze

  def geometry = Demoinfo2::Heatmap::Geometry.new(LANDMARKS)

  def test_lanes_and_bases_from_towers
    g = geometry
    assert_equal %w[top mid bot], g.lanes.map(&:name)
    assert g.lane?(-6400, 0)          # top lane, Radiant side
    assert g.lane?(0, 6000)           # top lane, Dire side
    assert g.lane?(0, 0)              # mid
    assert g.lane?(2000, -6300)       # bot
    assert g.base?(-7456, -6938)      # Radiant fountain
    assert g.base?(7152, 6592)        # Dire fountain
    refute g.excluded?(3000, -2000)   # Dire jungle camp
    assert_equal "Dire off jungle · camp (0 u)", g.label(3000, -2000)
    assert_equal "Radiant safe jungle", g.label(-2000, -4000)
  end

  def test_still_and_moving_samples_land_in_their_layers
    Dir.mktmpdir do |dir|
      n = 40
      times = Array.new(n) { |i| (20 * 60) + i }
      still = { hero: "npc_dota_hero_sven", team: "dire", slot: 5,
                x: Array.new(n, 3000), y: Array.new(n, -2000), alive: Array.new(n, 1) }
      walker = { hero: "npc_dota_hero_lion", team: "dire", slot: 6,
                 x: Array.new(n) { 4000 + (_1 * 300) }, y: Array.new(n, -3500), alive: Array.new(n, 1) }
      laner = { hero: "npc_dota_hero_axe", team: "radiant", slot: 0,
                x: Array.new(n, 0), y: Array.new(n, 0), alive: Array.new(n, 1) } # mid lane: excluded
      path = File.join(dir, "1.json.gz")
      Zlib::GzipWriter.open(path) do |gz|
        gz.write(JSON.generate(landmarks: LANDMARKS, time: times, heroes: [still, walker, laner]))
      end

      agg = Demoinfo2::Heatmap::Aggregate.new([path], bounds: BOUNDS, workers: 1)
      sel = { teams: %w[dire], solo: false, from_minute: 20, to_minute: 30 }
      still_grid = agg.grid(layer: :still, **sel)
      moving_grid = agg.grid(layer: :moving, **sel)
      assert_equal n - 4, still_grid.sum.round # every sample but the 2 at each end
      assert_operator moving_grid.sum, :>, 0
      assert_equal 0, agg.grid(layer: :still, **sel, teams: %w[radiant]).sum # laner excluded
      # Sven is 1000+ units from Lion only at the start; "alone" counts a subset
      assert_operator agg.grid(layer: :still, **sel, solo: true).sum, :<=, still_grid.sum

      spots = Demoinfo2::Heatmap::Render.hotspots(Demoinfo2::Heatmap::Render.blur(still_grid, agg.cols, agg.rows), agg)
      assert_in_delta 3000, spots.first.x, 150
      assert_in_delta(-2000, spots.first.y, 150)
      assert_match(/camp/, spots.first.label)
    end
  end

  def test_overlay_pixels
    px = Demoinfo2::Heatmap::Render.bgra([0.0, 1.0], 1.0)
    assert_equal 8, px.bytesize
    assert_equal [0, 0, 0, 0], px.byteslice(0, 4).unpack("C4")
    b, g, r, a = px.byteslice(4, 4).unpack("C4")
    assert_operator r, :>, b # top of the ramp is red
    assert_operator a, :>, 0
  end
end

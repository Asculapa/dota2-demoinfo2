# frozen_string_literal: true

module Demoinfo2
  module Heatmap
    # Lanes, bases and named places, built from the landmarks a replay
    # records (towers, ancients, camps, shrines...), so they follow the map of
    # the patch the games were played on.
    class Geometry
      Lane = Struct.new(:name, :points)
      Base = Struct.new(:team, :x, :y, :radius)

      T4_DISTANCE = 1100   # towers this close to their ancient guard the base, not a lane
      LANE_SPLIT = 1500    # |y - x| above this: top / bottom lane, else mid
      LABEL_DISTANCE = 1000

      attr_reader :lanes, :bases, :landmarks, :lane_width, :base_margin

      # +lane_width+: half-width of the excluded corridor along each lane.
      # +base_margin+: how far past the tier-3 towers the base extends.
      def initialize(landmarks, lane_width: 700, base_margin: 300)
        @landmarks = landmarks.map { |l| l.transform_keys(&:to_s) }
        @lane_width = lane_width
        @base_margin = base_margin
        build
      end

      def lane?(x, y) = @lanes.any? { |lane| distance_to_polyline(x, y, lane.points) <= @lane_width }
      def base?(x, y) = @bases.any? { |b| Math.hypot(x - b.x, y - b.y) <= b.radius }
      def excluded?(x, y) = base?(x, y) || lane?(x, y)

      # Short description of a place: nearest landmark if close, else the
      # jungle / river region.
      def label(x, y)
        near = @landmarks.reject { |l| %w[tower barracks ancient fountain].include?(l["kind"]) }
                         .min_by { |l| Math.hypot(x - l["x"], y - l["y"]) }
        dist = near && Math.hypot(x - near["x"], y - near["y"])
        region = region(x, y)
        return region unless dist && dist <= LABEL_DISTANCE

        what = { "camp" => "camp", "wisdom_shrine" => "wisdom shrine", "lotus_pool" => "lotus pool",
                 "watcher" => "watcher", "roshan" => "Roshan pit" }.fetch(near["kind"], near["kind"])
        "#{region} · #{what} (#{dist.round} u)"
      end

      # Which side of the river, and which half of that side's jungle.
      def region(x, y)
        radiant = @bases.find { _1.team == "radiant" }
        dire = @bases.find { _1.team == "dire" }
        return "map" unless radiant && dire

        side = Math.hypot(x - radiant.x, y - radiant.y) < Math.hypot(x - dire.x, y - dire.y) ? "radiant" : "dire"
        top = y - x > 0
        # Radiant's safe lane is bottom, Dire's is top.
        if side == "radiant"
          top ? "Radiant off jungle" : "Radiant safe jungle"
        else
          top ? "Dire safe jungle" : "Dire off jungle"
        end
      end

      private

      def build
        forts = @landmarks.select { _1["kind"] == "ancient" }.to_h { [_1["team"], _1] }
        towers = @landmarks.select { _1["kind"] == "tower" }
        lane_towers = Hash.new { |h, k| h[k] = Hash.new { |hh, kk| hh[kk] = [] } }

        towers.each do |t|
          fort = forts[t["team"]] or next
          next if Math.hypot(t["x"] - fort["x"], t["y"] - fort["y"]) < T4_DISTANCE

          d = t["y"] - t["x"]
          lane = if d > LANE_SPLIT then "top" elsif d < -LANE_SPLIT then "bot" else "mid" end
          lane_towers[lane][t["team"]] << [t["x"].to_f, t["y"].to_f]
        end

        @lanes = []
        r = ->(lane) { lane_towers[lane]["radiant"] }
        d = ->(lane) { lane_towers[lane]["dire"] }
        if r.("top").any? && d.("top").any?
          corner = [mean(r.("top").map(&:first)), mean(d.("top").map(&:last))]
          @lanes << Lane.new("top", r.("top").sort_by(&:last) + [corner] + d.("top").sort_by(&:first))
        end
        if r.("mid").any? && d.("mid").any?
          @lanes << Lane.new("mid", (r.("mid") + d.("mid")).sort_by(&:first))
        end
        if r.("bot").any? && d.("bot").any?
          corner = [mean(d.("bot").map(&:first)), mean(r.("bot").map(&:last))]
          @lanes << Lane.new("bot", r.("bot").sort_by(&:first) + [corner] + d.("bot").sort_by(&:last))
        end

        @bases = forts.filter_map do |team, fort|
          own = lane_towers.values.flat_map { _1[team] }
          next if own.empty?

          # tier 3 = each lane's tower closest to the ancient
          t3 = lane_towers.values.filter_map { |by_team| by_team[team].min_by { |x, y| Math.hypot(x - fort["x"], y - fort["y"]) } }
          radius = t3.map { |x, y| Math.hypot(x - fort["x"], y - fort["y"]) }.max + @base_margin
          Base.new(team, fort["x"].to_f, fort["y"].to_f, radius)
        end
      end

      def mean(values) = values.sum / values.size.to_f

      def distance_to_polyline(x, y, points)
        points.each_cons(2).map { |a, b| distance_to_segment(x, y, a, b) }.min || Float::INFINITY
      end

      def distance_to_segment(px, py, (ax, ay), (bx, by))
        dx = bx - ax
        dy = by - ay
        len2 = (dx * dx) + (dy * dy)
        t = len2.zero? ? 0.0 : (((px - ax) * dx) + ((py - ay) * dy)) / len2
        t = t.clamp(0.0, 1.0)
        Math.hypot(px - (ax + (t * dx)), py - (ay + (t * dy)))
      end
    end
  end
end

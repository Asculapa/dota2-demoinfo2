# frozen_string_literal: true

require "json"
require "zlib"
require "digest"
require_relative "geometry"

module Demoinfo2
  module Heatmap
    # Turns collected samples (bin/collect) into heat grids.
    #
    # Every alive hero sample (one per second) outside the lanes and bases is
    # classified as:
    #   still  - moved less than STILL_RADIUS over the surrounding 4 s
    #            (farming a camp, standing at a shrine, waiting in trees)
    #   moving - walking through
    # and as "solo" when no alive teammate is within SOLO_DISTANCE.
    #
    # Grids are kept per [layer, team, solo, 5-minute bucket]. A bucket's grid
    # is divided by the number of games that lasted into it, so values are
    # "hero-seconds per game" and long games don't dominate.
    class Aggregate
      LAYERS = %i[still moving].freeze
      TEAMS = %w[radiant dire].freeze
      FIRST_MINUTE = 15
      BUCKET_MINUTES = 5
      BUCKETS = 10 # 15-20 ... 55-60, 60+
      COLS = 160
      VERSION = 1

      DEFAULTS = {
        still_radius: 300,   # units moved over 4 s to count as standing still
        teleport_speed: 1500, # units/s between samples: teleport or blink, skipped
        solo_distance: 1200, # no teammate this close: alone
        lane_width: 700, base_margin: 300
      }.freeze

      attr_reader :bounds, :cols, :rows, :grids, :games_per_bucket, :game_count, :sample_count,
                  :geometry, :params

      def self.bucket_range(bucket)
        from = FIRST_MINUTE + (bucket * BUCKET_MINUTES)
        [from, bucket == BUCKETS - 1 ? Float::INFINITY : from + BUCKET_MINUTES]
      end

      # Builds (or loads from +cache+) the aggregate for every sample file.
      def self.load(files, bounds:, cache: nil, workers: 6, log: $stderr, **params)
        params = DEFAULTS.merge(params)
        signature = Digest::SHA256.hexdigest(JSON.generate([VERSION, bounds, params,
                                                            files.sort.map { [File.basename(_1), File.size(_1)] }]))
        if cache && File.exist?(cache)
          cached = Marshal.load(File.binread(cache)) rescue nil # rubocop:disable Style/RescueModifier
          return cached[:aggregate] if cached && cached[:signature] == signature
        end

        log&.puts "Aggregating #{files.size} games..."
        agg = new(files, bounds: bounds, workers: workers, **params)
        File.binwrite(cache, Marshal.dump(signature: signature, aggregate: agg)) if cache
        agg
      end

      def initialize(files, bounds:, workers: 6, **params)
        raise ArgumentError, "no sample files" if files.empty?

        @params = DEFAULTS.merge(params)
        @bounds = bounds
        @cols = COLS
        @rows = (COLS * (bounds[:top] - bounds[:bottom]) / (bounds[:right] - bounds[:left])).round
        landmarks = Zlib::GzipReader.open(files.first) { |gz| JSON.parse(gz.read)["landmarks"] }
        @geometry = Geometry.new(landmarks, lane_width: @params[:lane_width], base_margin: @params[:base_margin])
        build_mask
        merge(parallel(files, workers))
      end

      # Summed grid (Array of Floats, row-major, row 0 = top) for a selection.
      # +layer+: :still, :moving or :trap (still + 0.5 * moving).
      # +teams+: subset of TEAMS (the heroes counted).
      def grid(layer:, teams:, solo:, from_minute:, to_minute:)
        out = Array.new(@cols * @rows, 0.0)
        weights = layer == :trap ? { still: 1.0, moving: 0.5 } : { layer => 1.0 }
        BUCKETS.times do |b|
          lo, hi = self.class.bucket_range(b)
          next if hi <= from_minute || lo >= to_minute
          next if @games_per_bucket[b].zero?

          # partially covered buckets count in proportion
          span = ([hi, to_minute].min - [lo, from_minute].max) / BUCKET_MINUTES.to_f
          span = 1.0 if hi == Float::INFINITY
          scale = span.clamp(0.0, 1.0) / @games_per_bucket[b]
          weights.each do |l, w|
            teams.each do |team|
              [true, solo ? nil : false].compact.each do |s|
                g = @grids[[l, team, s, b]] or next
                f = w * scale
                g.each_with_index { |v, i| out[i] += v * f unless v.zero? }
              end
            end
          end
        end
        out
      end

      def cell_center(col, row)
        [@bounds[:left] + ((col + 0.5) * cell_width), @bounds[:top] - ((row + 0.5) * cell_height)]
      end

      def cell_width = (@bounds[:right] - @bounds[:left]) / @cols
      def cell_height = (@bounds[:top] - @bounds[:bottom]) / @rows
      def excluded_cell?(index) = @mask[index]

      private

      def build_mask
        @mask = Array.new(@cols * @rows) do |i|
          x, y = cell_center(i % @cols, i / @cols)
          @geometry.excluded?(x, y)
        end
      end

      def parallel(files, workers)
        return [accumulate(files)] if workers <= 1 || files.size < 20

        files.each_slice((files.size / workers.to_f).ceil).map do |slice|
          reader, writer = IO.pipe
          pid = fork do
            reader.close
            writer.binmode.write(Marshal.dump(accumulate(slice)))
            writer.close
            exit!(0)
          end
          writer.close
          [pid, reader]
        end.map do |pid, reader|
          data = reader.binmode.read
          Process.wait(pid)
          Marshal.load(data)
        end
      end

      def merge(parts)
        @grids = {}
        @games_per_bucket = Array.new(BUCKETS, 0)
        @game_count = 0
        @sample_count = 0
        parts.each do |part|
          @game_count += part[:games]
          @sample_count += part[:samples]
          part[:games_per_bucket].each_with_index { |n, b| @games_per_bucket[b] += n }
          part[:grids].each do |key, g|
            acc = @grids[key] ||= Array.new(@cols * @rows, 0.0)
            g.each_with_index { |v, i| acc[i] += v unless v.zero? }
          end
        end
      end

      # Counts one slice of games (runs in a worker).
      def accumulate(files)
        grids = {}
        games_per_bucket = Array.new(BUCKETS, 0)
        samples = 0
        still_r2 = @params[:still_radius]**2
        jump2 = @params[:teleport_speed]**2
        solo2 = @params[:solo_distance]**2
        left = @bounds[:left]
        top = @bounds[:top]
        cw = cell_width
        ch = cell_height

        files.each do |path|
          data = Zlib::GzipReader.open(path) { |gz| JSON.parse(gz.read) }
          times = data["time"]
          n = times.size
          buckets = times.map do |t|
            next nil if t.nil? || t < FIRST_MINUTE * 60

            [((t / 60.0) - FIRST_MINUTE).div(BUCKET_MINUTES), BUCKETS - 1].min
          end
          buckets.compact.uniq.each { games_per_bucket[_1] += 1 }
          heroes = data["heroes"].select { TEAMS.include?(_1["team"]) }

          heroes.each do |h|
            xs = h["x"]
            ys = h["y"]
            al = h["alive"]
            team = h["team"]
            mates = heroes.select { |o| o["team"] == team && !o.equal?(h) }
            (2...(n - 2)).each do |i|
              b = buckets[i] or next
              next unless al[i] == 1 && al[i - 2] == 1 && al[i + 2] == 1

              x = xs[i]
              y = ys[i]
              next unless x && xs[i - 2] && xs[i + 2]

              col = ((x - left) / cw).floor
              row = ((top - y) / ch).floor
              next if col.negative? || row.negative? || col >= @cols || row >= @rows

              cell = (row * @cols) + col
              next if @mask[cell]

              # skip teleports/blinks around this sample
              jumped = (i - 2...i + 2).any? do |k|
                xs[k + 1] && xs[k] && ((xs[k + 1] - xs[k])**2) + ((ys[k + 1] - ys[k])**2) > jump2
              end
              next if jumped

              dx = xs[i + 2] - xs[i - 2]
              dy = ys[i + 2] - ys[i - 2]
              layer = (dx * dx) + (dy * dy) < still_r2 ? :still : :moving
              solo = mates.none? do |m|
                m["alive"][i] == 1 && m["x"][i] && ((m["x"][i] - x)**2) + ((m["y"][i] - y)**2) < solo2
              end

              g = grids[[layer, team, solo, b]] ||= Array.new(@cols * @rows, 0.0)
              g[cell] += 1.0
              samples += 1
            end
          end
        end
        { grids: grids, games_per_bucket: games_per_bucket, games: files.size, samples: samples }
      end
    end
  end
end

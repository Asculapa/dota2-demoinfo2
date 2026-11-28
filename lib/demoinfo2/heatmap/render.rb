# frozen_string_literal: true

module Demoinfo2
  module Heatmap
    # Smoothing, hotspot detection and colouring of heat grids.
    module Render
      Hotspot = Struct.new(:rank, :x, :y, :value, :share, :label)

      # Colour ramp: value 0..1 -> [r, g, b] (blue, cyan, green, yellow, red).
      RAMP = [
        [0.00, [0.10, 0.20, 0.90]], [0.30, [0.00, 0.80, 0.90]], [0.50, [0.10, 0.90, 0.30]],
        [0.70, [1.00, 0.90, 0.10]], [1.00, [1.00, 0.15, 0.10]]
      ].freeze

      module_function

      # Separable Gaussian blur of a row-major grid.
      def blur(grid, cols, rows, sigma: 1.2)
        radius = (sigma * 3).ceil
        kernel = (-radius..radius).map { |d| Math.exp(-(d * d) / (2.0 * sigma * sigma)) }
        sum = kernel.sum
        kernel = kernel.map { _1 / sum }

        tmp = Array.new(grid.size, 0.0)
        rows.times do |r|
          base = r * cols
          cols.times do |c|
            v = grid[base + c]
            next if v.zero?

            kernel.each_with_index do |k, j|
              cc = c + j - radius
              tmp[base + cc] += v * k if cc >= 0 && cc < cols
            end
          end
        end
        out = Array.new(grid.size, 0.0)
        rows.times do |r|
          cols.times do |c|
            v = tmp[(r * cols) + c]
            next if v.zero?

            kernel.each_with_index do |k, j|
              rr = r + j - radius
              out[(rr * cols) + c] += v * k if rr >= 0 && rr < rows
            end
          end
        end
        out
      end

      # Local maxima, strongest first, at least +separation+ cells apart.
      def hotspots(grid, agg, count: 12, separation: 6)
        cols = agg.cols
        rows = agg.rows
        total = grid.sum
        return [] if total.zero?

        candidates = []
        grid.each_with_index do |v, i|
          next if v <= 0 || agg.excluded_cell?(i)

          c = i % cols
          r = i / cols
          peak = (-2..2).all? do |dr|
            (-2..2).all? do |dc|
              rr = r + dr
              cc = c + dc
              rr.negative? || cc.negative? || rr >= rows || cc >= cols || grid[(rr * cols) + cc] <= v
            end
          end
          candidates << [v, c, r] if peak
        end

        chosen = []
        candidates.sort_by { -_1[0] }.each do |v, c, r|
          next if chosen.any? { |_, cc, rr| ((cc - c)**2) + ((rr - r)**2) < separation**2 }

          chosen << [v, c, r]
          break if chosen.size == count
        end

        # share: heat within ~2 cells of the spot, as a fraction of the map
        chosen.each_with_index.map do |(v, c, r), i|
          x, y = agg.cell_center(c, r)
          near = 0.0
          (-2..2).each do |dr|
            (-2..2).each do |dc|
              rr = r + dr
              cc = c + dc
              near += grid[(rr * cols) + cc] if rr >= 0 && cc >= 0 && rr < rows && cc < cols
            end
          end
          Hotspot.new(i + 1, x.round, y.round, v, near / total, agg.geometry.label(x, y))
        end
      end

      def ramp(t)
        t = t.clamp(0.0, 1.0)
        RAMP.each_cons(2) do |(t0, c0), (t1, c1)|
          next unless t <= t1

          f = (t - t0) / (t1 - t0)
          return c0.zip(c1).map { |a, b| a + ((b - a) * f) }
        end
        RAMP.last[1]
      end

      # Normalisation: the 99th percentile of non-zero cells maps to the top
      # of the ramp, so a few extreme cells don't wash out the rest.
      def scale_max(grid)
        values = grid.reject(&:zero?).sort
        return 1.0 if values.empty?

        values[(values.size * 0.99).floor.clamp(0, values.size - 1)]
      end

      # Premultiplied BGRA pixels (cairo ARGB32) for an overlay picture.
      def bgra(grid, max_value, opacity: 0.8)
        out = String.new(capacity: grid.size * 4, encoding: Encoding::BINARY)
        grid.each do |v|
          if v <= 0
            out << "\0\0\0\0"
            next
          end
          t = (v / max_value)**0.6
          r, g, b = ramp(t)
          a = (t.clamp(0.0, 1.0) * 1.6).clamp(0.0, 1.0) * opacity
          out << [(b * a * 255).round, (g * a * 255).round, (r * a * 255).round, (a * 255).round].pack("C4")
        end
        out
      end

      # Same overlay as straight (non-premultiplied) RGBA, for ImageMagick.
      def rgba(grid, max_value, opacity: 0.8)
        out = String.new(capacity: grid.size * 4, encoding: Encoding::BINARY)
        grid.each do |v|
          if v <= 0
            out << "\0\0\0\0"
            next
          end
          t = (v / max_value)**0.6
          r, g, b = ramp(t)
          a = (t.clamp(0.0, 1.0) * 1.6).clamp(0.0, 1.0) * opacity
          out << [(r * 255).round, (g * 255).round, (b * 255).round, (a * 255).round].pack("C4")
        end
        out
      end
    end
  end
end

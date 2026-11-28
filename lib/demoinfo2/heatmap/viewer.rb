# frozen_string_literal: true

require "libui"
require_relative "../play/drawing"
require_relative "../play/cairo"
require_relative "render"

module Demoinfo2
  module Heatmap
    # LibUI window showing where heroes spend time, on the map image.
    class Viewer
      include Play::Drawing

      UI = LibUI
      MARGIN = 12
      PANEL_WIDTH = 330
      HEADER_HEIGHT = 30
      BACKGROUND = [0.08, 0.09, 0.11].freeze
      TEXT = [0.92, 0.92, 0.92].freeze
      DIM_TEXT = [0.60, 0.62, 0.66].freeze
      TEAM_COLORS = { "radiant" => [0.36, 0.80, 0.36], "dire" => [0.90, 0.25, 0.20] }.freeze
      LANDMARK_COLORS = {
        "camp" => [0.30, 0.90, 1.00], "wisdom_shrine" => [0.85, 0.55, 1.00], "lotus_pool" => [1.00, 0.60, 0.80],
        "watcher" => [1.00, 0.90, 0.40], "roshan" => [1.00, 0.45, 0.20]
      }.freeze

      LAYERS = [["Trap score (still + ½ moving)", :trap], ["Standing still", :still],
                ["Moving through", :moving]].freeze
      TEAM_CHOICES = [["Dire heroes (you are Radiant)", %w[dire]], ["Radiant heroes (you are Dire)", %w[radiant]],
                      ["All heroes", %w[radiant dire]]].freeze

      def initialize(aggregate, map_image:, from_minute: 20, to_minute: 90, layer: :trap, teams: %w[dire],
                     solo: false, quit_after: nil)
        @agg = aggregate
        @map_image = map_image
        @bounds = aggregate.bounds
        @from = from_minute
        @to = to_minute
        @layer = layer
        @teams = teams
        @solo = solo
        @show_excluded = false
        @show_landmarks = true
        @selected = nil
        @quit_after = quit_after
        @keep = []
        recompute
      end

      def run
        UI.init
        build_window
        @started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        if @quit_after
          UI.timer(200) do
            if Process.clock_gettime(Process::CLOCK_MONOTONIC) - @started > @quit_after
              UI.control_destroy(@window)
              UI.quit
              next 0
            end
            1
          end
        end
        UI.control_show(@window)
        UI.main
        UI.uninit
      end

      private

      # --- data -----------------------------------------------------------------

      def recompute
        raw = @agg.grid(layer: @layer, teams: @teams, solo: @solo, from_minute: @from, to_minute: @to)
        @grid = Render.blur(raw, @agg.cols, @agg.rows)
        @hotspots = Render.hotspots(@grid, @agg)
        pixels = Render.bgra(@grid, Render.scale_max(@grid))
        @heat = Play::Cairo::Picture.from_bgra(pixels, @agg.cols, @agg.rows)
      end

      def changed
        recompute
        UI.area_queue_redraw_all(@area) if @area
      end

      # --- window -----------------------------------------------------------------

      def build_window
        @window = UI.new_window("Hero heatmap - #{@agg.game_count} games", 1300, 900, 1)
        UI.window_on_closing(@window) do
          UI.quit
          1
        end
        @keep << @window
        vbox = UI.new_vertical_box
        @keep << vbox
        UI.box_set_padded(vbox, 1)
        @area = build_area
        UI.box_append(vbox, @area, 1)
        UI.box_append(vbox, build_controls, 0)
        UI.window_set_child(@window, vbox)
        UI.window_set_margined(@window, 1)
      end

      def build_controls
        hbox = UI.new_horizontal_box
        UI.box_set_padded(hbox, 1)

        layer = UI.new_combobox
        LAYERS.each { UI.combobox_append(layer, _1[0]) }
        UI.combobox_set_selected(layer, LAYERS.index { _1[1] == @layer })
        UI.combobox_on_selected(layer) do
          @layer = LAYERS[UI.combobox_selected(layer)][1]
          changed
        end
        UI.box_append(hbox, layer, 0)

        team = UI.new_combobox
        TEAM_CHOICES.each { UI.combobox_append(team, _1[0]) }
        UI.combobox_set_selected(team, TEAM_CHOICES.index { _1[1] == @teams } || 0)
        UI.combobox_on_selected(team) do
          @teams = TEAM_CHOICES[UI.combobox_selected(team)][1]
          changed
        end
        UI.box_append(hbox, team, 0)

        solo = UI.new_checkbox("Alone only")
        UI.checkbox_set_checked(solo, @solo ? 1 : 0)
        UI.checkbox_on_toggled(solo) do
          @solo = UI.checkbox_checked(solo) == 1
          changed
        end
        UI.box_append(hbox, solo, 0)

        UI.box_append(hbox, UI.new_label("From min"), 0)
        from = UI.new_spinbox(Aggregate::FIRST_MINUTE, 120)
        UI.spinbox_set_value(from, @from)
        UI.spinbox_on_changed(from) do
          @from = UI.spinbox_value(from)
          changed
        end
        UI.box_append(hbox, from, 0)

        UI.box_append(hbox, UI.new_label("to"), 0)
        to = UI.new_spinbox(Aggregate::FIRST_MINUTE + 1, 120)
        UI.spinbox_set_value(to, @to)
        UI.spinbox_on_changed(to) do
          @to = UI.spinbox_value(to)
          changed
        end
        UI.box_append(hbox, to, 0)

        excluded = UI.new_checkbox("Show lanes/bases")
        UI.checkbox_on_toggled(excluded) do
          @show_excluded = UI.checkbox_checked(excluded) == 1
          UI.area_queue_redraw_all(@area)
        end
        UI.box_append(hbox, excluded, 0)

        marks = UI.new_checkbox("Landmarks")
        UI.checkbox_set_checked(marks, 1)
        UI.checkbox_on_toggled(marks) do
          @show_landmarks = UI.checkbox_checked(marks) == 1
          UI.area_queue_redraw_all(@area)
        end
        UI.box_append(hbox, marks, 0)
        # LibUI keeps each callback alive only through its control object, so
        # the controls must outlive this method or GC frees the callbacks and
        # the next click crashes.
        @keep.push(hbox, layer, team, solo, from, to, excluded, marks)
        hbox
      end

      def build_area
        handler = UI::FFI::AreaHandler.malloc
        handler.to_ptr.free = Fiddle::RUBY_FREE
        v = Fiddle::TYPE_VOIDP
        callbacks = {
          Draw: Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_VOID, [v] * 3) { |_, _, p| draw(UI::FFI::AreaDrawParams.new(p)) },
          MouseEvent: Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_VOID, [v] * 3) { |_, _, e| mouse(UI::FFI::AreaMouseEvent.new(e)) },
          MouseCrossed: Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_VOID, [v, v, Fiddle::TYPE_INT]) {},
          DragBroken: Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_VOID, [v] * 2) {},
          KeyEvent: Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_INT, [v] * 3) { 0 }
        }
        callbacks.each { |name, cb| handler.public_send(:"#{name}=", cb) }
        @keep << handler << callbacks
        UI.new_area(handler)
      end

      def mouse(event)
        return unless event.Down == 1

        row = (@rows || []).find { |y0, y1, _| event.Y.between?(y0, y1) && event.X >= @panel_x }
        @selected = row && @selected != row[2] ? row[2] : nil
        UI.area_queue_redraw_all(@area)
      end

      # --- drawing ------------------------------------------------------------------

      def draw(params)
        ctx = params.Context
        width = params.AreaWidth
        height = params.AreaHeight
        fill_rect(ctx, 0, 0, width, height, BACKGROUND)

        aspect = (@bounds[:right] - @bounds[:left]) / (@bounds[:top] - @bounds[:bottom])
        top = MARGIN + HEADER_HEIGHT
        avail_w = [width - PANEL_WIDTH - (MARGIN * 3), 100].max
        avail_h = [height - top - MARGIN, 100].max
        w = [avail_w, avail_h * aspect].min
        @map = { x: MARGIN, y: top, w: w, h: w / aspect }
        @panel_x = (MARGIN * 2) + w

        draw_header(ctx, width)
        m = @map
        @map_image&.draw(ctx, m[:x], m[:y], m[:w], m[:h], alpha: 0.75)
        @heat.draw(ctx, m[:x], m[:y], m[:w], m[:h])
        draw_excluded(ctx) if @show_excluded
        draw_landmarks(ctx) if @show_landmarks
        draw_hotspot_markers(ctx)
        draw_panel(ctx, height)
      end

      def to_screen(x, y)
        b = @bounds
        [@map[:x] + ((x - b[:left]) / (b[:right] - b[:left]) * @map[:w]),
         @map[:y] + ((b[:top] - y) / (b[:top] - b[:bottom]) * @map[:h])]
      end

      def scale = @map[:w] / (@bounds[:right] - @bounds[:left])

      def draw_header(ctx, width)
        who = TEAM_CHOICES.find { _1[1] == @teams }&.first || "All heroes"
        layer = LAYERS.find { _1[1] == @layer }&.first
        to = @to >= 120 ? "end" : "#{@to}:00"
        title = "#{layer}  ·  #{who}  ·  #{@from}:00 – #{to}#{@solo ? "  ·  alone only" : ""}"
        text(ctx, fit(title, width - (MARGIN * 2) - 260, size: 13, bold: true) || "", MARGIN, MARGIN, TEXT,
             size: 13, bold: true)
        info = "#{@agg.game_count} games  ·  lanes & bases excluded"
        text(ctx, info, width - MARGIN - measure(info, size: 10) - 4, MARGIN + 3, DIM_TEXT, size: 10)
      end

      def draw_excluded(ctx)
        g = @agg.geometry
        g.lanes.each do |lane|
          p = path do |pp|
            UI.draw_path_new_figure(pp, *to_screen(*lane.points.first))
            lane.points.drop(1).each { UI.draw_path_line_to(pp, *to_screen(*_1)) }
          end
          stroke(ctx, p, [1.0, 1.0, 1.0], 0.18, g.lane_width * 2 * scale)
        end
        g.bases.each do |b|
          cx, cy = to_screen(b.x, b.y)
          fill(ctx, path { UI.draw_path_new_figure_with_arc(_1, cx, cy, b.radius * scale, 0, 2 * Math::PI, 0) },
               TEAM_COLORS.fetch(b.team, TEXT), 0.18)
        end
      end

      def draw_landmarks(ctx)
        @agg.geometry.landmarks.each do |l|
          color = LANDMARK_COLORS[l["kind"]] or next
          x, y = to_screen(l["x"], l["y"])
          dot = path { UI.draw_path_new_figure_with_arc(_1, x, y, 3, 0, 2 * Math::PI, 0) }
          fill(ctx, dot, color, 0.9)
        end
      end

      def draw_hotspot_markers(ctx)
        @hotspots.each do |h|
          x, y = to_screen(h.x, h.y)
          selected = @selected == h.rank
          r = selected ? 14 : 10
          ring = path { UI.draw_path_new_figure_with_arc(_1, x, y, r, 0, 2 * Math::PI, 0) }
          stroke(ctx, ring, selected ? [1.0, 1.0, 0.3] : TEXT, 1.0, selected ? 3 : 2)
          label = h.rank.to_s
          lw, lh = measure_both(label, size: 10, bold: true)
          text(ctx, label, x - (lw / 2), y - (lh / 2), TEXT, size: 10, bold: true)
        end
      end

      def draw_panel(ctx, height)
        x = @panel_x
        y = @map[:y]
        text(ctx, "Top places", x, y, TEXT, size: 14, bold: true)
        y += 26
        @rows = []
        row_h = 40
        @hotspots.each do |h|
          break if y + row_h > height - 50

          if @selected == h.rank
            fill_rect(ctx, x - 6, y - 3, PANEL_WIDTH, row_h - 2, [0.22, 0.24, 0.30])
          end
          text(ctx, "#{h.rank}", x, y, [1.0, 0.85, 0.4], size: 12, bold: true)
          text(ctx, fit(h.label, PANEL_WIDTH - 34, size: 11, bold: true) || "", x + 24, y, TEXT, size: 11, bold: true)
          detail = format("%.1f%% of heat nearby  ·  (%d, %d)", h.share * 100, h.x, h.y)
          text(ctx, detail, x + 24, y + 16, DIM_TEXT, size: 10)
          @rows << [y - 2, y + row_h - 4, h.rank]
          y += row_h
        end
        legend = "Heat: blue = rarely, red = most often.\nCyan dots: camps · purple: wisdom shrines\nClick a place to highlight it."
        text(ctx, legend, x, height - 48, DIM_TEXT, size: 10)
      end
    end
  end
end

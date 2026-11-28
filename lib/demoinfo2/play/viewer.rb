# frozen_string_literal: true

require "libui"
require_relative "track"
require_relative "match_rating"
require_relative "drawing"

module Demoinfo2
  module Play
    # LibUI window that plays back hero movement on a map built from the
    # replay's own position data.
    #
    # Controls: Play/Pause (or Space), timeline slider, speed, trails toggle,
    # Left/Right arrows seek 10 s. Click a hero in the side panel to highlight it.
    class Viewer
      include Drawing

      UI = LibUI

      PANEL_WIDTH = 300
      MARGIN = 12
      # Panel row heights: full stats, one stats line, or just name and bars;
      # the tallest that fits the window is used.
      ROW_HEIGHTS = { full: 68, compact: 50, minimal: 34 }.freeze
      HINT_HEIGHT = 40
      STAT_COLUMNS = [22, 112, 202].freeze # x offsets of the stat columns in a panel row
      GOLD_COLOR = [1.0, 0.82, 0.35].freeze
      BANNER_HEIGHT = 50
      ICON_SIZE = 44
      MANA_COLOR = [0.30, 0.55, 1.00].freeze
      HP_COLORS = { "radiant" => [0.30, 0.78, 0.30], "dire" => [0.85, 0.25, 0.20] }.freeze
      BAR_BACKGROUND = [0.05, 0.05, 0.06].freeze
      SPEEDS = [1, 2, 4, 8, 16, 32].freeze
      DEFAULT_SPEED = 4
      TRAIL_SECONDS = 12
      TRAIL_JUMP = 1500 # units between samples: a teleport, not a walk
      FPS = 30

      # Dota 2 player slot colours (0-4 Radiant, 5-9 Dire).
      SLOT_COLORS = [
        [0.20, 0.46, 1.00], [0.40, 1.00, 0.75], [0.75, 0.00, 0.75], [0.95, 0.94, 0.04], [1.00, 0.42, 0.00],
        [1.00, 0.53, 0.76], [0.63, 0.71, 0.28], [0.40, 0.85, 0.97], [0.00, 0.51, 0.13], [0.64, 0.41, 0.00]
      ].freeze
      TEAM_COLORS = { "radiant" => [0.36, 0.80, 0.36], "dire" => [0.90, 0.25, 0.20] }.freeze
      BACKGROUND = [0.08, 0.09, 0.11].freeze
      MAP_BACKGROUND = [0.13, 0.17, 0.13].freeze
      TEXT = [0.92, 0.92, 0.92].freeze
      DIM_TEXT = [0.60, 0.62, 0.66].freeze

      # Base locations (world units), from where heroes spawn.
      RADIANT_BASE = [-6900, -6300].freeze
      DIRE_BASE = [6700, 6000].freeze

      # +rating+: the match's row from ta_matches.jsonl (OpenDota), or nil.
      # +rank_icons+: a RankIcons (medal pictures), or nil for text only.
      # +hero_icons+: a HeroIcons, or nil to draw coloured dots.
      def initialize(track, title:, map_image: nil, rating: nil, rank_icons: nil, hero_icons: nil, start_at: nil,
                     paused: false, quit_after: nil)
        @track = track
        @rating = rating
        @rank_icons = rank_icons
        @hero_icons = hero_icons
        @map_image = map_image
        b = map_image&.bounds || { left: Track::MAP_MIN, right: Track::MAP_MAX,
                                   bottom: Track::MAP_MIN, top: Track::MAP_MAX }
        @bounds = b
        @title = title
        @time = (start_at || track.start_time).clamp(track.start_time, track.end_time)
        @playing = !paused
        @speed = DEFAULT_SPEED
        @trails = true
        @scoreboard = false
        @highlight = nil
        @quit_after = quit_after
        @rows = [] # [y0, y1, hero key] of the side panel, for clicks
        @keep = [] # FFI objects that must outlive the main loop
      end

      def run
        UI.init
        build_window
        @last_frame = now
        @started = now
        UI.timer(1000 / FPS) { tick_timer }
        UI.control_show(@window)
        UI.main
        UI.uninit
      end

      private

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      # --- window and controls ------------------------------------------------

      def build_window
        @window = UI.new_window(@title, 1280, 860, 1)
        UI.window_on_closing(@window) do
          UI.quit
          1
        end

        vbox = UI.new_vertical_box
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

        @play_button = UI.new_button(@playing ? "Pause" : "Play")
        UI.button_on_clicked(@play_button) { toggle_play }
        UI.box_append(hbox, @play_button, 0)

        @slider = UI.new_slider(@track.start_time.floor, @track.end_time.ceil)
        UI.slider_set_value(@slider, @time.floor)
        UI.slider_on_changed(@slider) do
          @time = UI.slider_value(@slider).to_f.clamp(@track.start_time, @track.end_time)
          redraw
        end
        UI.box_append(hbox, @slider, 1)

        @time_label = UI.new_label(time_text)
        UI.box_append(hbox, @time_label, 0)

        speed = UI.new_combobox
        SPEEDS.each { UI.combobox_append(speed, "#{_1}x") }
        UI.combobox_set_selected(speed, SPEEDS.index(DEFAULT_SPEED))
        UI.combobox_on_selected(speed) { @speed = SPEEDS[UI.combobox_selected(speed)] }
        UI.box_append(hbox, speed, 0)

        trails = UI.new_checkbox("Trails")
        UI.checkbox_set_checked(trails, 1)
        UI.checkbox_on_toggled(trails) do
          @trails = UI.checkbox_checked(trails) == 1
          redraw
        end
        UI.box_append(hbox, trails, 0)

        @scoreboard_box = UI.new_checkbox("Scoreboard")
        UI.checkbox_on_toggled(@scoreboard_box) do
          @scoreboard = UI.checkbox_checked(@scoreboard_box) == 1
          redraw
        end
        UI.box_append(hbox, @scoreboard_box, 0)
        # LibUI keeps callbacks alive only through their control objects.
        @keep.push(hbox, speed, trails)
        hbox
      end

      def toggle_scoreboard
        @scoreboard = !@scoreboard
        UI.checkbox_set_checked(@scoreboard_box, @scoreboard ? 1 : 0)
        redraw
      end

      def build_area
        handler = UI::FFI::AreaHandler.malloc
        handler.to_ptr.free = Fiddle::RUBY_FREE
        callbacks = {
          Draw: Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_VOID, [Fiddle::TYPE_VOIDP] * 3) do |_, _, params|
            draw(UI::FFI::AreaDrawParams.new(params))
          end,
          MouseEvent: Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_VOID, [Fiddle::TYPE_VOIDP] * 3) do |_, _, event|
            mouse(UI::FFI::AreaMouseEvent.new(event))
          end,
          MouseCrossed: Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_VOID, [Fiddle::TYPE_VOIDP] * 2 + [Fiddle::TYPE_INT]) {},
          DragBroken: Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_VOID, [Fiddle::TYPE_VOIDP] * 2) {},
          KeyEvent: Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_INT, [Fiddle::TYPE_VOIDP] * 3) do |_, _, event|
            key(UI::FFI::AreaKeyEvent.new(event))
          end
        }
        callbacks.each { |name, cb| handler.public_send(:"#{name}=", cb) }
        @keep << handler << callbacks
        UI.new_area(handler)
      end

      # --- playback -----------------------------------------------------------

      def tick_timer
        t = now
        dt = t - @last_frame
        @last_frame = t
        if @playing
          @time += dt * @speed
          if @time >= @track.end_time
            @time = @track.end_time
            toggle_play
          end
          UI.slider_set_value(@slider, @time.floor)
          redraw
        end
        UI.label_set_text(@time_label, time_text)
        if @quit_after && t - @started > @quit_after
          if @draw_times&.any?
            warn format("%d frames drawn, %.1f ms average", @draw_times.size, @draw_times.sum / @draw_times.size * 1000)
          end
          UI.control_destroy(@window)
          UI.quit
          return 0
        end
        1
      end

      def toggle_play
        @time = @track.start_time if !@playing && @time >= @track.end_time
        @playing = !@playing
        UI.button_set_text(@play_button, @playing ? "Pause" : "Play")
      end

      def seek(seconds)
        @time = (@time + seconds).clamp(@track.start_time, @track.end_time)
        UI.slider_set_value(@slider, @time.floor)
        redraw
      end

      def redraw = UI.area_queue_redraw_all(@area)

      def time_text
        "#{clock(@time)} / #{clock(@track.end_time)}   tick #{@track.tick_at(@time)}"
      end

      def clock(t)
        sign = t.negative? ? "-" : ""
        s = t.abs.floor
        format("%s%d:%02d", sign, s / 60, s % 60)
      end

      # --- input --------------------------------------------------------------

      def mouse(event)
        return unless event.Down == 1

        row = @rows.find { |y0, y1, _| event.Y.between?(y0, y1) && event.X >= @panel_x }
        return unless row

        @highlight = @highlight == row[2] ? nil : row[2]
        redraw
      end

      EXT_LEFT = 10
      EXT_RIGHT = 11

      def key(event)
        return 0 if event.Up == 1

        if event.Key == " ".ord
          toggle_play
        elsif event.Key == "s".ord
          toggle_scoreboard
        elsif event.ExtKey == EXT_LEFT
          seek(-10)
        elsif event.ExtKey == EXT_RIGHT
          seek(10)
        else
          return 0
        end
        1
      end

      # --- drawing ------------------------------------------------------------

      def draw(params)
        started = now
        draw_frame(params)
        @draw_times = (@draw_times || []) << (now - started)
      end

      def draw_frame(params)
        ctx = params.Context
        width = params.AreaWidth
        height = params.AreaHeight
        fill_rect(ctx, 0, 0, width, height, BACKGROUND)

        aspect = (@bounds[:right] - @bounds[:left]) / (@bounds[:top] - @bounds[:bottom])
        avail_w = [width - PANEL_WIDTH - (MARGIN * 3), 100].max
        top = MARGIN + BANNER_HEIGHT
        avail_h = [height - top - MARGIN, 100].max
        map_w = [avail_w, avail_h * aspect].min
        map_h = map_w / aspect
        @map = { x: MARGIN, y: top, w: map_w, h: map_h, size: [map_w, map_h].min }
        @panel_x = (MARGIN * 2) + map_w

        draw_banner(ctx, width)
        draw_map(ctx)
        states = @track.states_at(@time)
        draw_trails(ctx) if @trails
        draw_heroes(ctx, states)
        draw_panel(ctx, states, height)
        draw_scoreboard(ctx, states, width, height) if @scoreboard
      end

      # Match rating (average rank of the lobby) and match summary.
      def draw_banner(ctx, width)
        x = MARGIN
        y = MARGIN
        tier = @rating&.dig("avg_rank_tier")
        if tier
          medal = MatchRating.medal(tier)
          color = MatchRating.medal_color(tier) || TEXT
          icon_y = y + (ICON_SIZE / 2)
          medal_pic, stars_pic = @rank_icons&.for_tier(tier)
          if medal_pic
            medal_pic.draw(ctx, x, y - 2, ICON_SIZE, ICON_SIZE)
            stars_pic&.draw(ctx, x, y - 2, ICON_SIZE, ICON_SIZE)
            x += ICON_SIZE + 10
          end
          text(ctx, medal, x, icon_y - 17, color, size: 14, bold: true)
          ranked = @rating["num_rank_tier"]
          detail = "average rank · tier #{tier}#{ranked ? " · #{ranked}/10 ranked" : ""}"
          text(ctx, detail, x, icon_y + 2, DIM_TEXT, size: 10)
          x += [measure(medal, size: 14, bold: true), measure(detail, size: 10)].max + 28
        else
          detail = "Rank unknown (match not in #{MatchRating::FILE_NAME})"
          text(ctx, detail, x, y + (ICON_SIZE / 2) - 7, DIM_TEXT, size: 10)
          x += measure(detail, size: 10) + 24
        end
        summary = MatchRating.summary(@rating, @track.meta)
        return if summary.empty?

        summary = fit(summary, width - x - MARGIN, size: 11, bold: true)
        text(ctx, summary, x, y + (ICON_SIZE / 2) - 9, TEXT, size: 12, bold: true) if summary
      end

      # World (x, y) -> area pixels. North (+y) is up.
      def to_screen(x, y)
        m = @map
        b = @bounds
        [m[:x] + ((x - b[:left]) / (b[:right] - b[:left]) * m[:w]),
         m[:y] + ((b[:top] - y) / (b[:top] - b[:bottom]) * m[:h])]
      end

      def draw_map(ctx)
        m = @map
        fill_rect(ctx, m[:x], m[:y], m[:w], m[:h], MAP_BACKGROUND)
        if @map_image
          @map_image.draw(ctx, m[:x], m[:y], m[:w], m[:h], alpha: MAP_ALPHA)
          return
        end

        draw_density(ctx)

        [[RADIANT_BASE, TEAM_COLORS["radiant"]], [DIRE_BASE, TEAM_COLORS["dire"]]].each do |(bx, by), color|
          cx, cy = to_screen(bx, by)
          base = path { UI.draw_path_new_figure_with_arc(_1, cx, cy, m[:size] / 18.0, 0, 2 * Math::PI, 0) }
          fill(ctx, base, color, 0.25)
        end
      end

      MIN_VISITS = 2
      MAP_ALPHA = 0.8 # slightly dimmed so heroes stand out

      # Where heroes walked during the whole game: lanes, jungle paths, bases.
      def draw_density(ctx)
        grid = @track.grid
        return if grid.empty?

        # ignore cells visited only in passing; scale the rest by sqrt so
        # lanes stand out without hiding jungle paths
        busy = grid.select { |_, n| n >= MIN_VISITS }
        return if busy.empty?

        max = Math.sqrt(busy.values.max)
        cell_w = @map[:w] / @track.grid_size.to_f
        cell_h = @map[:h] / @track.grid_size.to_f
        levels = Array.new(5) { [] }
        busy.each do |(cx, cy), n|
          level = ((Math.sqrt(n) / max) * 4.999).floor
          levels[level] << [cx, cy]
        end
        levels.each_with_index do |cells, level|
          next if cells.empty?

          p = path do |pp|
            cells.each do |cx, cy|
              x = @map[:x] + (cx * cell_w)
              y = @map[:y] + @map[:h] - ((cy + 1) * cell_h)
              UI.draw_path_add_rectangle(pp, x, y, cell_w + 0.5, cell_h + 0.5)
            end
          end
          fill(ctx, p, [0.62, 0.70, 0.50], 0.10 + (level * 0.12))
        end
      end

      def draw_trails(ctx)
        @track.heroes.each do |hero|
          seconds = hero.key == @highlight ? TRAIL_SECONDS * 4 : TRAIL_SECONDS
          points = @track.trail(hero.key, @time, seconds)
          next if points.size < 2

          p = path do |pp|
            UI.draw_path_new_figure(pp, *to_screen(*points.first))
            points.each_cons(2) do |(ax, ay), (bx, by)|
              # a jump (teleport, respawn, blink) starts a new line instead of crossing the map
              if Math.hypot(bx - ax, by - ay) > TRAIL_JUMP
                UI.draw_path_new_figure(pp, *to_screen(bx, by))
              else
                UI.draw_path_line_to(pp, *to_screen(bx, by))
              end
            end
          end
          stroke(ctx, p, slot_color(hero), hero.key == @highlight ? 0.9 : 0.45, hero.key == @highlight ? 3 : 2)
        end
      end

      def draw_heroes(ctx, states)
        radius = [@map[:size] / 45.0, 12].max
        # dead heroes first, highlighted hero last (on top)
        order = @track.heroes.sort_by { |h| [states[h.key]&.alive ? 1 : 0, h.key == @highlight ? 1 : 0] }
        order.each do |hero|
          s = states[hero.key] or next
          x, y = to_screen(s.x, s.y)
          r = hero.key == @highlight ? radius * 1.5 : radius

          icon = @hero_icons&.for_hero(hero.hero)
          if s.alive
            ring = path { UI.draw_path_new_figure_with_arc(_1, x, y, r + 2.5, 0, 2 * Math::PI, 0) }
            fill(ctx, ring, TEAM_COLORS.fetch(hero.team, TEXT), 1.0)
            inner = path { UI.draw_path_new_figure_with_arc(_1, x, y, r, 0, 2 * Math::PI, 0) }
            if icon
              fill(ctx, inner, BACKGROUND, 1.0)
              icon.draw(ctx, x - r, y - r, r * 2, r * 2)
            else
              fill(ctx, inner, slot_color(hero), 1.0)
              text(ctx, hero.short, x + r + 4, y - 4, TEXT, size: 11, bold: true)
            end
            bw = [r * 4.5, 30].max
            bx = x - (bw / 2)
            by = y - r - 13
            bar(ctx, bx, by, bw, 5, fraction(s.health, s.max_health), HP_COLORS.fetch(hero.team, TEXT))
            bar(ctx, bx, by + 6, bw, 3, fraction(s.mana, s.max_mana), MANA_COLOR)
          else
            icon&.draw(ctx, x - r, y - r, r * 2, r * 2, alpha: 0.4)
            cross = path do |p|
              UI.draw_path_new_figure(p, x - r, y - r)
              UI.draw_path_line_to(p, x + r, y + r)
              UI.draw_path_new_figure(p, x + r, y - r)
              UI.draw_path_line_to(p, x - r, y + r)
            end
            stroke(ctx, cross, icon ? [0.9, 0.2, 0.2] : slot_color(hero), icon ? 0.9 : 0.6, 2)
          end
        end
      end

      def draw_panel(ctx, states, height)
        x = @panel_x
        y = @map[:y]
        @rows = []
        teams = @track.heroes.map(&:team).uniq.size
        avail = height - y - MARGIN
        @row_mode, @row_height = ROW_HEIGHTS.find do |_, h|
          (teams * 38) + (@track.heroes.size * h) + HINT_HEIGHT <= avail
        end || ROW_HEIGHTS.to_a.last
        %w[radiant dire].each do |team|
          heroes = @track.heroes.select { _1.team == team }
          next if heroes.empty?

          text(ctx, team.capitalize, x, y, TEAM_COLORS[team], size: 14, bold: true)
          draw_team_totals(ctx, heroes, states, x + 90, y + 3)
          y += 26
          heroes.each do |hero|
            draw_row(ctx, hero, states[hero.key], x, y)
            @rows << [y - 2, y + @row_height - 4, hero.key]
            y += @row_height
          end
          y += 12
        end
        return if y > height - HINT_HEIGHT

        hint = "Space: play/pause   ←/→: seek 10 s   S: scoreboard\nClick a hero to highlight it"
        text(ctx, hint, x, height - HINT_HEIGHT, DIM_TEXT, size: 10)
      end

      def draw_row(ctx, hero, state, x, y)
        if hero.key == @highlight
          fill_rect(ctx, x - 6, y - 3, PANEL_WIDTH, @row_height - 2, [0.22, 0.24, 0.30])
        end
        icon = @hero_icons&.for_hero(hero.hero)
        if icon
          icon.draw(ctx, x - 4, y + 1, 26, 26, alpha: state&.alive == false ? 0.35 : 1.0)
        else
          swatch = path { UI.draw_path_new_figure_with_arc(_1, x + 7, y + 13, 7, 0, 2 * Math::PI, 0) }
          fill(ctx, swatch, slot_color(hero), state&.alive == false ? 0.35 : 1.0)
        end

        bx = x + 170
        bw = PANEL_WIDTH - 182
        name_w = bx - (x + 22) - 8
        text(ctx, fit(hero.name, name_w, size: 11, bold: true), x + 22, y, TEXT, size: 11, bold: true)
        level = state&.level ? "  ·  Lv #{state.level}" : ""
        player = fit(hero.player, name_w - measure(level, size: 10), size: 10) || ""
        text(ctx, player + level, x + 22, y + 16, DIM_TEXT, size: 10)
        draw_stats(ctx, state&.stats, x, y + 33, line_count: @row_mode == :full ? 2 : 1) unless @row_mode == :minimal

        if state.nil? || !state.alive
          bar(ctx, bx, y + 1, bw, 13, 0, HP_COLORS.fetch(hero.team, TEXT), state ? "dead" : "-",
              label_color: [0.9, 0.4, 0.4])
          bar(ctx, bx, y + 17, bw, 11, 0, MANA_COLOR)
          return
        end
        bar(ctx, bx, y + 1, bw, 13, fraction(state.health, state.max_health), HP_COLORS.fetch(hero.team, TEXT),
            state.max_health ? "#{state.health} / #{state.max_health}" : state.health.to_s)
        bar(ctx, bx, y + 17, bw, 11, fraction(state.mana, state.max_mana), MANA_COLOR,
            state.max_mana ? "#{state.mana} / #{state.max_mana}" : nil)
      end

      # [title, width, value proc, colour]; columns at the end are dropped first
      # when the window is narrow (Player and Tower dmg first).
      SCOREBOARD_COLUMNS = [
        ["Hero", 170, ->(h, _s, _v) { h.name }, nil],
        ["Lv", 34, ->(_h, s, _v) { s.level&.to_s || "-" }, nil],
        ["K/D/A", 74, ->(_h, s, _v) { s.stats[:kills] ? "#{s.stats[:kills]}/#{s.stats[:deaths]}/#{s.stats[:assists]}" : "-" }, nil],
        ["LH/DN", 70, ->(_h, s, _v) { "#{s.stats[:last_hits] || "-"}/#{s.stats[:denies] || "-"}" }, nil],
        ["NW", 62, ->(_h, s, v) { v.send(:short_number, s.stats[:net_worth]) }, :gold],
        ["GPM", 50, ->(_h, s, v) { v.send(:per_minute, s.stats[:earned_gold]) }, nil],
        ["XPM", 50, ->(_h, s, v) { v.send(:per_minute, s.stats[:earned_xp]) }, nil],
        ["Hero dmg", 72, ->(_h, s, v) { v.send(:short_number, s.stats[:hero_damage]) }, nil],
        ["Player", 140, ->(h, _s, _v) { h.player }, :dim],
        ["Tower dmg", 76, ->(_h, s, v) { v.send(:short_number, s.stats[:tower_damage]) }, nil]
      ].freeze
      SCOREBOARD_ROW = 24

      # Full scoreboard table over the map and panel.
      def draw_scoreboard(ctx, states, width, height)
        x0 = MARGIN
        y0 = @map[:y]
        w = width - (MARGIN * 2)
        h = height - y0 - MARGIN
        fill_rect(ctx, x0, y0, w, h, BACKGROUND, 1.0)

        columns = SCOREBOARD_COLUMNS.dup
        columns.pop while columns.size > 4 && (columns.sum { _1[1] } + 30) > w

        # column titles once at the top
        y = y0 + 8
        x = x0 + 12
        columns.each do |title, col_w|
          text(ctx, title, x, y, DIM_TEXT, size: 10)
          x += col_w
        end
        y += SCOREBOARD_ROW - 4

        %w[radiant dire].each do |team|
          heroes = @track.heroes.select { _1.team == team }
          next if heroes.empty?

          text(ctx, team.capitalize, x0 + 12, y, TEAM_COLORS[team], size: 13, bold: true)
          draw_team_totals(ctx, heroes, states, x0 + 12 + measure(team.capitalize, size: 13, bold: true) + 16, y + 2)
          y += SCOREBOARD_ROW

          heroes.each do |hero|
            state = states[hero.key]
            if hero.key == @highlight
              fill_rect(ctx, x0 + 4, y - 3, w - 8, SCOREBOARD_ROW - 2, [0.22, 0.24, 0.30])
            end
            x = x0 + 12
            icon = @hero_icons&.for_hero(hero.hero)
            icon&.draw(ctx, x, y - 1, 18, 18, alpha: state&.alive == false ? 0.35 : 1.0)
            columns.each_with_index do |(_, col_w, value, style), i|
              str = state&.stats ? value.(hero, state, self).to_s : "-"
              color = case style
                      when :gold then GOLD_COLOR
                      when :dim then DIM_TEXT
                      else state&.alive == false && i.zero? ? [0.9, 0.4, 0.4] : TEXT
                      end
              tx = i.zero? ? x + 24 : x
              avail = i.zero? ? col_w - 30 : col_w - 6
              str = fit(str, avail, size: 11, bold: i.zero?) || ""
              text(ctx, str, tx, y, color, size: 11, bold: i.zero? || style == :gold)
              x += col_w
            end
            y += SCOREBOARD_ROW
            break if y > y0 + h - SCOREBOARD_ROW
          end
          y += 10
        end
      end

      def per_minute(value)
        minutes = @time / 60.0
        value && minutes >= 1 ? (value / minutes).round.to_s : "-"
      end

      # Two lines of scoreboard numbers under a panel row.
      def draw_stats(ctx, stats, x, y, line_count: 2)
        return unless stats

        s = stats
        per_min = method(:per_minute)
        kda = s[:kills] ? "#{s[:kills]}/#{s[:deaths]}/#{s[:assists]}" : "-"
        lines = [
          [["K/D/A", kda, TEXT], ["LH/DN", "#{s[:last_hits] || "-"}/#{s[:denies] || "-"}", TEXT],
           ["NW", short_number(s[:net_worth]), GOLD_COLOR]],
          [["GPM", per_min.(s[:earned_gold]), TEXT], ["XPM", per_min.(s[:earned_xp]), TEXT],
           ["DMG", short_number(s[:hero_damage]), TEXT]]
        ]
        lines.first(line_count).each_with_index do |columns, row|
          columns.each_with_index do |(label, value, color), col|
            cx = x + STAT_COLUMNS[col]
            cy = y + (row * 15)
            text(ctx, label, cx, cy, DIM_TEXT, size: 9)
            text(ctx, value, cx + measure(label, size: 9) + 5, cy - 1, color, size: 10, bold: true)
          end
        end
      end

      def draw_team_totals(ctx, heroes, states, x, y)
        stats = heroes.filter_map { states[_1.key]&.stats }
        return if stats.empty?

        kills = stats.sum { _1[:kills].to_i }
        worth = stats.sum { _1[:net_worth].to_i }
        text(ctx, "#{kills} kills", x, y, TEXT, size: 10, bold: true)
        label = "NW #{short_number(worth)}"
        text(ctx, label, x + measure("#{kills} kills", size: 10, bold: true) + 14, y, GOLD_COLOR, size: 10, bold: true)
      end

      # 10755 -> "10.8k"
      def short_number(value)
        return "-" unless value
        return value.to_s if value < 1000

        format("%.1fk", value / 1000.0)
      end

      def fraction(value, max)
        return 0.0 unless value && max&.positive?

        (value.to_f / max).clamp(0.0, 1.0)
      end

      # A filled bar with an optional centred label.
      def bar(ctx, x, y, w, h, frac, color, label = nil, label_color: TEXT)
        fill_rect(ctx, x - 1, y - 1, w + 2, h + 2, BAR_BACKGROUND, 0.85)
        fill_rect(ctx, x, y, w * frac, h, color) if frac.positive?
        return unless label

        size = h >= 12 ? 9 : 8
        lw, lh = measure_both(label, size: size, bold: true)
        text(ctx, label, x + ((w - lw) / 2), y + ((h - lh) / 2), label_color, size: size, bold: true)
      end

      def slot_color(hero) = SLOT_COLORS[hero.slot % SLOT_COLORS.size]
    end
  end
end

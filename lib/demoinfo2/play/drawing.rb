# frozen_string_literal: true

require "libui"
require "fiddle"

module Demoinfo2
  module Play
    # LibUI drawing helpers shared by the replay viewer and the heatmap viewer:
    # paths, fills, strokes, text with measuring and truncation.
    module Drawing
      UI = LibUI
      TEXT_DEFAULT = [0.92, 0.92, 0.92].freeze

      # --- LibUI drawing helpers ------------------------------------------------

      def path
        p = UI.draw_new_path(0) # winding fill
        yield p
        UI.draw_path_end(p)
        p
      end

      def brush(color, alpha)
        b = UI::FFI::DrawBrush.malloc
        b.to_ptr.free = Fiddle::RUBY_FREE
        b.Type = 0 # solid
        b.R, b.G, b.B = color
        b.A = alpha
        b
      end

      def fill(ctx, p, color, alpha)
        UI.draw_fill(ctx, p, brush(color, alpha))
        UI.draw_free_path(p)
      end

      def fill_rect(ctx, x, y, w, h, color, alpha = 1.0)
        fill(ctx, path { UI.draw_path_add_rectangle(_1, x, y, w, h) }, color, alpha)
      end

      def stroke(ctx, p, color, alpha, thickness, cap: 1)
        sp = UI::FFI::DrawStrokeParams.malloc
        sp.to_ptr.free = Fiddle::RUBY_FREE
        sp.Cap = cap # 0 flat, 1 round
        sp.Join = 1 # round
        sp.Thickness = thickness
        sp.MiterLimit = 10.0
        sp.Dashes = nil
        sp.NumDashes = 0
        sp.DashPhase = 0
        UI.draw_stroke(ctx, p, brush(color, alpha), sp)
        UI.draw_free_path(p)
      end

      FONT_FAMILY = Fiddle::Pointer["sans-serif"]

      def text(ctx, str, x, y, color, size: 11, bold: false)
        layout, astr = text_layout(str, color, size, bold)
        UI.draw_text(ctx, layout, x, y)
        UI.draw_free_text_layout(layout)
        UI.free_attributed_string(astr)
      end

      # [width, height] of a string, cached.
      def measure_both(str, size: 11, bold: false)
        (@measures ||= {})[[str, size, bold]] ||= begin
          layout, astr = text_layout(str, TEXT_DEFAULT, size, bold)
          w = Fiddle::Pointer.malloc(Fiddle::SIZEOF_DOUBLE, Fiddle::RUBY_FREE)
          h = Fiddle::Pointer.malloc(Fiddle::SIZEOF_DOUBLE, Fiddle::RUBY_FREE)
          UI.draw_text_layout_extents(layout, w, h)
          UI.draw_free_text_layout(layout)
          UI.free_attributed_string(astr)
          [w[0, 8].unpack1("d"), h[0, 8].unpack1("d")]
        end
      end

      def measure(str, size: 11, bold: false) = measure_both(str, size: size, bold: bold)[0]

      # +str+ shortened with "…" to fit +max_width+ pixels (nil if nothing fits).
      def fit(str, max_width, size: 11, bold: false)
        return str if measure(str, size: size, bold: bold) <= max_width

        chars = str.chars
        while chars.size > 1
          chars.pop
          candidate = "#{chars.join.rstrip}…"
          return candidate if measure(candidate, size: size, bold: bold) <= max_width
        end
        nil
      end

      def text_layout(str, color, size, bold)
        astr = UI.new_attributed_string(str)
        UI.attributed_string_set_attribute(astr, UI.new_color_attribute(*color, 1.0), 0, str.bytesize)
        font = UI::FFI::FontDescriptor.malloc
        font.to_ptr.free = Fiddle::RUBY_FREE
        font.Family = FONT_FAMILY
        font.Size = size
        font.Weight = bold ? 700 : 400
        font.Italic = 0
        font.Stretch = 4
        params = UI::FFI::DrawTextLayoutParams.malloc
        params.to_ptr.free = Fiddle::RUBY_FREE
        params.String = astr
        params.DefaultFont = font
        params.Width = -1 # no wrapping
        params.Align = 0
        [UI.draw_new_text_layout(params), astr]
      end
    end
  end
end

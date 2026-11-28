# frozen_string_literal: true

require "fiddle"

module Demoinfo2
  module Play
    # Minimal cairo binding. LibUI can't draw bitmaps in an area, but on Linux
    # its draw context wraps a cairo context (struct uiDrawContext { cairo_t *cr;
    # ... }), so pictures are painted with cairo directly.
    module Cairo
      class Error < StandardError; end

      FORMAT_ARGB32 = 0
      FILTER_GOOD = 1
      V = Fiddle::TYPE_VOIDP
      I = Fiddle::TYPE_INT
      D = Fiddle::TYPE_DOUBLE
      FUNCTIONS = {
        image_surface_create_for_data: [[V, I, I, I, I], V],
        image_surface_create_from_png: [[V], V],
        image_surface_create: [[I, I, I], V],
        image_surface_get_width: [[V], I],
        image_surface_get_height: [[V], I],
        surface_status: [[V], I],
        surface_destroy: [[V], Fiddle::TYPE_VOID],
        create: [[V], V],
        destroy: [[V], Fiddle::TYPE_VOID],
        save: [[V], Fiddle::TYPE_VOID],
        restore: [[V], Fiddle::TYPE_VOID],
        rectangle: [[V, D, D, D, D], Fiddle::TYPE_VOID],
        clip: [[V], Fiddle::TYPE_VOID],
        scale: [[V, D, D], Fiddle::TYPE_VOID],
        set_source_surface: [[V, V, D, D], Fiddle::TYPE_VOID],
        get_source: [[V], V],
        pattern_set_filter: [[V, I], Fiddle::TYPE_VOID],
        paint_with_alpha: [[V, D], Fiddle::TYPE_VOID]
      }.freeze

      def self.lib
        @lib ||= begin
          handle = Fiddle.dlopen("libcairo.so.2")
          Module.new.tap do |m|
            FUNCTIONS.each do |name, (args, ret)|
              fn = Fiddle::Function.new(handle["cairo_#{name}"], args, ret)
              m.define_singleton_method(name) { |*a| fn.call(*a) }
            end
          end
        end
      rescue Fiddle::DLError => e
        raise Error, "pictures need cairo (Linux/GTK): #{e.message}"
      end

      # The cairo_t behind a LibUI draw context.
      def self.context(ui_context)
        Fiddle::Pointer.new(ui_context.to_i)[0, Fiddle::SIZEOF_VOIDP].unpack1("J")
      end

      # A cairo image surface that can be painted into a LibUI area.
      class Picture
        attr_reader :width, :height

        # +keep+: Ruby objects the surface's memory depends on.
        def initialize(surface, keep: nil)
          lib = Cairo.lib
          raise Error, "cairo could not create the image" unless lib.surface_status(surface).zero?

          @surface = surface
          @keep = keep
          @width = lib.image_surface_get_width(surface)
          @height = lib.image_surface_get_height(surface)
        end

        def self.from_png(path)
          new(Cairo.lib.image_surface_create_from_png(path.to_s))
        end

        # Opaque BGRA pixels (cairo ARGB32 on little-endian).
        def self.from_bgra(pixels, width, height)
          ptr = Fiddle::Pointer[pixels]
          new(Cairo.lib.image_surface_create_for_data(ptr, FORMAT_ARGB32, width, height, width * 4),
              keep: pixels)
        end

        # Paints the picture into (x, y, w, h). It is rescaled only when the
        # size changes; frames just copy the scaled copy.
        def draw(ui_context, x, y, w, h, alpha: 1.0)
          lib = Cairo.lib
          cr = Cairo.context(ui_context)
          scaled = scaled_surface(w.round, h.round)
          lib.save(cr)
          lib.rectangle(cr, x, y, w, h)
          lib.clip(cr)
          lib.set_source_surface(cr, scaled, x.round.to_f, y.round.to_f)
          lib.paint_with_alpha(cr, alpha)
          lib.restore(cr)
        end

        private

        def scaled_surface(w, h)
          return @scaled if @scaled_size == [w, h]

          lib = Cairo.lib
          lib.surface_destroy(@scaled) if @scaled
          @scaled = lib.image_surface_create(FORMAT_ARGB32, w, h)
          cr = lib.create(@scaled)
          lib.scale(cr, w / @width.to_f, h / @height.to_f)
          lib.set_source_surface(cr, @surface, 0.0, 0.0)
          lib.pattern_set_filter(lib.get_source(cr), FILTER_GOOD)
          lib.paint_with_alpha(cr, 1.0)
          lib.destroy(cr)
          @scaled_size = [w, h]
          @scaled
        end
      end
    end
  end
end

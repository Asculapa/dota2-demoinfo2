# frozen_string_literal: true

require_relative "cairo"

module Demoinfo2
  module Play
    # A map picture drawn behind the heroes (decoded with ImageMagick, painted
    # with cairo).
    class MapImage
      Error = Cairo::Error

      # World rectangle covered by Game_map_7.42.jpg (8910x8422), calibrated on
      # the two fountains: their entities sit at (-7456, -6938) and (7152, 6592);
      # in the image they are at (883, 7655) and (7590, 1420). The x and y
      # scales agree within 0.4 %, and towers, barracks, ancients, shrines,
      # lotus pools and camps from a replay all land on their drawings.
      BOUNDS_7_42 = { left: -9379.3, right: 10_027.0, bottom: -8602.4, top: 9673.4 }.freeze
      DEFAULT_PATH = File.expand_path("../../../assets/Game_map_7.42.jpg", __dir__)

      # Map picture used when none is given: $DOTA2_MAP, else the one shipped
      # in assets/.
      def self.default_path
        ENV.fetch("DOTA2_MAP") { File.exist?(DEFAULT_PATH) ? DEFAULT_PATH : nil }
      end

      MAX_WIDTH = 2048 # decoded resolution; cairo scales it to the window

      attr_reader :bounds

      def initialize(path, bounds: BOUNDS_7_42)
        raise Error, "map image not found: #{path}" unless File.file?(path)

        @bounds = bounds
        pixels, width, height = decode(path)
        @picture = Cairo::Picture.from_bgra(pixels, width, height)
      end

      def width = @picture.width
      def height = @picture.height
      def aspect = (@bounds[:right] - @bounds[:left]) / (@bounds[:top] - @bounds[:bottom])

      def draw(ui_context, x, y, w, h, alpha: 1.0)
        @picture.draw(ui_context, x, y, w, h, alpha: alpha)
      end

      private

      # Raw opaque BGRA, so no premultiplying is needed.
      def decode(path)
        info = IO.popen(["magick", "identify", "-format", "%w %h", "#{path}[0]"], err: File::NULL, &:read)
        raise Error, "ImageMagick (magick) could not read #{path}" unless $?.success?

        src_w, src_h = info.split.map(&:to_i)
        w = [src_w, MAX_WIDTH].min
        h = (src_h * w / src_w.to_f).round
        data = IO.popen(["magick", "#{path}[0]", "-resize", "#{w}x#{h}!", "-alpha", "off",
                         "-alpha", "opaque", "-depth", "8", "bgra:-"], "rb", err: File::NULL, &:read)
        raise Error, "ImageMagick failed to decode #{path}" unless $?.success? && data.bytesize == w * h * 4

        [data, w, h]
      rescue Errno::ENOENT
        raise Error, "ImageMagick (magick) is needed to load map images"
      end
    end
  end
end

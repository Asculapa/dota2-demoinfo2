# frozen_string_literal: true

require "fileutils"
require "net/http"
require "openssl"
require "uri"
require_relative "cairo"

module Demoinfo2
  module Play
    # PNG pictures from the game (rank medals, hero icons). They are Valve's
    # artwork, so they are not in this repository: they are read from a
    # directory you provide, or downloaded once into ~/.cache/demoinfo2/<kind>.
    class AssetCache
      PNG_SIGNATURE = "\x89PNG\r\n\x1A\n".b

      # +kind+: cache subdirectory; +base_url+: where "<name>" is downloaded
      # from; +dir+: use only this directory (no downloads).
      def initialize(kind:, base_url:, dir: nil)
        @base_url = base_url
        @dir = dir
        @cache_dir = File.join(self.class.cache_root, kind)
        @pictures = {}
      end

      def self.cache_root
        base = ENV["XDG_CACHE_HOME"].to_s.empty? ? File.join(Dir.home, ".cache") : ENV["XDG_CACHE_HOME"]
        File.join(base, "demoinfo2")
      end

      # Cairo::Picture for +name+ (e.g. "sven.png"), or nil if unavailable.
      def picture(name)
        return @pictures[name] if @pictures.key?(name)

        path = @dir ? File.join(@dir, name) : cached(name)
        @pictures[name] = path && File.file?(path) ? Cairo::Picture.from_png(path) : nil
      rescue Cairo::Error => e
        warn "#{name}: #{e.message}"
        @pictures[name] = nil
      end

      private

      def cached(name)
        path = File.join(@cache_dir, name)
        return path if File.file?(path)

        download(name, path)
      end

      def download(name, path)
        res = Net::HTTP.get_response(URI("#{@base_url}#{name}"))
        unless res.is_a?(Net::HTTPSuccess) && res.body.b.start_with?(PNG_SIGNATURE)
          warn "Could not download #{@base_url}#{name} (HTTP #{res.code})"
          return nil
        end

        FileUtils.mkdir_p(@cache_dir)
        tmp = "#{path}.tmp"
        File.binwrite(tmp, res.body)
        File.rename(tmp, path)
        path
      rescue SocketError, SystemCallError, Net::OpenTimeout, Net::ReadTimeout, OpenSSL::SSL::SSLError => e
        warn "Could not download #{name}: #{e.message}"
        nil
      end
    end

    # Rank medals: rank_icon_<0-8>.png plus a rank_star_<1-5>.png overlay of the
    # same size, from OpenDota's public assets.
    class RankIcons
      BASE_URL = "https://www.opendota.com/assets/images/dota2/rank_icons/"

      def initialize(dir: nil)
        @assets = AssetCache.new(kind: "rank_icons", base_url: BASE_URL, dir: dir)
      end

      # [medal Picture, stars Picture or nil] for a rank tier such as 75, or
      # nil when the medal picture isn't available.
      def for_tier(rank_tier)
        medal = rank_tier.to_i / 10
        stars = rank_tier.to_i % 10
        icon = @assets.picture("rank_icon_#{medal}.png") or return nil
        star = stars.positive? && medal < 8 ? @assets.picture("rank_star_#{stars}.png") : nil
        [icon, star]
      end
    end

    # Hero minimap icons (32x32): <name>.png where name is the hero's internal
    # name without "npc_dota_hero_", from Steam's Dota 2 CDN.
    class HeroIcons
      BASE_URL = "https://cdn.cloudflare.steamstatic.com/apps/dota2/images/dota_react/heroes/icons/"

      def initialize(dir: nil)
        @assets = AssetCache.new(kind: "hero_icons", base_url: BASE_URL, dir: dir)
      end

      # Picture for "npc_dota_hero_templar_assassin", or nil.
      def for_hero(npc_name)
        name = npc_name.to_s.delete_prefix("npc_dota_hero_")
        return nil if name.empty? || name.match?(/[^a-z0-9_]/)

        @assets.picture("#{name}.png")
      end

      # Loads (downloading if needed) every hero's icon up front.
      def preload(npc_names) = npc_names.each { for_hero(_1) }
    end
  end
end

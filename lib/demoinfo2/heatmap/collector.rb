# frozen_string_literal: true

require "fileutils"
require "json"
require "net/http"
require "openssl"
require "uri"
require "zlib"

module Demoinfo2
  module Heatmap
    # Downloads replays and keeps only what the heatmap needs: one sample per
    # second for every hero from +min_time+ on, plus the map's landmarks.
    # Replays are deleted right after decoding, so disk use stays small.
    #
    # Resumable: finished matches are files in <dir>/samples, failures are
    # logged in <dir>/failed.jsonl, and the candidate lists are saved, so
    # running it again continues where it stopped.
    class Collector
      API = "https://api.opendota.com/api"
      SAMPLE_VERSION = 1

      Candidate = Struct.new(:match_id, :source, :row)

      def initialize(dir:, ta_file:, ta_count:, any_count:, workers:, min_time:, api_key: nil, log: $stderr)
        @dir = dir
        @ta_file = ta_file
        @targets = { "ta" => ta_count, "any" => any_count }
        @workers = workers
        @min_time = min_time
        @api_key = api_key
        @log = log
        @api_delay = api_key ? 0.2 : 1.1 # free tier: 60 requests/minute
        @last_api = 0.0
        FileUtils.mkdir_p([samples_dir, tmp_dir])
      end

      def samples_dir = File.join(@dir, "samples")
      def tmp_dir = File.join(@dir, "tmp")
      def failed_path = File.join(@dir, "failed.jsonl")

      def run
        done = completed
        failed = failed_ids
        say "#{done.size} matches already collected, #{failed.size} failed earlier"

        queues = { "ta" => ta_candidates, "any" => any_candidates(done.size) }
        counts = Hash.new(0)
        done.each_value { |src| counts[src] += 1 }

        running = {}
        started = Time.now
        loop do
          reap(running, counts, block: running.size >= @workers)
          source = next_source(queues, counts, running)
          break if source.nil? && running.empty?

          if source.nil?
            reap(running, counts, block: true)
            next
          end

          candidate = queues[source].shift
          next if done.key?(candidate.match_id) || failed.include?(candidate.match_id)

          url = replay_url(candidate.match_id)
          unless url
            fail_match(candidate, "no replay_url from OpenDota")
            failed << candidate.match_id
            next
          end

          pid = fork { exit(process(candidate, url) ? 0 : 1) }
          running[pid] = [candidate, Time.now]
        end

        say format("finished: %s in %.1f min", counts.map { "#{_1} #{_2}" }.join(", "), (Time.now - started) / 60)
      ensure
        running&.each_key { |pid| Process.kill("TERM", pid) rescue nil } # rubocop:disable Style/RescueModifier
      end

      private

      def say(msg) = @log.puts("[#{Time.now.strftime("%H:%M:%S")}] #{msg}")

      # The source that is furthest behind its target and still has candidates.
      def next_source(queues, counts, running)
        in_flight = Hash.new(0)
        running.each_value { |c, _| in_flight[c.source] += 1 }
        open = @targets.keys.select { |s| counts[s] + in_flight[s] < @targets[s] && queues[s].any? }
        open.min_by { |s| (counts[s] + in_flight[s]).fdiv(@targets[s]) }
      end

      def reap(running, counts, block:)
        return if running.empty?

        until running.empty?
          pid, status = Process.wait2(-1, block ? 0 : Process::WNOHANG)
          return unless pid

          candidate, t0 = running.delete(pid)
          if status.success?
            counts[candidate.source] += 1
            say format("ok   %d (%s) in %ds  -  ta %d/%d, any %d/%d", candidate.match_id, candidate.source,
                       Time.now - t0, counts["ta"], @targets["ta"], counts["any"], @targets["any"])
          else
            say "fail #{candidate.match_id} (#{candidate.source}), see #{failed_path}"
          end
          block = false
        end
      end

      def completed
        Dir[File.join(samples_dir, "*.json.gz")].to_h do |path|
          source = Zlib::GzipReader.open(path) { |gz| JSON.parse(gz.read)["source"] } rescue "?" # rubocop:disable Style/RescueModifier
          [File.basename(path, ".json.gz").to_i, source]
        end
      end

      def failed_ids
        return [] unless File.exist?(failed_path)

        File.foreach(failed_path).map { JSON.parse(_1)["match_id"] }
      end

      def fail_match(candidate, reason)
        File.open(failed_path, "a") do |f|
          f.puts JSON.generate(match_id: candidate.match_id, source: candidate.source, reason: reason)
        end
      end

      # --- candidates -----------------------------------------------------------

      MIN_DURATION = 25 * 60 # need some game after 20:00

      # TA games from ta_matches.jsonl, long enough, in a fixed random order.
      def ta_candidates
        rows = File.foreach(@ta_file).map { JSON.parse(_1) }
        rows = rows.select { |r| r["duration"].to_i >= MIN_DURATION }
        rows.shuffle(random: Random.new(42)).map { |r| Candidate.new(r["match_id"], "ta", r) }
      end

      # Fresh ranked Divine+ games with any heroes, from OpenDota's public
      # matches; the list is saved so a resumed run uses the same games.
      def any_candidates(_)
        path = File.join(@dir, "candidates_any.jsonl")
        rows = File.exist?(path) ? File.foreach(path).map { JSON.parse(_1) } : []
        wanted = (@targets["any"] * 1.6).ceil
        if rows.size < wanted
          ta_ids = File.foreach(@ta_file).to_set { JSON.parse(_1)["match_id"] }
          seen = rows.to_set { _1["match_id"] }
          # Start below the newest TA game: the freshest public matches often
          # have no replay uploaded yet (HTTP 404).
          cursor = rows.map { _1["match_id"] }.min || ta_ids.max
          File.open(path, "a") do |out|
            while rows.size < wanted
              params = { min_rank: 73 }
              params[:less_than_match_id] = cursor if cursor
              batch = api("/publicMatches", params)
              break if batch.nil? || batch.empty?

              batch.each do |m|
                next unless m["lobby_type"] == 7 && m["duration"].to_i >= MIN_DURATION
                next if ta_ids.include?(m["match_id"]) || seen.include?(m["match_id"])

                seen << m["match_id"]
                rows << m
                out.puts JSON.generate(m)
              end
              cursor = batch.map { _1["match_id"] }.min
              say "public matches: #{rows.size}/#{wanted} candidates"
            end
          end
        end
        rows.map { |r| Candidate.new(r["match_id"], "any", r) }
      end

      # --- OpenDota ---------------------------------------------------------------

      def replay_url(match_id)
        m = api("/matches/#{match_id}")
        m && m["replay_url"]
      end

      def api(path, params = {})
        params = params.merge(api_key: @api_key) if @api_key
        uri = URI("#{API}#{path}")
        uri.query = URI.encode_www_form(params) unless params.empty?
        4.times do |attempt|
          wait = @api_delay - (Time.now.to_f - @last_api)
          sleep wait if wait.positive?
          @last_api = Time.now.to_f
          res = Net::HTTP.get_response(uri)
          case res
          when Net::HTTPSuccess then return JSON.parse(res.body)
          when Net::HTTPNotFound then return nil
          when Net::HTTPTooManyRequests
            pause = (res["Retry-After"] || (30 * (attempt + 1))).to_i
            say "OpenDota rate limit, waiting #{pause}s"
            sleep pause
          else
            sleep 5 * (attempt + 1)
          end
        rescue SocketError, SystemCallError, Net::OpenTimeout, Net::ReadTimeout, OpenSSL::SSL::SSLError => e
          say "OpenDota request failed (#{e.class}), retrying"
          sleep 5 * (attempt + 1)
        end
        nil
      end

      # --- one match (runs in a forked worker) -------------------------------------

      def process(candidate, url)
        bz2 = File.join(tmp_dir, "#{candidate.match_id}.download")
        dem = File.join(tmp_dir, "#{candidate.match_id}.dem")
        download(url, bz2)
        decompress(bz2, dem)
        File.delete(bz2)
        write_samples(candidate, dem)
        true
      rescue StandardError => e
        fail_match(candidate, "#{e.class}: #{e.message}"[0, 300])
        false
      ensure
        [bz2, dem].each { |p| File.delete(p) if p && File.exist?(p) }
      end

      # Valve serves replays as bzip2 or, for newer ones, Zstandard, whatever
      # the URL's extension says.
      def decompress(src, dest)
        magic = File.binread(src, 4).b
        if magic.start_with?("BZh")
          system("bzip2", "-dc", src, out: dest, exception: true)
        elsif magic == "\x28\xB5\x2F\xFD".b
          system("zstd", "-q", "-dc", src, out: dest, exception: true)
        elsif magic.start_with?("PBDE")
          File.rename(src, dest)
          FileUtils.touch(src)
        else
          raise "unknown replay compression (magic #{magic.unpack1("H*")})"
        end
      end

      def download(url, path)
        uri = URI(url)
        Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", read_timeout: 120) do |http|
          http.request_get(uri.request_uri) do |res|
            raise "replay download HTTP #{res.code} (replay probably expired)" unless res.is_a?(Net::HTTPSuccess)

            File.open(path, "wb") { |f| res.read_body { f.write(_1) } }
          end
        end
      end

      def write_samples(candidate, dem)
        Demoinfo2.load_format(Demoinfo2::SOURCE2)
        require_relative "../source2/hero_tracker"
        tracker = Source2::HeroTracker.new(dem, interval: 30, min_time: @min_time)
        rows = []
        tracker.each_sample { rows << _1 }
        raise "no hero samples after #{@min_time}s" if rows.empty?

        data = compact(candidate, tracker, rows)
        out = File.join(samples_dir, "#{candidate.match_id}.json.gz")
        Zlib::GzipWriter.open("#{out}.tmp") { |gz| gz.write(JSON.generate(data)) }
        File.rename("#{out}.tmp", out)
      end

      # Column-wise: one time axis, and x/y/alive arrays per hero (nil where a
      # hero had no sample).
      def compact(candidate, tracker, rows)
        ticks = rows.map { _1[:tick] }.uniq.sort
        index = ticks.each_with_index.to_h
        times = Array.new(ticks.size)
        heroes = {}
        rows.each do |r|
          i = index[r[:tick]]
          times[i] = r[:time]
          h = heroes[r[:steamid] || r[:player_slot]] ||= {
            hero: r[:hero], team: r[:team], slot: r[:player_slot],
            x: Array.new(ticks.size), y: Array.new(ticks.size), alive: Array.new(ticks.size)
          }
          h[:x][i] = r[:x]&.round
          h[:y][i] = r[:y]&.round
          h[:alive][i] = r[:alive] ? 1 : 0
        end
        {
          version: SAMPLE_VERSION, match_id: candidate.match_id, source: candidate.source,
          avg_rank_tier: candidate.row["avg_rank_tier"], duration: candidate.row["duration"],
          winner: tracker.match_info[:winner], interval_ticks: 30,
          landmarks: tracker.landmarks, time: times, heroes: heroes.values
        }
      end
    end
  end
end

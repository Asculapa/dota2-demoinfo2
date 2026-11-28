# frozen_string_literal: true

# The Source 2 .proto files are dumped from the game binaries and reference
# custom options whose definitions aren't included. protoc rejects them, so
# this strips those options in place. They don't affect the wire format.
#
# Usage: ruby proto/source2/sanitize.rb proto/source2/*.proto
UNKNOWN = %w[additional_includes boxed_type synthetic_default].freeze

ARGV.each do |path|
  src = File.read(path)
  out = src.gsub(/^\s*option\s+(#{UNKNOWN.join("|")})\s*=\s*[^;]*;\s*\n/, "")
  out = out.gsub(/\[([^\]]*)\]/) do
    opts = Regexp.last_match(1).split(/,(?=(?:[^"]*"[^"]*")*[^"]*\z)/)
                .reject { |o| o.strip.match?(/\A(#{UNKNOWN.join("|")})\s*=/) }
    opts.empty? ? "" : "[#{opts.join(",").strip}]"
  end
  out = out.gsub(/ +;/, ";")
  File.write(path, out) if out != src
end

# frozen_string_literal: true

module Demoinfo2
  # Pure-Ruby decoder for the raw (unframed) Snappy format, equivalent to
  # snappy::RawUncompress. See https://github.com/google/snappy/blob/main/format_description.txt
  module Snappy
    class Error < StandardError; end

    module_function

    # Returns the uncompressed length stored in the preamble, or nil if invalid.
    def uncompressed_length(src)
      len, _pos = read_varint(src, 0)
      len
    rescue Error
      nil
    end

    def decompress(src)
      src = src.b
      expected, pos = read_varint(src, 0)
      out = String.new(capacity: expected, encoding: Encoding::BINARY)
      size = src.bytesize

      while pos < size
        tag = src.getbyte(pos)
        pos += 1

        case tag & 0x03
        when 0 # literal
          len = tag >> 2
          if len >= 60
            extra = len - 59
            raise Error, "truncated literal length" if pos + extra > size

            len = 0
            extra.times { |i| len |= src.getbyte(pos + i) << (8 * i) }
            pos += extra
          end
          len += 1
          raise Error, "literal overruns input" if pos + len > size

          out << src.byteslice(pos, len)
          pos += len
          next
        when 1 # copy, 1-byte offset
          raise Error, "truncated copy" if pos + 1 > size

          len = ((tag >> 2) & 0x07) + 4
          offset = ((tag >> 5) << 8) | src.getbyte(pos)
          pos += 1
        when 2 # copy, 2-byte offset
          raise Error, "truncated copy" if pos + 2 > size

          len = (tag >> 2) + 1
          offset = src.getbyte(pos) | (src.getbyte(pos + 1) << 8)
          pos += 2
        else # copy, 4-byte offset
          raise Error, "truncated copy" if pos + 4 > size

          len = (tag >> 2) + 1
          offset = src.unpack1("V", offset: pos)
          pos += 4
        end

        raise Error, "bad copy offset" if offset.zero? || offset > out.bytesize

        start = out.bytesize - offset
        if offset >= len
          out << out.byteslice(start, len)
        else
          # Overlapping copy: the last `offset` bytes repeat with that period.
          pattern = out.byteslice(start, offset)
          out << (pattern * ((len / offset) + 1)).byteslice(0, len)
        end
        raise Error, "output exceeds declared length" if out.bytesize > expected
      end

      raise Error, "output shorter than declared length" unless out.bytesize == expected

      out
    end

    def read_varint(src, pos)
      result = 0
      shift = 0
      loop do
        raise Error, "truncated varint" if pos >= src.bytesize
        raise Error, "varint too long" if shift > 28

        b = src.getbyte(pos)
        pos += 1
        result |= (b & 0x7F) << shift
        return [result & 0xFFFFFFFF, pos] if b & 0x80 == 0

        shift += 7
      end
    end
  end
end

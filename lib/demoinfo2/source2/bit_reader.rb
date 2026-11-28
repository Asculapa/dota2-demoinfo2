# frozen_string_literal: true

module Demoinfo2
  module Source2
    # LSB-first bit reader for Source 2 data (packets, entity deltas, string
    # tables), where values are not byte-aligned. Bits are read through a
    # 64-bit little-endian window (String#unpack1 "Q<" at a byte offset), so
    # the buffer is padded with 8 zero bytes.
    #
    # Ported from dotabuff/manta reader.go (MIT).
    class BitReader
      class Error < StandardError; end

      MASKS = Array.new(65) { (1 << _1) - 1 }.freeze

      attr_reader :pos

      def initialize(data)
        @size = data.bytesize * 8
        @buf = data.b + ("\0" * 8)
        @pos = 0
      end

      def bits_left = @size - @pos

      def read_bits(n)
        raise Error, "read past end" if @pos + n > @size

        # n <= 56: the 64-bit window always covers it (bit offset is < 8).
        v = (@buf.unpack1("Q<", offset: @pos >> 3) >> (@pos & 7)) & MASKS[n]
        @pos += n
        v
      end

      def peek_bits(n)
        (@buf.unpack1("Q<", offset: @pos >> 3) >> (@pos & 7)) & MASKS[n]
      end

      def skip_bits(n)
        raise Error, "read past end" if @pos + n > @size

        @pos += n
      end

      def read_bool = read_bits(1) == 1

      def read_byte = read_bits(8)

      def read_bytes(n)
        raise Error, "read past end" if @pos + (n * 8) > @size

        if (@pos & 7).zero?
          out = @buf.byteslice(@pos >> 3, n)
        else
          # Unaligned: re-pack through a bit string (done in C).
          bits = @buf.byteslice(@pos >> 3, n + 1).unpack1("b*")
          out = [bits.byteslice(@pos & 7, n * 8)].pack("b*")
        end
        @pos += n * 8
        out
      end

      def read_bits_as_bytes(nbits)
        out = read_bytes(nbits / 8)
        rem = nbits % 8
        rem.positive? ? out + read_bits(rem).chr : out
      end

      def read_string
        out = +"".b
        while (b = read_byte) != 0
          out << b
        end
        out.force_encoding(Encoding::UTF_8)
      end

      # Valve's "UBitVar": 6 bits, the top two selecting how many more follow.
      def read_ubit_var
        value = read_bits(6)
        case value & 0x30
        when 0x10 then (value & 0x0F) | (read_bits(4) << 4)
        when 0x20 then (value & 0x0F) | (read_bits(8) << 4)
        when 0x30 then (value & 0x0F) | (read_bits(28) << 4)
        else value
        end
      end

      # Field-path variant: unary prefix selecting 2, 4, 10, 17 or 31 bits.
      def read_ubit_var_fp
        return read_bits(2) if read_bool
        return read_bits(4) if read_bool
        return read_bits(10) if read_bool
        return read_bits(17) if read_bool

        read_bits(31)
      end

      def read_var_uint32
        result = 0
        5.times do |i|
          b = read_byte
          result |= (b & 0x7F) << (7 * i)
          return result if b & 0x80 == 0
        end
        result & 0xFFFFFFFF
      end

      def read_var_int32
        ux = read_var_uint32
        ux.odd? ? -((ux >> 1) + 1) : ux >> 1
      end

      def read_var_uint64
        result = 0
        shift = 0
        loop do
          b = read_byte
          result |= (b & 0x7F) << shift
          return result & 0xFFFF_FFFF_FFFF_FFFF if b & 0x80 == 0

          shift += 7
          raise Error, "varint overflows uint64" if shift > 63
        end
      end

      def read_var_int64
        ux = read_var_uint64
        ux.odd? ? -((ux >> 1) + 1) : ux >> 1
      end

      def read_le_uint64 = read_bits(32) | (read_bits(32) << 32)

      def read_float32 = [read_bits(32)].pack("L<").unpack1("e")

      def read_coord
        int_flag = read_bits(1)
        frac_flag = read_bits(1)
        return 0.0 if int_flag.zero? && frac_flag.zero?

        negative = read_bool
        int_val = int_flag.zero? ? 0 : read_bits(14) + 1
        frac_val = frac_flag.zero? ? 0 : read_bits(5)
        value = int_val + (frac_val / 32.0)
        negative ? -value : value
      end

      def read_angle(n) = read_bits(n) * 360.0 / (1 << n)

      def read_normal
        negative = read_bool
        value = read_bits(11) * (1.0 / 2047.0)
        negative ? -value : value
      end

      def read_3bit_normal
        has_x = read_bool
        has_y = read_bool
        x = has_x ? read_normal : 0.0
        y = has_y ? read_normal : 0.0
        neg_z = read_bool
        sum = (x * x) + (y * y)
        z = sum < 1.0 ? Math.sqrt(1.0 - sum) : 0.0
        [x, y, neg_z ? -z : z]
      end
    end
  end
end

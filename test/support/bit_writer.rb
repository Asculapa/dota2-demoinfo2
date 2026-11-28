# frozen_string_literal: true

module Demoinfo2Test
  # Inverse of Source2::BitReader, for building packets.
  class BitWriter
    def initialize = @bits = +""
    def write_bits(value, n) = @bits << format("%0#{n}b", value).reverse
    def write_bytes(str) = @bits << str.unpack1("b*")

    def write_ubit_var(value)
      if value < 16 then write_bits(value, 6)
      elsif value < 256 then write_bits((value & 15) | 16, 6) && write_bits(value >> 4, 4)
      elsif value < 4096 then write_bits((value & 15) | 32, 6) && write_bits(value >> 4, 8)
      else write_bits((value & 15) | 48, 6) && write_bits(value >> 4, 28)
      end
    end

    def write_var_uint32(value)
      loop do
        b = value & 0x7F
        value >>= 7
        write_bits(value.zero? ? b : b | 0x80, 8)
        break if value.zero?
      end
    end

    def message(id, msg)
      data = msg.class.encode(msg)
      write_ubit_var(id)
      write_var_uint32(data.bytesize)
      write_bytes(data)
    end

    def to_s = [@bits + ("0" * ((8 - (@bits.size % 8)) % 8))].pack("b*")

    def write_bool(value) = write_bits(value ? 1 : 0, 1)

    def write_var_int32(value) = write_var_uint32(value.negative? ? (-value * 2) - 1 : value * 2)

    def write_string(str) = write_bytes("#{str}\0".b)

    def write_float32(value) = write_bits([value].pack("e").unpack1("L<"), 32)

    # Huffman code of a field-path op, as written to the stream.
    def write_fp_op(op)
      code = self.class.fp_codes.fetch(op)
      code.each_char { write_bits(_1.to_i, 1) }
    end

    def self.fp_codes
      @fp_codes ||= begin
        codes = {}
        walk = lambda do |node, prefix|
          [[Demoinfo2::Source2::FieldPath::LEFT[node], "0"], [Demoinfo2::Source2::FieldPath::RIGHT[node], "1"]].each do |child, bit|
            child.negative? ? codes[-child - 1] = prefix + bit : walk.(child, prefix + bit)
          end
        end
        walk.(0, "")
        codes
      end
    end
  end
end

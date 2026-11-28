# frozen_string_literal: true

module Demoinfo2
  module Source2
    # Decoder for Valve's quantized floats. The setup is done in float32 like
    # the engine, because the checks at the end decide whether extra flag bits
    # are present in the stream. Ported from dotabuff/manta quantizedfloat.go (MIT).
    class QuantizedFloat
      ROUNDDOWN = 1 << 0
      ROUNDUP = 1 << 1
      ENCODE_ZERO = 1 << 2
      ENCODE_INTEGERS = 1 << 3

      attr_reader :low, :high, :bitcount, :flags, :dec_mul

      def self.f32(x) = [x].pack("e").unpack1("e")

      def initialize(bit_count, flags, low_value, high_value)
        @bitcount = bit_count
        @low = f32(low_value || 0.0)
        @high = f32(high_value || 1.0)
        @flags = flags || 0
        @offset = 0.0
        validate_flags

        steps = 1 << @bitcount
        if (@flags & ROUNDDOWN) != 0
          range = f32(@high - @low)
          @offset = f32(range / steps)
          @high = f32(@high - @offset)
        elsif (@flags & ROUNDUP) != 0
          range = f32(@high - @low)
          @offset = f32(range / steps)
          @low = f32(@low + @offset)
        end

        if (@flags & ENCODE_INTEGERS) != 0
          delta = [f32(@high - @low), 1.0].max
          range2 = 1 << Math.log2(delta).ceil
          bc = @bitcount
          bc += 1 until (1 << bc) > range2
          if bc > @bitcount
            @bitcount = bc
            steps = 1 << @bitcount
          end
          @offset = f32(range2.to_f / steps)
          @high = f32(f32(@low + range2) - @offset)
        end

        assign_multipliers(steps)

        @flags &= ~ROUNDDOWN if (@flags & ROUNDDOWN) != 0 && quantize(@low) == @low
        @flags &= ~ROUNDUP if (@flags & ROUNDUP) != 0 && quantize(@high) == @high
        @flags &= ~ENCODE_ZERO if (@flags & ENCODE_ZERO) != 0 && quantize(0.0) == 0.0

        @range = f32(@high - @low)
      end

      def simple? = (@flags & (ROUNDDOWN | ROUNDUP | ENCODE_ZERO)).zero?

      def decode(r)
        return @low if (@flags & ROUNDDOWN) != 0 && r.read_bool
        return @high if (@flags & ROUNDUP) != 0 && r.read_bool
        return 0.0 if (@flags & ENCODE_ZERO) != 0 && r.read_bool

        @low + (@range * r.read_bits(@bitcount) * @dec_mul)
      end

      private

      def f32(x) = self.class.f32(x)

      def validate_flags
        return if @flags.zero?

        if (@low.zero? && (@flags & ROUNDDOWN) != 0) || (@high.zero? && (@flags & ROUNDUP) != 0)
          @flags &= ~ENCODE_ZERO
        end
        if @low.zero? && (@flags & ENCODE_ZERO) != 0
          @flags |= ROUNDDOWN
          @flags &= ~ENCODE_ZERO
        end
        if @high.zero? && (@flags & ENCODE_ZERO) != 0
          @flags |= ROUNDUP
          @flags &= ~ENCODE_ZERO
        end
        @flags &= ~ENCODE_ZERO if @low > 0.0 || @high < 0.0
        @flags &= ~(ROUNDUP | ROUNDDOWN | ENCODE_ZERO) if (@flags & ENCODE_INTEGERS) != 0
        return unless (@flags & (ROUNDDOWN | ROUNDUP)) == (ROUNDDOWN | ROUNDUP)

        raise ArgumentError, "roundup and rounddown are mutually exclusive"
      end

      def assign_multipliers(steps)
        range = f32(@high - @low)
        high = @bitcount == 32 ? 0xFFFFFFFE : (1 << @bitcount) - 1
        high_f = f32(high.to_f)
        high_mul = range.abs <= 0.0 ? high_f : f32(high_f / range)

        if f32(high_mul * range) > high_f || f32(high_mul * range) > high
          [0.9999, 0.99, 0.9, 0.8, 0.7].each do |mult|
            high_mul = f32(f32(high_f / range) * f32(mult))
            next if f32(high_mul * range) > high_f || f32(high_mul * range) > high

            break
          end
        end

        @high_low_mul = high_mul
        @dec_mul = f32(1.0 / f32((steps - 1).to_f))
        raise ArgumentError, "error computing high/low multiplier" if @high_low_mul.zero?
      end

      def quantize(val)
        return @low if val < @low
        return @high if val > @high

        i = f32(f32(val - @low) * @high_low_mul).to_i & 0xFFFFFFFF
        f32(@low + f32(f32(@high - @low) * f32(f32(i.to_f) * @dec_mul)))
      end
    end
  end
end

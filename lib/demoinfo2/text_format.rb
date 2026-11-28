# frozen_string_literal: true

module Demoinfo2
  # Renders a message in protobuf text format, matching the output of the C++
  # Message::DebugString() that the original tool printed.
  module TextFormat
    module_function

    def debug_string(msg)
      out = +""
      print_message(msg, out, 0)
      out
    end

    def print_message(msg, out, depth)
      indent = "  " * depth
      msg.class.descriptor.sort_by(&:number).each do |field|
        values =
          if field.label == :repeated
            field.get(msg).to_a
          elsif field.has_presence?
            field.has?(msg) ? [field.get(msg)] : []
          else
            value = field.get(msg)
            default?(field, value) ? [] : [value]
          end

        values.each do |value|
          if field.type == :message
            out << indent << field.name << " {\n"
            print_message(value, out, depth + 1)
            out << indent << "}\n"
          else
            out << indent << field.name << ": " << format_scalar(field, value) << "\n"
          end
        end
      end
    end

    def default?(field, value)
      case field.type
      when :string, :bytes then value.empty?
      when :bool then value == false
      when :enum then value == 0 || value == field.subtype.lookup_value(0)
      else value.zero?
      end
    end

    def format_scalar(field, value)
      case field.type
      when :string, :bytes then "\"#{escape(value)}\""
      when :bool   then value ? "true" : "false"
      when :float  then format_float(value, 6, 9, "f")
      when :double then format_float(value, 15, 17, "d")
      when :enum   then value.to_s
      else value.to_s
      end
    end

    # SimpleFtoa / SimpleDtoa: shortest of two precisions that round-trips.
    def format_float(value, short, long, pack)
      return "nan" if value.nan?
      return(value.positive? ? "inf" : "-inf") if value.infinite?

      str = format("%.#{short}g", value)
      [str.to_f].pack(pack) == [value].pack(pack) ? str : format("%.#{long}g", value)
    end

    ESCAPES = { 0x0A => "\\n", 0x0D => "\\r", 0x09 => "\\t",
                0x22 => "\\\"", 0x27 => "\\'", 0x5C => "\\\\" }.freeze

    # CEscape: like the C++ runtime, every non-printable or non-ASCII byte
    # becomes a 3-digit octal escape, so the result is always plain ASCII.
    def escape(str)
      out = +""
      str.each_byte do |b|
        out << (ESCAPES[b] || (b < 0x20 || b >= 0x7F ? format("\\%03o", b) : b.chr))
      end
      out
    end
  end
end

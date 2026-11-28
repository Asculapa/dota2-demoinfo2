# frozen_string_literal: true

require "base64"

module Demoinfo2
  # Converts protobuf messages to plain Ruby values that JSON can represent:
  # - field names as in the .proto files; only fields that are set
  # - enums as their names (numbers if unknown)
  # - bytes as base64 strings, strings scrubbed to valid UTF-8
  # - float fields rounded to their shortest float32 representation
  # - 64-bit integers stay integers (the protobuf JSON mapping would quote them)
  module JsonFormat
    module_function

    def to_h(msg)
      fields_for(msg.class.descriptor).each_with_object({}) do |field, out|
        if field.label == :repeated
          list = field.get(msg)
          out[field.name] = list.map { |v| convert(field, v) } unless list.empty?
        elsif field.has_presence?
          out[field.name] = convert(field, field.get(msg)) if field.has?(msg)
        else
          value = field.get(msg)
          out[field.name] = convert(field, value) unless TextFormat.default?(field, value)
        end
      end
    end

    def convert(field, value)
      case field.type
      when :message then to_h(value)
      when :bytes   then Base64.strict_encode64(value)
      when :string  then utf8(value)
      when :enum    then value.is_a?(Symbol) ? value.to_s : value
      when :float   then number(TextFormat.format_float(value, 6, 9, "f"))
      when :double  then number(TextFormat.format_float(value, 15, 17, "d"))
      else value
      end
    end

    def number(str)
      case str
      when "nan" then "NaN"
      when "inf" then "Infinity"
      when "-inf" then "-Infinity"
      else str.include?(".") || str.include?("e") ? str.to_f : str.to_i
      end
    end

    def utf8(str)
      s = str.dup.force_encoding(Encoding::UTF_8)
      s.valid_encoding? ? s : s.scrub("�")
    end

    # Fields in field-number order, cached per message type.
    def fields_for(descriptor)
      (@fields ||= {})[descriptor] ||= descriptor.sort_by(&:number).freeze
    end
  end
end

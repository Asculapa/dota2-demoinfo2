# frozen_string_literal: true

module Demoinfo2
  DEM_ERROR = -1

  # Container differences between the two demo generations.
  #   Source 1: char stamp[8] "PBUFDEM"; int32 fileinfo_offset
  #   Source 2: char stamp[8] "PBDEMS2"; int32 fileinfo_offset; int32 spawngroups_offset
  Format = Struct.new(:name, :stamp, :header_size, :compressed_flag, keyword_init: true)

  SOURCE1 = Format.new(name: :source1, stamp: "PBUFDEM", header_size: 12, compressed_flag: 0x70)
  SOURCE2 = Format.new(name: :source2, stamp: "PBDEMS2", header_size: 16, compressed_flag: 0x40)
  FORMATS = [SOURCE1, SOURCE2].freeze

  # The format whose stamp matches the start of the file, or nil.
  def self.detect_format(path)
    stamp = File.open(path, "rb") { |f| f.read(8) }.to_s.split("\0", 2).first
    FORMATS.find { |f| f.stamp == stamp }
  rescue SystemCallError
    nil
  end

  # Reads a little-endian base-128 varint (max 5 bytes) from +buf+ at +index+.
  # Returns [value, new_index]. Like the C++ version, malformed input yields
  # whatever was accumulated so far.
  def self.read_var_int32(buf, index)
    result = 0
    count = 0
    loop do
      return [result, index] if count == 5 || index >= buf.bytesize

      b = buf.getbyte(index)
      index += 1
      result = (result | ((b & 0x7F) << (7 * count))) & 0xFFFFFFFF
      count += 1
      return [result, index] if b & 0x80 == 0
    end
  end

  # Reinterprets a uint32 as int32 (the C++ code stores varints in `int`).
  def self.to_int32(value)
    value >= 0x8000_0000 ? value - 0x1_0000_0000 : value
  end

  # Result of DemoFile#read_message: the decoded message (nil when it could not
  # be parsed or was skipped), the on-disk size and the uncompressed size.
  Message = Struct.new(:msg, :size, :uncompressed_size) do
    def ok? = !msg.nil?
  end

  class DemoFile
    attr_reader :file_name, :format

    def initialize(format = SOURCE1)
      @format = format
      close
    end

    def open(name)
      close

      if File.file?(name) && File.readable?(name)
        data = File.binread(name)

        if data.bytesize < @format.header_size
          warn "CDemoFile::Open: file too small. #{name}."
          return false
        end

        stamp = data.byteslice(0, 8).split("\0", 2).first
        if stamp != @format.stamp
          warn "CDemoFile::Open: demofilestamp doesn't match. #{name}."
          return false
        end

        @buffer = data.byteslice(@format.header_size..)
      end

      if @buffer.empty?
        warn "CDemoFile::Open: couldn't open file #{name}."
        close
        return false
      end

      @pos = 0
      @file_name = name
      true
    end

    def close
      @file_name = nil
      @pos = 0
      @buffer = "".b
    end

    def done?
      @pos >= @buffer.bytesize
    end

    # Returns [command, tick, compressed?]; command is DEM_ERROR (-1) at EOF.
    def read_message_type
      cmd, @pos = Demoinfo2.read_var_int32(@buffer, @pos)
      compressed = (cmd & @format.compressed_flag) != 0
      cmd &= ~@format.compressed_flag

      tick, @pos = Demoinfo2.read_var_int32(@buffer, @pos)
      tick = Demoinfo2.to_int32(tick)

      return [DEM_ERROR, tick, compressed] if @pos >= @buffer.bytesize

      [Demoinfo2.to_int32(cmd), tick, compressed]
    end

    # Reads the next message body and decodes it as +klass+. With klass nil the
    # message is skipped. Returns a Demoinfo2::Message.
    def read_message(klass, compressed)
      size, @pos = Demoinfo2.read_var_int32(@buffer, @pos)
      size = Demoinfo2.to_int32(size)
      result = Message.new(nil, size, 0)

      return result if size.negative? || @pos + size > @buffer.bytesize

      data = @buffer.byteslice(@pos, size)
      @pos += size
      return result unless klass

      if compressed
        uncompressed_len = Snappy.uncompressed_length(data)
        if uncompressed_len
          result.uncompressed_size = uncompressed_len
          begin
            result.msg = Proto.parse(klass, Snappy.decompress(data))
          rescue Snappy::Error
            nil
          end
        end
        warn "CDemoFile::ReadMessage() snappy::RawUncompress failed." unless result.ok?
        return result
      end

      result.msg = Proto.parse(klass, data)
      result
    end
  end
end

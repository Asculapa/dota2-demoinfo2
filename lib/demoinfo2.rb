# frozen_string_literal: true

require_relative "demoinfo2/proto"
require_relative "demoinfo2/snappy"
require_relative "demoinfo2/text_format"
require_relative "demoinfo2/json_format"
require_relative "demoinfo2/writers"
require_relative "demoinfo2/demo_file"

module Demoinfo2
  # Loads the protobuf set and dumper for +format+ (a Demoinfo2::Format) and
  # returns the dumper class. Only one format can be loaded per process.
  def self.load_format(format)
    if @loaded && @loaded != format.name
      raise ArgumentError, "#{@loaded} already loaded; cannot also load #{format.name}"
    end

    Proto.load(format.name)
    require_relative "demoinfo2/dump_common"
    require_relative "demoinfo2/#{format.name}/dump"
    @loaded = format.name
    format.name == :source1 ? Source1::Dump : Source2::Dump
  end
end

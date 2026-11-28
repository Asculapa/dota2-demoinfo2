# frozen_string_literal: true

require_relative "quantized_float"

module Demoinfo2
  module Source2
    # Entity class layouts ("flattened serializers" from DEM_SendTables) and
    # the decoders for their fields. Ported from dotabuff/manta sendtable.go,
    # field.go, field_type.go, field_decoder.go and field_patch.go (MIT).
    module Serializers
      FieldType = Struct.new(:base_type, :generic_type, :pointer, :count)

      FIELD_TYPE_RE = /\A([^<\[*]+)(<\s(.*)\s>)?(\*)?(\[(.*)\])?/
      ITEM_COUNTS = { "MAX_ITEM_STOCKS" => 8, "MAX_ABILITY_DRAFT_ABILITIES" => 48 }.freeze

      def self.parse_type(name)
        m = FIELD_TYPE_RE.match(name) or raise ArgumentError, "bad field type #{name}"
        count = if ITEM_COUNTS.key?(m[6]) then ITEM_COUNTS[m[6]]
                elsif m[6].to_i.positive? then m[6].to_i
                elsif m[6] && !m[6].empty? then 1024
                else 0
                end
        FieldType.new(m[1], m[3] && parse_type(m[3]), m[4] == "*", count)
      end

      POINTER_TYPES = %w[PhysicsRagdollPose_t CBodyComponent CEntityIdentity CPhysicsComponent
                         CRenderComponent CDOTAGamerules CDOTAGameManager CDOTASpectatorGraphManager
                         CPlayerLocalData CPlayer_CameraServices CDOTAGameRules].freeze

      # --- decoders: lambdas taking a BitReader ---------------------------------
      UNSIGNED = ->(r) { r.read_var_uint32 }
      UNSIGNED64 = ->(r) { r.read_var_uint64 }
      SIGNED = ->(r) { r.read_var_int32 }
      SIGNED64 = ->(r) { r.read_var_int64 }
      BOOLEAN = ->(r) { r.read_bool }
      STRING = ->(r) { r.read_string }
      FIXED64 = ->(r) { r.read_le_uint64 }
      NOSCALE = ->(r) { r.read_float32 }
      COMPONENT = ->(r) { r.read_bits(1) }
      COORD = ->(r) { r.read_coord }
      SIMTIME = ->(r) { r.read_var_uint32 * (1.0 / 30) }
      RUNETIME = ->(r) { [r.read_bits(4)].pack("L<").unpack1("e") }
      HSEQUENCE = ->(r) { r.read_var_uint32 - 1 }
      BLOODTYPE = ->(r) { r.read_bits(8) }
      BINARY_BLOCK = ->(r) { r.read_bytes(r.read_var_uint32) }
      NORMAL3 = ->(r) { r.read_3bit_normal }
      DEFAULT = UNSIGNED

      TYPE_DECODERS = {
        "bool" => BOOLEAN, "char" => STRING, "color32" => UNSIGNED,
        "int16" => SIGNED, "int32" => SIGNED, "int64" => SIGNED64, "int8" => SIGNED,
        "uint16" => UNSIGNED, "uint32" => UNSIGNED, "uint8" => UNSIGNED,
        "GameTime_t" => NOSCALE, "HeroFacetKey_t" => UNSIGNED64, "HeroID_t" => SIGNED,
        "HSequence" => HSEQUENCE, "BloodType" => BLOODTYPE,
        "CBodyComponent" => COMPONENT, "CGameSceneNodeHandle" => UNSIGNED, "Color" => UNSIGNED,
        "CPhysicsComponent" => COMPONENT, "CRenderComponent" => COMPONENT,
        "CUtlString" => STRING, "CUtlStringToken" => UNSIGNED, "CUtlSymbolLarge" => STRING,
        "CUtlBinaryBlock" => BINARY_BLOCK, "CGlobalSymbol" => STRING, "ResourceId_t" => UNSIGNED64
      }.freeze

      module_function

      def fixed8(base_type)
        case base_type
        when "int8" then ->(r) { v = r.read_bits(8); v >= 128 ? v - 256 : v }
        else ->(r) { r.read_bits(8) }
        end
      end

      def float_decoder(f)
        case f.encoder
        when "coord" then return COORD
        when "simtime" then return SIMTIME
        when "runetime" then return RUNETIME
        end
        return NOSCALE if f.bit_count.nil? || f.bit_count <= 0 || f.bit_count >= 32

        quantized_decoder(f)
      end

      def quantized_decoder(f)
        return NOSCALE if f.bit_count.nil? || f.bit_count.zero? || f.bit_count >= 32

        q = QuantizedFloat.new(f.bit_count, f.encode_flags, f.low_value, f.high_value)
        return ->(r) { q.decode(r) } unless q.simple?

        low = q.low
        range = q.high - q.low
        bits = q.bitcount
        mul = q.dec_mul
        ->(r) { low + (range * r.read_bits(bits) * mul) }
      end

      def vector_decoder(f, n)
        return NORMAL3 if n == 3 && f.encoder == "normal"

        d = float_decoder(f)
        ->(r) { Array.new(n) { d.(r) } }
      end

      def qangle_decoder(f)
        bc = f.bit_count || 0
        if f.encoder == "qangle_pitch_yaw"
          return ->(r) { [r.read_float32, r.read_float32, 0.0] } if bc.zero? || bc == 32

          return ->(r) { [r.read_angle(bc), r.read_angle(bc), 0.0] }
        end
        if f.encoder == "qangle_precise"
          return lambda do |r|
            has = [r.read_bool, r.read_bool, r.read_bool]
            has.map { |h| h ? r.read_angle(20) : 0.0 }
          end
        end
        return ->(r) { [r.read_float32, r.read_float32, r.read_float32] } if bc == 32
        return ->(r) { [r.read_angle(bc), r.read_angle(bc), r.read_angle(bc)] } if bc != 0

        lambda do |r|
          has = [r.read_bool, r.read_bool, r.read_bool]
          has.map { |h| h ? r.read_coord : 0.0 }
        end
      end

      def find_decoder(f)
        return fixed8(f.field_type.base_type) if f.encoder == "fixed8"

        case f.field_type.base_type
        when "float32" then float_decoder(f)
        when "CNetworkedQuantizedFloat" then quantized_decoder(f)
        when "Vector", "VectorWS" then vector_decoder(f, 3)
        when "Vector2D" then vector_decoder(f, 2)
        when "Vector4D", "Quaternion" then vector_decoder(f, 4)
        when "uint64", "CStrongHandle" then f.encoder == "fixed64" ? FIXED64 : UNSIGNED64
        when "QAngle" then qangle_decoder(f)
        when "CHandle", "CEntityHandle" then UNSIGNED
        else TYPE_DECODERS.fetch(f.field_type.base_type, DEFAULT)
        end
      end

      def find_decoder_by_base_type(base_type)
        TYPE_DECODERS.fetch(base_type, DEFAULT)
      end

      # --- fields and serializers ----------------------------------------------
      class Field
        attr_accessor :var_name, :var_type, :serializer_name, :encoder, :encode_flags,
                      :bit_count, :low_value, :high_value, :field_type, :serializer, :model,
                      :decoder, :base_decoder, :child_decoder

        def set_model(model)
          @model = model
          case model
          when :fixed_array, :simple
            @decoder = Serializers.find_decoder(self)
          when :fixed_table
            @base_decoder = BOOLEAN
          when :variable_array
            raise ArgumentError, "no generic type for #{var_name}" unless field_type.generic_type

            @base_decoder = UNSIGNED
            @child_decoder = if encoder == "fixed8"
                               Serializers.fixed8(field_type.generic_type.base_type)
                             else
                               Serializers.find_decoder_by_base_type(field_type.generic_type.base_type)
                             end
          when :variable_table
            @base_decoder = UNSIGNED
          end
        end

        # +path+ is the full field path; +pos+ is the index after this field's own.
        def decoder_for(path, pos)
          case @model
          when :fixed_table
            path.size == pos ? @base_decoder : @serializer.decoder_for(path, pos)
          when :variable_array
            path.size - 1 == pos ? @child_decoder : @base_decoder
          when :variable_table
            path.size - 1 >= pos + 1 ? @serializer.decoder_for(path, pos + 1) : @base_decoder
          else
            @decoder
          end
        end

        def path_for_name(name)
          case @model
          when :fixed_array, :variable_array then [Integer(name, 10)]
          when :fixed_table then @serializer.path_for_name(name)
          when :variable_table
            sub = @serializer.path_for_name(name[5..])
            sub && [Integer(name[0, 4], 10), *sub]
          end
        end

        def names_for(path, pos)
          out = [var_name]
          case @model
          when :fixed_array, :variable_array
            out << format("%04d", path[pos]) if path.size - 1 == pos
          when :fixed_table
            out.concat(@serializer.names_for(path, pos)) if path.size - 1 >= pos
          when :variable_table
            if path.size - 1 != pos - 1
              out << format("%04d", path[pos])
              out.concat(@serializer.names_for(path, pos + 1)) if path.size - 1 != pos
            end
          end
          out
        end
      end

      class Serializer
        attr_reader :name, :version, :fields

        def initialize(name, version)
          @name = name
          @version = version
          @fields = []
          @decoders = {}
        end

        def decoder_for(path, pos = 0)
          if pos.zero?
            return @decoders[path] ||= begin
              field = @fields[path[0]] or raise BitReader::Error, "#{@name}: no field #{path.inspect}"
              field.decoder_for(path, 1)
            end
          end

          field = @fields[path[pos]] or raise BitReader::Error, "#{@name}: no field #{path.inspect}"
          field.decoder_for(path, pos + 1)
        end

        def path_for_name(name)
          @fields.each_with_index do |f, i|
            return [i] if name == f.var_name
            next unless name.start_with?("#{f.var_name}.")

            sub = f.path_for_name(name[(f.var_name.size + 1)..])
            return sub && [i, *sub]
          end
          nil
        end

        def names_for(path, pos = 0)
          @fields[path[pos]].names_for(path, pos + 1)
        end
      end

      # Builds { name => Serializer } from a CSVCMsg_FlattenedSerializer.
      def build(msg, game_build: nil)
        symbols = msg.symbols.to_a
        sym = ->(i) { i.nil? ? "" : symbols[i] }
        fields = {}
        types = {}
        serializers = {}

        msg.serializers.each do |s|
          ser = Serializer.new(symbols[s.serializer_name_sym], s.serializer_version)
          s.fields_index.each do |i|
            fields[i] ||= build_field(msg.fields[i], sym, types, serializers, game_build)
            ser.fields << fields[i]
          end
          serializers[ser.name] = ser
        end
        serializers
      end

      def build_field(pf, sym, types, serializers, game_build)
        f = Field.new
        f.var_name = sym.(pf.has_var_name_sym? ? pf.var_name_sym : nil)
        f.var_type = sym.(pf.has_var_type_sym? ? pf.var_type_sym : nil)
        f.serializer_name = sym.(pf.has_field_serializer_name_sym? ? pf.field_serializer_name_sym : nil)
        f.encoder = sym.(pf.has_var_encoder_sym? ? pf.var_encoder_sym : nil)
        f.encode_flags = pf.has_encode_flags? ? pf.encode_flags : nil
        f.bit_count = pf.has_bit_count? ? pf.bit_count : nil
        f.low_value = pf.has_low_value? ? pf.low_value : nil
        f.high_value = pf.has_high_value? ? pf.high_value : nil
        f.field_type = (types[f.var_type] ||= parse_type(f.var_type))
        f.serializer = serializers[f.serializer_name] unless f.serializer_name.empty?
        apply_patches(f, game_build)

        t = f.field_type
        model = if f.serializer
                  t.pointer || POINTER_TYPES.include?(t.base_type) ? :fixed_table : :variable_table
                elsif t.count.positive? && t.base_type != "char"
                  :fixed_array
                elsif %w[CUtlVector CNetworkUtlVectorBase].include?(t.base_type)
                  :variable_array
                else
                  :simple
                end
        f.set_model(model)
        f
      end

      FLT_MAX = 3.4028234663852886e38

      # Build-specific fixes from manta's field_patch.go. The builds <= 990 patch
      # (2016-era angle/coord encoders) is not ported; the last case applies to
      # all builds.
      def apply_patches(f, build)
        if build && build <= 954 && %w[m_flMana m_flMaxMana].include?(f.var_name) && f.high_value == FLT_MAX
          f.low_value = nil
          f.high_value = 8192.0
        end
        if build && build.between?(1016, 1027) &&
           %w[m_bItemWhiteList m_bWorldTreeState m_iPlayerIDsInControl m_iPlayerSteamID
              m_ulTeamBannerLogo m_ulTeamBaseLogo m_ulTeamLogo].include?(f.var_name)
          f.encoder = "fixed64"
        end
        case f.var_name
        when "m_flSimulationTime", "m_flAnimTime" then f.encoder = "simtime"
        when "m_flRuneTime"
          f.encoder = "runetime" if f.low_value == -FLT_MAX && f.high_value == FLT_MAX
        end
      end
    end
  end
end

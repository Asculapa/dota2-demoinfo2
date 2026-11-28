# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/demoinfo2"
require_relative "support/bit_writer"

Demoinfo2.load_format(Demoinfo2::SOURCE2)
require_relative "../lib/demoinfo2/source2/entities"

class Source2EntitiesTest < Minitest::Test
  FieldPath = Demoinfo2::Source2::FieldPath
  PLUS_ONE = 0
  FINISH = FieldPath::FINISH

  def test_huffman_lookup_agrees_with_tree_walk
    codes = Demoinfo2Test::BitWriter.fp_codes
    assert_equal FieldPath::OPS.size, codes.size
    # the most frequent ops get the shortest codes
    assert_equal codes.values.map(&:size).min, codes[PLUS_ONE].size

    w = Demoinfo2Test::BitWriter.new
    ops = (0...FieldPath::OPS.size).to_a.shuffle(random: Random.new(1))
    ops.each { w.write_fp_op(_1) }
    w.write_bits(0, 32)
    r = Demoinfo2::Source2::BitReader.new(w.to_s)
    assert_equal ops, ops.map { FieldPath.read_op(r) }
  end

  def test_quantized_float_matches_manta_setup
    q = Demoinfo2::Source2::QuantizedFloat.new(10, 0, 0.0, 1024.0)
    assert q.simple?
    assert_equal 0.0, q.low
    assert_equal 1024.0, q.high
    # rounddown shrinks the range by one step; since low quantizes exactly,
    # the flag is dropped and no extra bit is read
    q = Demoinfo2::Source2::QuantizedFloat.new(8, Demoinfo2::Source2::QuantizedFloat::ROUNDDOWN, 0.0, 256.0)
    assert q.simple?
    assert_equal 255.0, q.high
  end

  # A one-class world: CTest { int32 m_iHealth; uint16 m_cellX; Vector m_vec;
  # CTestSub* m_pSub { int32 m_nValue } }.
  def test_creates_and_updates_entities_from_baseline
    ents = Demoinfo2::Source2::Entities.new
    ents.server_info(CSVCMsg_ServerInfo.new(max_classes: 2, game_dir: "/opt/srcds/dota/dota_v6997/dota"))
    ents.send_tables(send_tables)
    ents.class_info(CDemoClassInfo.new(classes: [CDemoClassInfo::Class_t.new(class_id: 0, network_name: "CTest")]))

    baseline = fields_blob([[0], 100]) # baseline: health 100
    ents.create_string_table(CSVCMsg_CreateStringTable.new(
      name: "instancebaseline", num_entries: 1, user_data_fixed_size: false, flags: 0,
      using_varint_bitcounts: true, string_data: string_table_entry("0", baseline)
    ))

    w = Demoinfo2Test::BitWriter.new
    w.write_ubit_var(5)  # index -1 + 5 + 1 = 5
    w.write_bits(2, 2)   # create
    w.write_bits(0, 2)   # class id (2 bits for max_classes 2)
    w.write_bits(77, 17) # serial
    w.write_var_uint32(0)
    write_fields(w, [[1], 84], [[2], [1.5, -2.25, 128.0]], [[3, 0], -9])

    ops = []
    ents.packet_entities(packet(w, 1)) { |e, op| ops << [e.index, op] }
    entity = ents.entities[5]

    assert_equal [[5, :created]], ops
    assert_equal ["CTest", 77], [entity.name, entity.serial]
    assert_equal 100, entity["m_iHealth"]
    assert_equal 84, entity["m_cellX"]
    assert_equal [1.5, -2.25, 128.0], entity["m_vec"]
    assert_equal(-9, entity["m_pSub.m_nValue"])
    assert_nil entity["m_nope"]

    w = Demoinfo2Test::BitWriter.new
    w.write_ubit_var(5)
    w.write_bits(0, 2) # update
    write_fields(w, [[0], 42])
    ents.packet_entities(packet(w, 1))
    assert_equal [42, 84], [entity["m_iHealth"], entity["m_cellX"]]

    w = Demoinfo2Test::BitWriter.new
    w.write_ubit_var(5)
    w.write_bits(3, 2) # leave + delete
    ents.packet_entities(packet(w, 1))
    assert_empty ents.entities
  end

  private

  def send_tables
    symbols = %w[CTest m_iHealth int32 m_cellX uint16 m_vec Vector m_pSub CTestSub* CTestSub m_nValue]
    sym = ->(s) { symbols.index(s) }
    field = lambda do |name, type, serializer: nil|
      f = ProtoFlattenedSerializerField_t.new(var_name_sym: sym.(name), var_type_sym: sym.(type))
      f.field_serializer_name_sym = sym.(serializer) if serializer
      f
    end
    fs = CSVCMsg_FlattenedSerializer.new(
      symbols: symbols,
      fields: [field.("m_iHealth", "int32"), field.("m_cellX", "uint16"), field.("m_vec", "Vector"),
               field.("m_pSub", "CTestSub*", serializer: "CTestSub"), field.("m_nValue", "int32")],
      serializers: [
        ProtoFlattenedSerializer_t.new(serializer_name_sym: sym.("CTestSub"), fields_index: [4]),
        ProtoFlattenedSerializer_t.new(serializer_name_sym: sym.("CTest"), fields_index: [0, 1, 2, 3])
      ]
    )
    data = CSVCMsg_FlattenedSerializer.encode(fs)
    CDemoSendTables.new(data: varint(data.bytesize) + data)
  end

  # Writes field paths (each reachable from the previous by the ops below)
  # followed by their values.
  def write_fields(w, *pairs)
    prev = [-1]
    pairs.each do |path, _|
      if path.size == 1
        w.write_fp_op(path[0] - prev[0] - 1) # PlusOne..PlusFour are ops 0..3
      else
        # push one level: PushOneLeftDeltaNRightZero (op 9) with delta n
        w.write_fp_op(9)
        w.write_bits(0b1, 1) && w.write_bits(path[0] - prev[0], 2) # read_ubit_var_fp: 2-bit form
      end
      prev = path
    end
    w.write_fp_op(FINISH)
    pairs.each do |path, value|
      case value
      when Array then value.each { w.write_float32(_1) }
      else path == [1] ? w.write_var_uint32(value) : w.write_var_int32(value)
      end
    end
  end

  def fields_blob(*pairs)
    w = Demoinfo2Test::BitWriter.new
    write_fields(w, *pairs)
    w.to_s
  end

  def string_table_entry(key, value)
    w = Demoinfo2Test::BitWriter.new
    w.write_bool(true)  # increment index
    w.write_bool(true)  # has key
    w.write_bool(false) # no key history
    w.write_string(key)
    w.write_bool(true)  # has value
    w.write_ubit_var(value.bytesize)
    w.write_bytes(value)
    w.to_s
  end

  def packet(writer, updates)
    CSVCMsg_PacketEntities.new(updated_entries: updates, legacy_is_delta: true, entity_data: writer.to_s)
  end

  def varint(n)
    out = "".b
    loop do
      b = n & 0x7F
      n >>= 7
      out << (n.zero? ? b : b | 0x80).chr
      return out if n.zero?
    end
  end
end

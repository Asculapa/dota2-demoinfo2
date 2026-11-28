# frozen_string_literal: true

require "minitest/autorun"
require "stringio"
require "tmpdir"
require "json"
require_relative "../lib/demoinfo2"
require_relative "support/bit_writer"

Demoinfo2.load_format(Demoinfo2::SOURCE2)

class Source2Test < Minitest::Test
  def varint(n)
    out = "".b
    loop do
      b = n & 0x7F
      n >>= 7
      out << (n.zero? ? b : b | 0x80).chr
      return out if n.zero?
    end
  end

  def frame(cmd, tick, msg)
    data = msg.class.encode(msg)
    varint(cmd) + varint(tick) + varint(data.bytesize) + data
  end

  def test_bit_reader_round_trip
    w = Demoinfo2Test::BitWriter.new
    [0, 15, 16, 255, 256, 4095, 4096, 100_000].each { w.write_ubit_var(_1) }
    w.write_var_uint32(300)
    w.write_bytes("\xffab".b)
    r = Demoinfo2::Source2::BitReader.new(w.to_s)
    assert_equal [0, 15, 16, 255, 256, 4095, 4096, 100_000], Array.new(8) { r.read_ubit_var }
    assert_equal 300, r.read_var_uint32
    assert_equal "\xffab".b, r.read_bytes(3)
  end

  def test_dumps_unaligned_packet_messages
    output = dump(sample_demo)
    assert_includes output, "==== #0: Tick:-1 'DEM_FileHeader'"
    assert_includes output, "build_num: 10982\n"
    assert_includes output, "---- CNETMsg_Tick (3 bytes) -----------------\ntick: 749\n"
    assert_includes output, "dota_chase_hero eventid:94 \n target1: 1320 \n"
    assert_includes output, "type: CHAT_MESSAGE_HERO_BANNED\nvalue: 54\n"
    assert_includes output, "WARNING. DumpDemoPacket(): Unknown netmessage 2000 '' (0 bytes).\n"
    assert_includes output, "==== #2: Tick:6 'DEM_Stop'"
  end

  def test_jsonl_output
    records = dump(sample_demo, format: :jsonl).lines.map { JSON.parse(_1) }
    assert_equal({ "frame" => 0, "tick" => -1, "cmd" => "DEM_FileHeader", "msg" => "CDemoFileHeader",
                   "size" => 12, "data" => { "demo_file_stamp" => "PBDEMS2", "build_num" => 10_982 } },
                 records[0])
    assert_equal({ "tick" => 749 }, records.find { _1["msg"] == "CNETMsg_Tick" }["data"])
    event = records.find { _1["event"] }
    assert_equal ["dota_chase_hero", 94, { "target1" => 1320 }], event.values_at("event", "eventid", "data")
    chat = records.find { _1["msg"] == "CDOTAUserMsg_ChatEvent" }
    assert_equal({ "type" => "CHAT_MESSAGE_HERO_BANNED", "value" => 54 }, chat["data"])
    unknown = records.find { _1["msg"].nil? }
    assert_equal [2000, nil, 0], unknown.values_at("id", "name", "size")
    assert_equal [0, 1, 1, 1, 1, 1, 2], records.map { _1["frame"] }
  end

  private

  def sample_demo
    events = CMsgSource1LegacyGameEventList.new(descriptors: [
      CMsgSource1LegacyGameEventList::Descriptor_t.new(
        eventid: 94, name: "dota_chase_hero",
        keys: [CMsgSource1LegacyGameEventList::Key_t.new(type: 4, name: "target1")]
      )
    ])
    w = Demoinfo2Test::BitWriter.new
    w.message(NET_Messages.resolve(:net_Tick), CNETMsg_Tick.new(tick: 749))
    w.message(EBaseGameEvents::GE_Source1LegacyGameEventList, events)
    w.message(EBaseGameEvents::GE_Source1LegacyGameEvent,
              CMsgSource1LegacyGameEvent.new(eventid: 94, keys: [CMsgSource1LegacyGameEvent::Key_t.new(val_long: 1320)]))
    w.message(EDotaUserMessages::DOTA_UM_ChatEvent,
              CDOTAUserMsg_ChatEvent.new(type: :CHAT_MESSAGE_HERO_BANNED, value: 54))
    w.message(2000, CNETMsg_Tick.new) # unknown id

    demo = "PBDEMS2\0".b + ("\0" * 8)
    demo << frame(EDemoCommands::DEM_FileHeader, 0xFFFFFFFF, CDemoFileHeader.new(demo_file_stamp: "PBDEMS2", build_num: 10_982))
    demo << frame(EDemoCommands::DEM_Packet, 5, CDemoPacket.new(data: w.to_s))
    demo << frame(EDemoCommands::DEM_Stop, 6, CDemoStop.new)
  end

  def dump(bytes, format: :text)
    path = File.join(Dir.tmpdir, "demoinfo2_s2_test_#{$$}.dem")
    File.binwrite(path, bytes)
    out = StringIO.new(+"".b)
    d = Demoinfo2::Source2::Dump.new(out: out, format: format)
    assert d.open(path)
    d.do_dump
    out.string
  ensure
    File.delete(path) if File.exist?(path)
  end
end

# Generates test/fixtures/synthetic.dem (plus two fatal-error demos).
# Needs a `snapc` helper (stdin -> raw snappy -> stdout) next to this script.
# Usage: ruby -Ilib test/fixtures/generate_synthetic.rb out.dem fatal1.dem fatal2.dem

require "demoinfo2"
require "open3"
SNAPC = File.join(__dir__, "snapc")
def varint(n) = (n &= 0xFFFFFFFF; s = "".b; loop { b = n & 0x7f; n >>= 7; s << (n > 0 ? b | 0x80 : b).chr; break if n == 0 }; s)
def snappy(d) = Open3.capture2(SNAPC, stdin_data: d, binmode: true)[0]
def netmsg(cmd, msg) = (d = msg.class.encode(msg); varint(cmd) + varint(d.bytesize) + d)
def usermsg(type, data) = (data = data.class.encode(data) unless data.is_a?(String); netmsg(23, CSVCMsg_UserMessage.new(msg_type: type, msg_data: data)))

out = "PBUFDEM\0".b + [1234].pack("l<")
frame = ->(cmd, tick, msg, compress: false, raw: nil) {
  data = raw || msg.class.encode(msg)
  data = snappy(data) if compress
  out << varint(cmd | (compress ? 0x70 : 0)) << varint(tick) << varint(data.bytesize) << data
}
frame.(1, 0, CDemoFileHeader.new(demo_file_stamp: "PBUFDEM", network_protocol: 40, server_name: "Valve \"Server\" \t é日本\x01", map_name: "dota", fullpackets_version: 2, allow_clientside_entities: false))
frame.(2, 0, CDemoFileInfo.new(playback_time: 1234.5678, playback_ticks: 37000, game_info: CGameInfo.new(dota: CGameInfo::CDotaGameInfo.new(match_id: 4_000_000_000, game_mode: 22, player_info: [CGameInfo::CDotaGameInfo::CPlayerInfo.new(hero_name: "npc_dota_hero_templar_assassin", player_name: "Плеєр", is_fake_client: true), CGameInfo::CDotaGameInfo::CPlayerInfo.new(hero_name: "x")]))), compress: true)
frame.(3, -1, CDemoSyncTick.new)
frame.(9, 0xFFFFFFFE, CDemoConsoleCmd.new(cmdstring: "say 'hi'\\\n"))
frame.(4, 0, CDemoSendTables.new(data: (0..255).map(&:chr).join.b * 3), compress: true)
frame.(5, 0, CDemoClassInfo.new(classes: [CDemoClassInfo::Class_t.new(class_id: 1, network_name: "CDOTA_Unit", table_name: "DT_Unit"), CDemoClassInfo::Class_t.new(class_id: 0)]))

pi = [76561198000000000, "PlayerÖ".b, 7, "STEAM_1:0:1", 3_000_000_000, "Friend", 0, 1, 1, 2, 3, 4, 9].pack(Demoinfo2::PlayerInfo::LAYOUT)
raise pi.bytesize.to_s unless pi.bytesize == 144
mod = CDOTAModifierBuffTableEntry.new(entry_type: :DOTA_MODIFIER_ENTRY_TYPE_ACTIVE, parent: 5, index: 1, serial_num: 99, duration: 0.1, creation_time: 3.0e-7, aura: true)
bad_mod = CDOTAModifierBuffTableEntry.new(parent: 5) # missing required
st = CDemoStringTables.new(tables: [
  CDemoStringTables::Table_t.new(table_name: "ActiveModifiers", table_flags: 0x1f, items: [
    CDemoStringTables::Items_t.new(str: "m1", data: CDOTAModifierBuffTableEntry.encode(mod)),
    CDemoStringTables::Items_t.new(str: "m2", data: CDOTAModifierBuffTableEntry.encode(bad_mod)),
    CDemoStringTables::Items_t.new(str: "m3")]),
  CDemoStringTables::Table_t.new(table_name: "userinfo", items: [CDemoStringTables::Items_t.new(str: "u1", data: pi), CDemoStringTables::Items_t.new(str: "u2", data: "short")],
    items_clientside: [CDemoStringTables::Items_t.new(str: "c1", data: "zz")]),
  CDemoStringTables::Table_t.new])
frame.(6, 10, st, compress: true)

gel = CSVCMsg_GameEventList.new(descriptors: [CSVCMsg_GameEventList::Descriptor_t.new(eventid: 42, name: "dota_combatlog", keys: %w[a b c d e f g].map { CSVCMsg_GameEventList::Key_t.new(type: 1, name: _1) })])
ge = CSVCMsg_GameEvent.new(eventid: 42, event_name: "evt", keys: [
  CSVCMsg_GameEvent::Key_t.new(val_string: "str"), CSVCMsg_GameEvent::Key_t.new(val_float: 1.5),
  CSVCMsg_GameEvent::Key_t.new(val_long: -7), CSVCMsg_GameEvent::Key_t.new(val_short: 3),
  CSVCMsg_GameEvent::Key_t.new(val_byte: 255), CSVCMsg_GameEvent::Key_t.new(val_bool: true),
  CSVCMsg_GameEvent::Key_t.new(val_uint64: 2**64 - 5), CSVCMsg_GameEvent::Key_t.new(val_bool: false)][0, 7])
ge_noname = CSVCMsg_GameEvent.new(eventid: 42, keys: [CSVCMsg_GameEvent::Key_t.new(val_string: "x")])
ge_unknown = CSVCMsg_GameEvent.new(eventid: 7, keys: [CSVCMsg_GameEvent::Key_t.new(val_float: 2.0)])
packet = "".b
packet << netmsg(0, CNETMsg_NOP.new)
packet << netmsg(4, CNETMsg_Tick.new(tick: 100, host_frametime: 0))
packet << netmsg(6, CNETMsg_SetConVar.new(convars: CMsg_CVars.new(cvars: [CMsg_CVars::CVar.new(name: "a", value: "1"), CMsg_CVars::CVar.new(name: "b")])))
packet << netmsg(8, CSVCMsg_ServerInfo.new(protocol: 40, is_hltv: true, map_crc: 0xDEADBEEF, tick_interval: 1.0 / 30, max_clients: -3, host_name: "h"))
packet << netmsg(16, CSVCMsg_Print.new(text: "line1\nline2\r\x7f"))
packet << netmsg(25, ge_unknown)
packet << netmsg(30, gel)
packet << netmsg(25, ge) << netmsg(25, ge_noname)
packet << usermsg(18, CUserMsg_SayText2.new(client: 1, chat: true, format: "fmt", text: "gg"))
packet << usermsg(66, CDOTAUserMsg_ChatEvent.new(type: :CHAT_MESSAGE_HERO_KILL, value: 3, playerid_1: -1))
packet << usermsg(66, CDOTAUserMsg_ChatEvent.new(value: 3).then { CDOTAUserMsg_ChatEvent.encode(_1) }.then { _1 }) # missing required → skipped
packet << usermsg(3, "\x08\x01".b) # CloseCaptionDirect: unhandled
packet << usermsg(500, "")
packet << varint(24) << varint(2) << "\x08\x01".b # EntityMessage: unhandled
packet << varint(99) << varint(0)
frame.(7, 11, CDemoPacket.new(sequence_in: 1, data: packet))
frame.(8, 12, CDemoPacket.new(data: netmsg(5, CNETMsg_StringCmd.new(command: "cmd"))), compress: true)
frame.(13, 13, CDemoFullPacket.new(string_table: CDemoStringTables.new(tables: [CDemoStringTables::Table_t.new(table_name: "t")]), packet: CDemoPacket.new(data: netmsg(4, CNETMsg_Tick.new(tick: 5)))))
frame.(13, 14, CDemoFullPacket.new)
frame.(10, 15, CDemoCustomData.new(callback_index: 2, data: "\x00\xff".b))
frame.(11, 15, CDemoCustomDataCallbacks.new(save_id: ["a", "b"]))
frame.(12, 15, CDemoUserCmd.new(cmd_number: 3, data: "q"))
frame.(1, 16, nil, raw: "\xff\xff".b) # bad protobuf, silently skipped
frame.(2, 16, nil, raw: "\x05garbage".b, compress: false)
out << varint(2 | 0x70) << varint(17) << varint(4) << "\x0a\x00\x01\x02".b # bogus snappy
frame.(0, 18, CDemoStop.new)
File.binwrite(ARGV[0], out)

# second file: ends with unknown demo command -> fatal error
bad = "PBUFDEM\0".b + [0].pack("l<")
bad << varint(0) << varint(0) << varint(0)
bad << varint(50) << varint(1) << varint(0) << "x"
File.binwrite(ARGV[1], bad)
# third: packet with overflowing net message -> fatal
bad2 = "PBUFDEM\0".b + [0].pack("l<")
d = CDemoPacket.encode(CDemoPacket.new(data: varint(4) + varint(100) + "ab"))
bad2 << varint(7) << varint(1) << varint(d.bytesize) << d
File.binwrite(ARGV[2], bad2)

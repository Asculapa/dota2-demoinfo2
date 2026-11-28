# frozen_string_literal: true
require "tmpdir"

require "minitest/autorun"
require "stringio"
require_relative "../lib/demoinfo2"

Demoinfo2.load_format(Demoinfo2::SOURCE1)

class Source1Test < Minitest::Test
  FIXTURES = File.join(__dir__, "fixtures")

  # synthetic.expected.txt is the stdout of the original C++ demoinfo2 on
  # synthetic.dem (with modern libprotobuf's "goo.gle/debug*" markers removed).
  def test_dump_matches_original_cpp_output
    out = StringIO.new(+"".b)
    dump = Demoinfo2::Source1::Dump.new(out: out, format: :text)
    assert dump.open(File.join(FIXTURES, "synthetic.dem"))
    _, err = capture_io { dump.do_dump }

    assert_equal File.binread(File.join(FIXTURES, "synthetic.expected.txt")), out.string.b
    assert_equal "CDemoFile::ReadMessage() snappy::RawUncompress failed.\n", err
  end

  def test_snappy_literals_and_overlapping_copy
    # len=10, literal "ab", copy offset 2 length 8 (overlapping)
    compressed = "\x0a\x04ab\x11\x02".b
    assert_equal "abababababab"[0, 10], Demoinfo2::Snappy.decompress(compressed)
    assert_raises(Demoinfo2::Snappy::Error) { Demoinfo2::Snappy.decompress("\x0a\x00\x01\x02".b) }
  end

  def test_detects_format_and_rejects_mismatched_stamp
    path = File.join(Dir.tmpdir, "demoinfo2_s2_#{$$}.dem")
    File.binwrite(path, "PBDEMS2\0".b + ("\0" * 16))
    assert_equal Demoinfo2::SOURCE2, Demoinfo2.detect_format(path)
    assert_equal Demoinfo2::SOURCE1, Demoinfo2.detect_format(File.join(FIXTURES, "synthetic.dem"))
    _, err = capture_io { refute Demoinfo2::DemoFile.new(Demoinfo2::SOURCE1).open(path) }
    assert_match(/demofilestamp doesn't match/, err)
  ensure
    File.delete(path) if path && File.exist?(path)
  end
end

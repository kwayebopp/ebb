defmodule Cyclone.OSCTest do
  use ExUnit.Case, async: true
  alias Cyclone.OSC

  test "encodes a message with padded strings and big-endian numbers" do
    assert OSC.message("/a", ["s", 1, 0.5]) ==
             "/a" <>
               <<0, 0>> <>
               ",sif" <>
               <<0, 0, 0, 0>> <>
               "s" <> <<0, 0, 0>> <> <<1::32>> <> <<0.5::float-32>>
  end

  test "string padding always adds a terminator" do
    assert byte_size(OSC.message("/abc")) == 12
    assert OSC.message("/abc") == "/abc" <> <<0, 0, 0, 0>> <> "," <> <<0, 0, 0>>
  end

  test "bundle layout and NTP timetag" do
    msg = OSC.message("/x", [1])
    b = OSC.bundle(1_000_000_500_000, [msg])
    assert <<"#bundle", 0, secs::32, frac::32, size::32, ^msg::binary>> = b
    assert secs == 1_000_000 + 2_208_988_800
    assert_in_delta frac / 4_294_967_296, 0.5, 1.0e-9
    assert size == byte_size(msg)
    assert OSC.timetag(:immediately) == <<0::32, 1::32>>
  end

  test "decode round-trips" do
    msg = OSC.message("/dirt/play", ["s", "bd", "n", 3, "gain", 0.5, true, {:blob, "xyz"}])

    assert OSC.decode(msg) ==
             {:message, "/dirt/play", ["s", "bd", "n", 3, "gain", 0.5, true, {:blob, "xyz"}]}

    assert {:bundle, 1_700_000_000_123_456, [{:message, "/dirt/play", ["s", "bd"]}]} =
             OSC.decode(
               OSC.bundle(1_700_000_000_123_456, [OSC.message("/dirt/play", ["s", "bd"])])
             )
  end
end

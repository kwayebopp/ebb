defmodule Cyclone.LiveTest do
  # Uses the globally named clock, so not async.
  use ExUnit.Case
  use Cyclone

  setup do
    {:ok, listener} = :gen_udp.open(0, [:binary, active: false])
    {:ok, port} = :inet.port(listener)
    clock = start_supervised!({Clock, port: port, cps: 2.0, latency: 0.1})
    %{listener: listener, clock: clock}
  end

  defp recv_play(listener) do
    {:ok, {_, _, packet}} = :gen_udp.recv(listener, 0, 2000)
    {:bundle, time, [{:message, "/dirt/play", args}]} = OSC.decode(packet)
    {time, args |> Enum.chunk_every(2) |> Map.new(fn [k, v] -> {k, v} end)}
  end

  test "d1 plays a mini-notation pattern to SuperDirt over UDP", %{listener: l} do
    before = System.os_time(:microsecond)
    assert d1(~m"bd*4"s |> gain(0.5)) == :ok
    {time, args} = recv_play(l)

    assert args["s"] == "bd"
    assert_in_delta args["gain"], 0.5, 1.0e-6
    assert args["cps"] == 2.0
    # a quarter of a cycle at 2 cps is 0.125 s
    assert_in_delta args["delta"], 0.125, 1.0e-6
    # timestamped in the future by about the latency
    assert time > before
    assert time < before + 1_000_000
  end

  test "bare strings play as sounds; slots replace and hush stops", %{listener: l} do
    d2("hh")
    {_, args} = recv_play(l)
    assert args["s"] == "hh"
    hush()
    assert Clock.slots() == %{}
  end

  test "do blocks stack one layer per line, and pipes into slots work" do
    d3 do
      s("bd")
      s("hh*2")
    end

    s("cp") |> fast(2) |> d4()
    :d5 |> play("arpy")

    slots = Clock.slots()
    assert slots |> Map.keys() |> Enum.sort() == [:d3, :d4, :d5]
    assert slots.d3 |> first_cycle() |> length() == 3
  end

  test "a bad pattern is reported and the old one keeps playing" do
    d1("bd")

    err =
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        assert d1("bd(3,8") == :error
      end)

    assert err ==
             ~s|cyclone: :d1 not changed: mini: expected ")" but the pattern ended at column 7: bd(3,8‸\n|

    assert Clock.slots().d1 |> first_cycle() |> hd() |> Map.get(:value) == "bd"
  end

  test "once plays one cycle immediately", %{listener: l} do
    before = System.os_time(:microsecond)
    assert once(s("cp sn")) == :ok
    {t1, a1} = recv_play(l)
    {t2, a2} = recv_play(l)
    assert {a1["s"], a2["s"]} == {"cp", "sn"}
    # 0.1 s latency; half a cycle at 2 cps is 0.25 s
    assert_in_delta t1 - before, 100_000, 50_000
    assert_in_delta t2 - t1, 250_000, 1_000
    assert Clock.slots() == %{}
  end

  test "cps sets and reads the tempo" do
    cps(1.5)
    assert cps() == 1.5
  end

  test "setcps and setbpm" do
    setcps(0.75)
    assert Clock.cps() == 0.75
    setbpm(120)
    assert Clock.cps() == 0.5
  end

  test "solo plays only the soloed slot", %{listener: l} do
    d1("bd*8")
    d2("hh*8")
    solo(:d2)
    # drain whatever was already sent, then check
    Process.sleep(200)
    drain(l)
    {_, args} = recv_play(l)
    assert args["s"] == "hh"
    unsolo()
  end

  defp drain(l) do
    case :gen_udp.recv(l, 0, 0) do
      {:ok, _} -> drain(l)
      _ -> :ok
    end
  end

  test "~m sigil checks syntax at compile time" do
    assert_raise Cyclone.Mini.ParseError, fn -> Code.eval_string(~S|use Cyclone; ~m"a [b"|) end

    assert_raise ArgumentError, ~r/unknown control/, fn ->
      Code.eval_string(~S|use Cyclone; ~m"a"nope|)
    end

    assert ~m"0 2"note |> first_cycle() |> Enum.map(& &1.value) == [%{note: 0}, %{note: 2}]
  end
end

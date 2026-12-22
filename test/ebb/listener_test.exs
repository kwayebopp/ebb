defmodule Ebb.ListenerTest do
  # Tidal's OSC control protocol (Sound.Tidal.Stream.Listen), over real UDP.
  use ExUnit.Case
  use Ebb
  import ExUnit.CaptureLog
  alias Ebb.Listener

  setup do
    {:ok, dirt} = :gen_udp.open(0, [:binary, active: false])
    {:ok, dirt_port} = :inet.port(dirt)

    start_supervised!(
      {Clock, name: :osc_clock, port: dirt_port, cps: 2.0, latency: 0.1, store: false}
    )

    listener =
      start_supervised!({Listener, name: :osc_listener, clock: :osc_clock, ctrl_port: 0})

    {:ok, out} = :gen_udp.open(0, [:binary])
    %{dirt: dirt, out: out, ctrl: Listener.port(listener)}
  end

  defp send_osc(%{out: out, ctrl: port}, address, args \\ []),
    do: :ok = :gen_udp.send(out, ~c"127.0.0.1", port, OSC.message(address, args))

  # UDP is asynchronous: retry until the clock shows the change.
  defp eventually(check, tries \\ 50) do
    if check.() do
      true
    else
      if tries == 0, do: flunk("condition never became true")
      Process.sleep(10)
      eventually(check, tries - 1)
    end
  end

  defp drain(l) do
    case :gen_udp.recv(l, 0, 0) do
      {:ok, _} -> drain(l)
      _ -> :ok
    end
  end

  # The next /dirt/play args whose sound is `s` (or any sound).
  defp next_play(l, s) do
    {:ok, {_, _, packet}} = :gen_udp.recv(l, 0, 2000)
    {:bundle, _, [{:message, "/dirt/play", args}]} = OSC.decode(packet)
    args = args |> Enum.chunk_every(2) |> Map.new(fn [k, v] -> {k, v} end)
    if args["s"] == s, do: args, else: next_play(l, s)
  end

  defp sounds_for(l, ms) do
    Process.sleep(ms)
    collect(l, MapSet.new())
  end

  defp collect(l, acc) do
    case :gen_udp.recv(l, 0, 0) do
      {:ok, {_, _, p}} ->
        {:bundle, _, [{:message, _, args}]} = OSC.decode(p)

        collect(
          l,
          MapSet.put(
            acc,
            args |> Enum.chunk_every(2) |> Map.new(fn [k, v] -> {k, v} end) |> Map.get("s")
          )
        )

      _ ->
        acc
    end
  end

  test "/ctrl sets a number that cf reads", %{dirt: dirt} = ctx do
    Clock.play(:osc_clock, :d1, s("bd*4") |> cutoff(cf("knob", 0.1) |> mul(1000)))
    assert_in_delta next_play(dirt, "bd")["cutoff"], 100.0, 1.0e-6

    send_osc(ctx, "/ctrl", ["knob", 0.25])
    eventually(fn -> Clock.controls(:osc_clock)["knob"] == 0.25 end)
    drain(dirt)
    assert_in_delta next_play(dirt, "bd")["cutoff"], 250.0, 1.0e-6

    # integer keys and values work too, as in Tidal
    send_osc(ctx, "/ctrl", [7, 3])
    eventually(fn -> Clock.controls(:osc_clock)["7"] == 3 end)
    assert ci("7") |> Pattern.query_arc(0, 1, %{"7" => 3}) |> Enum.map(& &1.value) == [3]
    assert ci("7") |> first_cycle() |> Enum.map(& &1.value) == [0]
  end

  test "a string /ctrl value is a mini-notation pattern for cp", %{dirt: dirt} = ctx do
    Clock.play(:osc_clock, :d1, s(cp("beat")))
    assert sounds_for(dirt, 200) == MapSet.new()

    send_osc(ctx, "/ctrl", ["beat", "hh*2 cp"])
    assert next_play(dirt, "hh")["s"] == "hh"
  end

  test "mute, unmute, solo, silence and hush by Tidal id", %{dirt: dirt} = ctx do
    Clock.play(:osc_clock, :d1, s("bd*4"))
    Clock.play(:osc_clock, :d2, s("hh*4"))

    send_osc(ctx, "/mute", [1])
    eventually(fn -> MapSet.member?(:sys.get_state(:osc_clock).muted, :d1) end)
    drain(dirt)
    assert sounds_for(dirt, 300) == MapSet.new(["hh"])
    assert Map.has_key?(Clock.slots(:osc_clock), :d1)

    send_osc(ctx, "/unmute", ["1"])
    send_osc(ctx, "/solo", ["d1"])
    eventually(fn -> :sys.get_state(:osc_clock).solo == [:d1] end)
    drain(dirt)
    assert sounds_for(dirt, 300) == MapSet.new(["bd"])

    send_osc(ctx, "/unsoloAll")
    send_osc(ctx, "/muteAll")
    eventually(fn -> MapSet.size(:sys.get_state(:osc_clock).muted) == 2 end)
    send_osc(ctx, "/unmuteAll")
    send_osc(ctx, "/silence", [2])
    eventually(fn -> Map.keys(Clock.slots(:osc_clock)) == [:d1] end)
    assert MapSet.size(:sys.get_state(:osc_clock).muted) == 0

    send_osc(ctx, "/hush")
    eventually(fn -> Clock.slots(:osc_clock) == %{} end)
  end

  test "tempo, cycle and nudge", ctx do
    send_osc(ctx, "/setcps", [0.75])
    eventually(fn -> Clock.cps(:osc_clock) == 0.75 end)
    send_osc(ctx, "/setbpm", [120.0])
    eventually(fn -> Clock.cps(:osc_clock) == 0.5 end)

    send_osc(ctx, "/setCycle", [10.0])
    eventually(fn -> abs(Clock.cycle(:osc_clock) - 10) < 0.2 end)
    send_osc(ctx, "/resetCycles")
    eventually(fn -> Clock.cycle(:osc_clock) < 0.2 end)

    send_osc(ctx, "/nudgeAll", [{:double, 0.05}])
    eventually(fn -> :sys.get_state(:osc_clock).nudge_us == 50_000 end)
  end

  test "nudge shifts event timestamps", %{dirt: dirt} = ctx do
    Clock.play(:osc_clock, :d1, s("bd"))
    {:ok, {_, _, p}} = :gen_udp.recv(dirt, 0, 2000)
    {:bundle, t0, _} = OSC.decode(p)

    send_osc(ctx, "/nudgeAll", [{:double, 0.25}])
    eventually(fn -> :sys.get_state(:osc_clock).nudge_us == 250_000 end)
    drain(dirt)
    {:ok, {_, _, p}} = :gen_udp.recv(dirt, 0, 2000)
    {:bundle, t1, _} = OSC.decode(p)
    # at 2 cps one bd per 0.5 s; the nudged one is 0.25 s off the grid
    off = rem(t1 - t0, 500_000)
    assert_in_delta off, 250_000, 5_000
  end

  test "unknown messages, unknown slots and junk are logged", ctx do
    log =
      capture_log(fn ->
        send_osc(ctx, "/frobnicate", [1])
        send_osc(ctx, "/mute", ["no_such_slot_xyz"])
        :gen_udp.send(ctx.out, ~c"127.0.0.1", ctx.ctrl, "junk")
        Process.sleep(100)
      end)

    assert log =~ "ebb: unhandled OSC /frobnicate [1]"
    assert log =~ ~s|ebb: OSC names no known slot: "no_such_slot_xyz"|
    assert log =~ "ebb: ignored a malformed OSC packet (4 bytes)"
    assert Process.alive?(Process.whereis(:osc_listener))
  end

  test "slot names from the network never become atoms", ctx do
    # warm up the code paths (loading modules adds atoms of its own)
    capture_log(fn ->
      send_osc(ctx, "/mute", ["warm_up_name"])
      Process.sleep(50)
    end)

    atoms = :erlang.system_info(:atom_count)

    capture_log(fn ->
      for i <- 1..20, do: send_osc(ctx, "/solo", ["fresh_name_#{i}"])
      send_osc(ctx, "/ctrl", ["fresh_key", 1])
      eventually(fn -> Clock.controls(:osc_clock)["fresh_key"] == 1 end)
    end)

    assert :erlang.system_info(:atom_count) == atoms
  end

  test "a named slot from p/2 is found by name", ctx do
    Clock.play(:osc_clock, :drums, s("bd"))
    send_osc(ctx, "/mute", ["drums"])
    eventually(fn -> MapSet.member?(:sys.get_state(:osc_clock).muted, :drums) end)
  end

  test "a taken port is reported, not fatal", %{ctrl: port} do
    log =
      capture_log(fn ->
        assert Listener.start_link(name: :second_listener, clock: :osc_clock, ctrl_port: port) ==
                 :ignore
      end)

    assert log =~ "ebb: OSC control port #{port} unavailable"
  end
end

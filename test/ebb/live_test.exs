defmodule Ebb.LiveTest do
  # Uses the globally named clock, so not async.
  use ExUnit.Case
  use Ebb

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
             ~s|ebb: :d1 not changed: mini: expected ")" but the pattern ended at column 7: bd(3,8‸\n|

    assert Clock.slots().d1 |> first_cycle() |> hd() |> Map.get(:value) == "bd"
  end

  # Plays "bomb" until `at` cycles, then raises: passes the cycle-0 check
  # that d1 runs, but fails later while playing.
  defp bomb_after(at) do
    limit = Fraction.new(round(at * 1000), 1000)
    ok = Pattern.reify("bomb")

    Pattern.new(fn st ->
      if Fraction.gte?(st.span.begin, limit), do: raise("boom"), else: Pattern.query(ok, st)
    end)
  end

  # Waits for a packet whose sound is `s`, skipping others.
  defp await_sound(l, s) do
    {_, args} = recv_play(l)
    if args["s"] == s, do: args, else: await_sound(l, s)
  end

  test "a pattern that fails while playing falls back to that slot's previous one", %{listener: l} do
    d1("hh*4")
    d2("cp")
    d1(bomb_after(Clock.cycle() + 0.5))
    assert Clock.slots().d1 |> first_cycle() |> hd() |> Map.get(:value) == "bomb"

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        Process.sleep(600)
        drain(l)
        assert await_sound(l, "hh")
      end)

    assert log =~ "ebb: :d1 failed: boom; back to its previous pattern"
    assert Clock.slots().d1 |> first_cycle() |> hd() |> Map.get(:value) == "hh"
    assert Clock.slots().d2 |> first_cycle() |> hd() |> Map.get(:value) == "cp"
  end

  test "a failing pattern with no earlier one stops its slot only" do
    d2("cp")
    d1(bomb_after(Clock.cycle() + 0.25))

    log = ExUnit.CaptureLog.capture_log(fn -> Process.sleep(500) end)

    assert log =~ "ebb: :d1 stopped: boom"
    assert Map.keys(Clock.slots()) == [:d2]
  end

  defp fail_after(at, failure) do
    limit = Fraction.new(round(at * 1000), 1000)
    ok = Pattern.reify("bomb")

    Pattern.new(fn st ->
      if Fraction.gte?(st.span.begin, limit), do: failure.(), else: Pattern.query(ok, st)
    end)
  end

  test "throw and exit in a playing pattern fall back instead of crashing the clock",
       %{listener: l} do
    clock = Process.whereis(Clock)

    for {failure, text} <- [
          {fn -> throw(:oops) end, "** (throw) :oops"},
          {fn -> exit(:gone) end, "** (exit) :gone"}
        ] do
      d1("hh*4")
      d1(fail_after(Clock.cycle() + 0.25, failure))

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          Process.sleep(500)
          drain(l)
          assert await_sound(l, "hh")
        end)

      assert log =~ "ebb: :d1 failed: #{text}; back to its previous pattern"
    end

    assert Process.whereis(Clock) == clock
  end

  test "d1 and once report a throw or an unsendable value and keep the clock" do
    clock = Process.whereis(Clock)
    boom = Pattern.new(fn _ -> throw(:oops) end)

    err = ExUnit.CaptureIO.capture_io(:stderr, fn -> assert d1(boom) == :error end)
    assert err == "ebb: :d1 not changed: ** (throw) :oops\n"

    err = ExUnit.CaptureIO.capture_io(:stderr, fn -> assert once(pure({:a, 1})) == :error end)
    assert err =~ "ebb: once: "

    assert Process.whereis(Clock) == clock
  end

  test "after a stall the clock skips missed events instead of sending a late burst",
       %{listener: l} do
    d1("hh*8")
    Process.sleep(200)
    clock = Process.whereis(Clock)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        :sys.suspend(clock)
        Process.sleep(1500)
        drain(l)
        :sys.resume(clock)
        Process.sleep(300)
      end)

    assert log =~ ~r/ebb: clock fell behind by 1\.\d s; skipped the missed events/

    now = System.os_time(:microsecond)
    times = collect_times(l)
    assert times != []
    assert Enum.all?(times, &(&1 > now - 300_000))
    # 0.3 s at 2 cps with hh*8 is about 5 events (plus those sent ahead);
    # the burst for the 1.5 s stall would add about 24
    assert length(times) < 14

    # and the ticks are back on a steady schedule, not firing back to back
    t0 = :sys.get_state(clock).ticks
    Process.sleep(500)
    assert (:sys.get_state(clock).ticks - t0) in 7..12
  end

  # Only what has already arrived: the clock keeps sending meanwhile.
  defp collect_times(l) do
    case :gen_udp.recv(l, 0, 0) do
      {:ok, {_, _, p}} ->
        {:bundle, t, _} = OSC.decode(p)
        [t | collect_times(l)]

      _ ->
        []
    end
  end

  test "a stray message to the clock is logged, not fatal" do
    clock = Process.whereis(Clock)
    log = ExUnit.CaptureLog.capture_log(fn -> send(clock, :junk) && Clock.cps() end)
    assert log =~ "ebb: clock ignored an unexpected message: :junk"
    assert Process.whereis(Clock) == clock
  end

  test "a misspelled control warns once per slot, with a suggestion", %{listener: l} do
    log =
      ExUnit.CaptureLog.capture_log(fn ->
        d1(s("bd*4") |> set(control(:gian, 1)) |> set(control(:wobble, 2)))
        await_sound(l, "bd")
        Process.sleep(700)
      end)

    assert log =~ "ebb: :d1 warning: unknown control :gian (did you mean :gain?)"
    assert length(String.split(log, "unknown control :gian")) == 2
    refute log =~ "wobble"

    # playing the slot again clears the list, so the warning comes back
    log =
      ExUnit.CaptureLog.capture_log(fn ->
        d1(s("bd") |> set(control(:gian, 1)))
        Process.sleep(300)
      end)

    assert log =~ "unknown control :gian"
  end

  test "stop forgets a slot's history" do
    d1("hh")
    stop(:d1)
    d1(bomb_after(Clock.cycle() + 0.25))

    log = ExUnit.CaptureLog.capture_log(fn -> Process.sleep(500) end)

    assert log =~ "ebb: :d1 stopped: boom"
    refute Map.has_key?(Clock.slots(), :d1)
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
    assert_raise Ebb.Mini.ParseError, fn -> Code.eval_string(~S|use Ebb; ~m"a [b"|) end

    assert_raise ArgumentError, ~r/unknown control/, fn ->
      Code.eval_string(~S|use Ebb; ~m"a"nope|)
    end

    assert ~m"0 2"note |> first_cycle() |> Enum.map(& &1.value) == [%{note: 0}, %{note: 2}]
  end
end

defmodule Ebb.RobustTest do
  # Heavy patterns, clock restarts and unhush, on clocks of their own.
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Ebb.{Clock, Fraction, Pattern}

  setup do
    {:ok, l} = :gen_udp.open(0, [:binary, active: false])
    {:ok, port} = :inet.port(l)
    %{l: l, port: port}
  end

  defp clock(name, opts) do
    spec = {Clock, opts ++ [name: name, cps: 2.0, latency: 0.1, store: false]}
    start_supervised!(Supervisor.child_spec(spec, id: name))
  end

  # Plays "bomb" until `at` cycles, then runs `bad`.
  defp bad_after(at, bad) do
    limit = Fraction.new(round(at * 1000), 1000)
    ok = Pattern.reify("bomb")

    Pattern.new(fn st ->
      if Fraction.gte?(st.span.begin, limit), do: bad.(), else: Pattern.query(ok, st)
    end)
  end

  defp first_value(server, slot),
    do: Clock.slots(server)[slot] |> Pattern.first_cycle() |> hd() |> Map.get(:value)

  test "a slot that hangs is killed and falls back; the clock keeps time", %{port: port} do
    c = clock(:hang_clock, port: port)
    Clock.play(:hang_clock, :d1, "hh*8")
    Clock.play(:hang_clock, :d2, "cp")

    Clock.play(
      :hang_clock,
      :d2,
      bad_after(Clock.cycle(:hang_clock) + 0.25, fn -> Process.sleep(:infinity) end)
    )

    log =
      capture_log(fn ->
        Process.sleep(400)
        t0 = :sys.get_state(c).ticks
        Process.sleep(500)
        # about 10 ticks in 0.5 s: the hang never held the clock up for long
        assert (:sys.get_state(c).ticks - t0) in 7..12
      end)

    assert log =~
             "ebb: :d2 failed: took longer than 40 ms to compute; is the pattern too heavy?; back to its previous pattern"

    assert first_value(:hang_clock, :d2) == "cp"
    assert first_value(:hang_clock, :d1) == "hh"
  end

  test "a slot that eats memory is killed and falls back", %{port: port} do
    clock(:mem_clock, port: port, query_max_heap: 1_000_000)
    Clock.play(:mem_clock, :d1, "cp")

    Clock.play(
      :mem_clock,
      :d1,
      bad_after(Clock.cycle(:mem_clock) + 0.25, fn ->
        _ = List.duplicate(:x, 20_000_000) |> length()
        []
      end)
    )

    log = capture_log(fn -> Process.sleep(500) end)
    assert log =~ "ebb: :d1 failed: used too much memory; is the pattern too heavy?"
    assert first_value(:mem_clock, :d1) == "cp"
  end

  test "d1's own check gives up on a pattern that hangs", %{port: port} do
    clock(:check_clock, port: port)
    hang = Pattern.new(fn _ -> Process.sleep(:infinity) end)
    {us, result} = :timer.tc(fn -> Clock.play(:check_clock, :d1, hang) end)

    assert result ==
             {:error, "took longer than 1000 ms to compute cycle 0; is the pattern too heavy?"}

    assert us < 1_500_000
    assert Clock.slots(:check_clock) == %{}
  end

  test "a restarted clock carries on with the same slots, tempo and phase", %{port: port} do
    start_supervised!({Ebb.Slots, name: :restart_store})
    old = clock(:restart_clock, port: port, store: :restart_store)

    Clock.play(:restart_clock, :d1, "hh*4")
    Clock.play(:restart_clock, :d2, "cp")
    Clock.play(:restart_clock, :d2, "sd")
    Clock.solo(:restart_clock, [:d1])
    Clock.setcps(:restart_clock, 1.5)
    Process.sleep(100)
    before = Clock.cycle(:restart_clock)
    t0 = System.monotonic_time(:microsecond)

    log =
      capture_log(fn ->
        Process.exit(old, :kill)
        wait_for_new(:restart_clock, old)
        # the name is registered before init runs: wait for init to finish
        Clock.cps(:restart_clock)
      end)

    assert log =~ "ebb: clock restarted; still playing [:d1, :d2]"
    assert Clock.slots(:restart_clock) |> Map.keys() |> Enum.sort() == [:d1, :d2]
    assert first_value(:restart_clock, :d2) == "sd"
    assert Clock.cps(:restart_clock) == 1.5
    assert :sys.get_state(:restart_clock).solo == [:d1]
    # history came back too: sd's predecessor is cp
    assert [cp] = :sys.get_state(:restart_clock).history[:d2]
    assert cp |> Pattern.first_cycle() |> hd() |> Map.get(:value) == "cp"

    # same phase: the cycle moved on by the elapsed time at 1.5 cps
    elapsed = (System.monotonic_time(:microsecond) - t0) / 1_000_000
    assert_in_delta Clock.cycle(:restart_clock), before + elapsed * 1.5, 0.05
  end

  defp wait_for_new(name, old) do
    case Process.whereis(name) do
      pid when is_pid(pid) and pid != old -> pid
      _ -> Process.sleep(10) && wait_for_new(name, old)
    end
  end

  test "unhush brings back what hush stopped", %{port: port} do
    clock(:hush_clock, port: port)
    Clock.play(:hush_clock, :d1, "hh")
    Clock.play(:hush_clock, :d2, "cp")
    Clock.hush(:hush_clock)
    # a second hush of silence must not forget the first
    Clock.hush(:hush_clock)
    assert Clock.slots(:hush_clock) == %{}

    Clock.play(:hush_clock, :d2, "sd")
    Clock.play(:hush_clock, :d3, "bd")
    assert Clock.unhush(:hush_clock) == :ok

    assert Clock.slots(:hush_clock) |> Map.keys() |> Enum.sort() == [:d1, :d2, :d3]
    # what was played after the hush wins
    assert first_value(:hush_clock, :d2) == "sd"
    assert Clock.unhush(:hush_clock) == :nothing
  end
end

defmodule Ebb.MixerTest do
  # Mixer strips: what they do to events, and what clients see of them.
  use ExUnit.Case, async: false
  alias Ebb.{Clock, OSC, Server, Strip}
  import Ebb.Controls, only: [s: 1, gain: 2]
  import Ebb.Live, only: [mix: 1, mix: 2]

  setup context do
    {:ok, dirt} = :gen_udp.open(0, [:binary, active: false])
    {:ok, port} = :inet.port(dirt)
    start_supervised!({Ebb.Slots, name: :mix_store})
    start_supervised!({Clock, port: port, cps: 4.0, latency: 0.1, store: :mix_store})

    server =
      start_supervised!(
        {Server, [name: :mix_srv, server_port: 0] ++ Map.get(context, :server, [])}
      )

    %{dirt: dirt, port: Server.port(server)}
  end

  defp connect(port) do
    {:ok, conn} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, packet: :line, active: false])
    conn
  end

  defp tell(conn, req), do: :ok = :gen_tcp.send(conn, [JSON.encode!(req), ?\n])

  defp next(conn, ms \\ 2000) do
    with {:ok, line} <- :gen_tcp.recv(conn, 0, ms), do: JSON.decode!(line)
  end

  defp ask(conn, req) do
    tell(conn, req)
    next(conn)
  end

  # The controls of the next event for sound `s`, from now on.
  defp heard(dirt, s) do
    drain(dirt)
    wait(dirt, s, 40)
  end

  defp drain(dirt), do: with({:ok, _} <- :gen_udp.recv(dirt, 0, 0), do: drain(dirt))

  defp wait(_dirt, _s, 0), do: nil

  defp wait(dirt, s, tries) do
    case :gen_udp.recv(dirt, 0, 400) do
      {:ok, {_, _, packet}} ->
        {:bundle, _, [{:message, "/dirt/play", args}]} = OSC.decode(packet)
        args = args |> Enum.chunk_every(2) |> Map.new(fn [k, v] -> {k, v} end)
        if args["s"] == s, do: args, else: wait(dirt, s, tries - 1)

      {:error, :timeout} ->
        nil
    end
  end

  describe "a strip" do
    defp strip(changes) do
      {:ok, change} = Strip.check(changes)
      Strip.change(Strip.default(), change)
    end

    defp through(changes, controls), do: Strip.apply(strip(changes), controls)

    test "level multiplies gain, and 0 sends nothing" do
      assert through([level: 0.5], %{s: "bd"}) == %{s: "bd", gain: 0.5}
      assert through([level: 0.5], %{gain: 0.8}) == %{gain: 0.4}
      assert through([level: 0.5], %{gain: Ebb.Fraction.new(1, 2)}) == %{gain: 0.25}
      assert through([level: 0], %{s: "bd"}) == nil
      assert through([level: 0.0], %{s: "bd"}) == nil
      assert through([level: -3], %{s: "bd"}) == nil
    end

    test "filter sets djf, in place of the pattern's, unless it is 0" do
      assert through([filter: -1], %{djf: 0.9}).djf == 0.0
      assert_in_delta through([filter: 0.4], %{}).djf, 0.7, 1.0e-9
      assert through([filter: 0], %{djf: 0.9}) == %{djf: 0.9}
    end

    test "reverb adds to room" do
      assert through([reverb: 0.3], %{}) == %{room: 0.3, size: 0.7}
      assert through([reverb: 0.5], %{room: 0.25, size: 0.2}) == %{room: 0.75, size: 0.2}
      assert through([reverb: 0.5], %{room: 0.8}).room == 1
    end

    test "delay adds to delay, in time with the cycle unless the event has a time" do
      assert through([delay: 0.25], %{}) ==
               %{delay: 0.25, delaytime: 3 / 16, lock: 1, delayfeedback: 0.5}

      assert through([delay: 0.25], %{delay: 0.5, delaytime: 0.2, delayfeedback: 0.1}) ==
               %{delay: 0.75, delaytime: 0.2, delayfeedback: 0.1}
    end

    test "the default changes nothing" do
      controls = %{s: "bd", gain: 0.8, room: 0.2, delay: 0.1, djf: 0.3}
      assert Strip.apply(Strip.default(), controls) == controls
    end

    test "numbers are clamped and anything else is refused" do
      assert strip(level: 9, filter: -2, reverb: 1.5, delay: -1) ==
               %{level: 1.5, filter: -1, reverb: 1, delay: 0}

      for {bad, msg} <- [
            {[level: "1"], "level must be a number"},
            {[level: nil], "level must be a number"},
            {[levle: 1], "not :levle"},
            {[reset: 1], "reset must be true or false"},
            {[1], "not 1"},
            {0.8, "expected changes such as level: 0.8"}
          ] do
        assert {:error, text} = Strip.check(bad)
        assert text =~ msg
      end
    end
  end

  test "mix changes only the keys given, returns the strip and resets" do
    assert mix(:d1) == %{level: 1, filter: 0, reverb: 0, delay: 0}
    assert mix(:d1, level: 0.8, filter: -0.4) == %{level: 0.8, filter: -0.4, reverb: 0, delay: 0}
    assert mix(:d1, reverb: 0.3).level == 0.8
    assert mix(:d2).level == 1
    assert_raise ArgumentError, ~r/^mix: level must be a number/, fn -> mix(:d1, level: :loud) end
    assert mix(:d1).level == 0.8
    assert mix(:d1, reset: true, delay: 0.1) == %{level: 1, filter: 0, reverb: 0, delay: 0.1}
    assert mix(:d1, reset: true) == Strip.default()
    assert Clock.strips() == %{}
  end

  test "mix reads well in evaluated code" do
    start_supervised!(Ebb.Eval)
    assert %{ok: true, value: value} = Ebb.Eval.eval("mix :d1, level: 0.8", "a.exs", 0, nil)
    assert value =~ "level: 0.8"

    assert %{ok: false, error: "a.exs:1: mix: a strip has" <> _} =
             Ebb.Eval.eval("mix :d1, levle: 0.8", "a.exs", 0, nil)
  end

  test "what SuperDirt gets, through new patterns, hush and a clock restart", %{dirt: dirt} do
    # before the slot plays
    mix(:d1, level: 0.5, reverb: 0.25)
    Clock.play(:d1, s("a*4") |> gain(0.5))
    Clock.play(:d2, s("b*4"))
    assert %{"gain" => 0.25, "room" => 0.25, "orbit" => 0} = heard(dirt, "a")
    assert heard(dirt, "b")["gain"] == nil
    # a bare word is a sound here too
    Clock.play(:d1, "c*4")
    assert %{"gain" => 0.5, "s" => "c"} = heard(dirt, "c")

    Clock.hush()
    Clock.unhush()
    assert heard(dirt, "c")["gain"] == 0.5

    # a once has no strip
    Clock.once(s("z"))
    assert heard(dirt, "z")["gain"] == nil

    mix(:d1, level: 0)
    Process.sleep(150)
    assert heard(dirt, "c") == nil
    mix(:d1, level: 0.25)
    assert heard(dirt, "c")["gain"] == 0.25

    ExUnit.CaptureLog.capture_log(fn ->
      pid = Process.whereis(Clock)
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, _, _, _}
      Process.sleep(200)
    end)

    assert mix(:d1).level == 0.25
    assert heard(dirt, "c")["gain"] == 0.25
  end

  test "level 0 sends no notes or highlights", %{port: port} do
    conn = connect(port)
    assert %{"ok" => true} = ask(conn, %{op: "notes", on: true})
    Clock.play(:d1, s("a*4"))
    assert %{"event" => "note"} = next(conn)
    mix(:d1, level: 0)
    Process.sleep(150)
    assert %{"ok" => true} = until_reply(conn)
    assert next(conn, 400) == {:error, :timeout}
  end

  defp until_reply(conn) do
    tell(conn, %{op: "ping"})
    Stream.repeatedly(fn -> next(conn) end) |> Enum.find(&is_map_key(&1, "ok"))
  end

  describe "the server" do
    defp show(slot, more \\ %{}) do
      flat = %{"muted" => false, "solo" => false, "level" => 1, "filter" => 0}
      Map.merge(Map.merge(flat, %{"slot" => slot, "reverb" => 0, "delay" => 0}), more)
    end

    test "sets strips and refuses nonsense", %{port: port} do
      c = connect(port)
      assert ask(c, %{id: 3, op: "mix", slot: "d1", level: 0.8}) == %{"id" => 3, "ok" => true}
      assert %{"ok" => true} = ask(c, %{op: "mix", slot: 1, filter: 7})
      assert mix(:d1) == %{level: 0.8, filter: 1, reverb: 0, delay: 0}

      assert %{"error" => "mix: level must be a number" <> _} =
               ask(c, %{op: "mix", slot: "d1", level: "0.5", delay: 0.5})

      assert %{"error" => "mix: give level" <> _} = ask(c, %{op: "mix", slot: "d1", levle: 1})
      assert %{"error" => "mix: slot names" <> _} = ask(c, %{op: "mix", slot: "a b", level: 1})
      assert %{"error" => "mix: bad slot" <> _} = ask(c, %{op: "mix", slot: nil, level: 1})
      assert %{"error" => "mix: missing" <> _} = ask(c, %{op: "mix", level: 1})
      assert mix(:d1) == %{level: 0.8, filter: 1, reverb: 0, delay: 0}
    end

    test "answers as Plink does where a slot or key is missing or wrong", %{port: port} do
      c = connect(port)

      # only mix works on a slot without a pattern
      for req <- [
            %{op: "mute", slot: "d3"},
            %{op: "unmute", slot: "d3"},
            %{op: "solo", slots: ["d3"]}
          ],
          do: assert(ask(c, req) == %{"error" => ~s|no slot "d3" is playing|})

      for slot <- ["d3", "pad"],
          do: assert(ask(c, %{op: "mix", slot: slot, level: 0.5}) == %{"ok" => true})

      assert %{"error" => _} = ask(c, %{op: "mix", slot: "d3"})

      # an unknown key is ignored next to a known one
      assert ask(c, %{op: "mix", slot: "d3", levle: 1, filter: 0.5}) == %{"ok" => true}
      assert mix(:d3) == %{level: 0.5, filter: 0.5, reverb: 0, delay: 0}

      # one bad setting, whichever it is, and none is changed
      good = %{level: 0.1, filter: 0.1, reverb: 0.1, delay: 0.1}

      for key <- Map.keys(good), bad <- ["x", nil, true, [1]] do
        req = Map.merge(good, %{key => bad, op: "mix", slot: "d3"})
        assert %{"error" => "mix: " <> _} = ask(c, req)
      end

      assert mix(:d3) == %{level: 0.5, filter: 0.5, reverb: 0, delay: 0}

      # the state comes again on subscribing again, and not when it is the same
      for _ <- 1..2 do
        assert ask(c, %{op: "mix", on: true}) == %{"ok" => true}
        assert next(c) == %{"event" => "mix", "slots" => []}
      end

      assert ask(c, %{op: "mix", slot: "d3", level: 0.5}) == %{"ok" => true}
      assert next(c, 200) == {:error, :timeout}
    end

    test "a named slot has one strip, whoever names it, and the network can't make many", %{
      port: port
    } do
      c = connect(port)
      name = "strip_never_an_atom"
      assert %{"ok" => true} = ask(c, %{op: "mix", slot: name, level: 0.5})
      assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
      assert %{"ok" => true} = ask(c, %{op: "mix", slot: "bass", level: 0.5})
      assert mix(:bass).level == 0.5

      for i <- 1..62,
          do: assert(%{"ok" => true} = ask(c, %{op: "mix", slot: "s#{i}", level: 0.5}))

      assert %{"error" => "mix: too many" <> _} = ask(c, %{op: "mix", slot: "s63", level: 0.5})
      assert %{"ok" => true} = ask(c, %{op: "mix", slot: "s1", level: 0.6})
      assert %{"ok" => true} = ask(c, %{op: "mix", slot: "d16", level: 0.6})
    end

    test "a subscriber sees the state at once and then every change", %{port: port} do
      for slot <- [:drums, :d10, :d2], do: Clock.play(slot, s("a"))
      mix(:d2, level: 0.5)
      # a strip without a pattern isn't shown
      mix(:d5, level: 0.5)
      c = connect(port)
      assert ask(c, %{id: 1, op: "mix", on: true}) == %{"id" => 1, "ok" => true}

      assert next(c) == %{
               "event" => "mix",
               "slots" => [show("d2", %{"level" => 0.5}), show("d10"), show("drums")]
             }

      changes = [
        {fn -> mix(:d2, delay: 0.25) end, show("d2", %{"level" => 0.5, "delay" => 0.25})},
        {fn -> Clock.mute(:d2) end,
         show("d2", %{"level" => 0.5, "delay" => 0.25, "muted" => true})},
        {fn -> mix(:d2, reset: true) end, show("d2", %{"muted" => true})},
        {fn -> Clock.unmute(:all) end, show("d2")},
        {fn -> Clock.solo([:d2]) end, show("d2", %{"solo" => true})},
        {fn -> Clock.solo([]) end, show("d2")}
      ]

      for {change, want} <- changes do
        change.()
        assert %{"slots" => [^want, %{"slot" => "d10"}, %{"slot" => "drums"}]} = next(c)
      end

      Clock.play(:d1, s("a"))
      assert %{"slots" => [%{"slot" => "d1"} | _]} = next(c)
      Clock.stop(:d1)
      assert %{"slots" => [%{"slot" => "d2"} | _]} = next(c)

      # nothing that it shows has changed
      Clock.play(:d2, s("b"))
      Clock.setcps(4.5)
      mix(:d2, level: 1)
      assert next(c, 200) == {:error, :timeout}

      Clock.hush()
      assert next(c)["slots"] == []
      Clock.unhush()
      assert length(next(c)["slots"]) == 3

      # subscribing again sends it again; leaving stops it
      assert %{"ok" => true} = ask(c, %{op: "mix", on: true})
      assert length(next(c)["slots"]) == 3
      assert %{"ok" => true} = ask(c, %{op: "mix", on: false})
      mix(:d2, level: 0.1)
      assert next(c, 200) == {:error, :timeout}
    end

    test "a slot that fails for good leaves the mixer", %{port: port} do
      c = connect(port)
      assert %{"ok" => true} = ask(c, %{op: "mix", on: true})
      assert %{"slots" => []} = next(c)

      ExUnit.CaptureLog.capture_log(fn ->
        bad = Ebb.Pattern.signal(fn t -> if Ebb.Fraction.to_float(t) > 0.5, do: raise("boom") end)
        GenServer.call(Clock, {:play, :d1, bad |> Ebb.Pattern.segment(8)})
        assert %{"event" => "mix", "slots" => [%{"slot" => "d1"}]} = next(c)
        assert %{"event" => "stopped", "slot" => "d1"} = next(c)
        assert %{"event" => "mix", "slots" => []} = next(c)
      end)
    end

    test "however fast a fader moves, the last state arrives", %{port: port} do
      Clock.play(:d1, s("a"))
      c = connect(port)
      assert %{"ok" => true} = ask(c, %{op: "mix", on: true})
      for i <- 1..2000, do: mix(:d1, level: i / 2000)

      last =
        Stream.repeatedly(fn -> next(c) end)
        |> Enum.find(&match?(%{"slots" => [%{"level" => level}]} when level == 1, &1))

      # the first state also had level 1, so look on for the end
      assert last
      assert final(c, last)["slots"] == [show("d1", %{"level" => 1.0})]
    end

    defp final(c, last) do
      case next(c, 300) do
        {:error, :timeout} -> last
        newer -> final(c, newer)
      end
    end

    test "the state survives a clock restart for a subscriber", %{port: port} do
      Clock.play(:d1, s("a"))
      c = connect(port)
      assert %{"ok" => true} = ask(c, %{op: "mix", on: true})
      assert %{"slots" => [_]} = next(c)

      ExUnit.CaptureLog.capture_log(fn ->
        ref = Process.monitor(Clock)
        Process.exit(Process.whereis(Clock), :kill)
        assert_receive {:DOWN, ^ref, _, _, _}
        Process.sleep(300)
      end)

      mix(:d1, level: 0.5)
      assert next(c)["slots"] == [show("d1", %{"level" => 0.5})]
    end

    @tag server: [server_token: "secret"]
    test "subscribing can carry the token", %{port: port} do
      c = connect(port)
      assert %{"error" => _} = ask(c, %{op: "mix", slot: "d1", level: 0.5})
      assert %{"error" => _} = ask(c, %{op: "mix", on: true, token: "wrong"})
      assert %{"ok" => true} = ask(c, %{op: "mix", on: true, token: "secret"})
      assert %{"event" => "mix", "slots" => []} = next(c)
      assert %{"ok" => true} = ask(c, %{op: "mix", slot: "d1", level: 0.5})
    end
  end
end

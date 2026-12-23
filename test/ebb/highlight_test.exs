defmodule Ebb.HighlightTest do
  # From code sent by an editor to the events that say which words sound.
  use ExUnit.Case, async: false
  alias Ebb.{Clock, Eval, Hap, Pattern, Server}

  setup context do
    {:ok, dirt} = :gen_udp.open(0, [:binary, active: false])
    {:ok, port} = :inet.port(dirt)
    start_supervised!({Clock, port: port, cps: 2.0, latency: 0.1})
    start_supervised!(Eval)

    server =
      start_supervised!(
        {Server, [name: :hl_srv, server_port: 0] ++ Map.get(context, :server, [])}
      )

    %{port: Server.port(server), dirt: dirt}
  end

  # The text each event of d1's first cycles points at, read back from `code`.
  defp words(code, opts \\ []) do
    line = Keyword.get(opts, :line, 0)
    assert %{ok: true} = Eval.eval(code, "a.exs", line, 7)
    lines = String.split(code, "\n")

    Clock.slots()[:d1]
    |> Pattern.query_arc(0, Keyword.get(opts, :cycles, 1))
    |> Enum.filter(&Hap.has_onset?/1)
    |> Enum.sort_by(&Ebb.Fraction.to_float(&1.whole.begin))
    |> Enum.map(fn hap ->
      for {"a.exs", 7, row, from, to} <- Map.get(hap.context, :locations, []), uniq: true do
        lines
        |> Enum.at(row - line)
        |> String.codepoints()
        |> Enum.slice(from, to - from)
        |> Enum.join()
      end
      |> Enum.sort()
    end)
  end

  test "plain strings, sigils and bare strings know their words" do
    assert words(~S|d1 s("bd [sn cp]")|) == [["bd"], ["sn"], ["cp"]]
    assert words(~S|d1 "bd sn"|) == [["bd"], ["sn"]]
    assert words(~S|d1 ~m"bd sn"s|) == [["bd"], ["sn"]]
    assert words(~S'"bd sn" |> s() |> d1') == [["bd"], ["sn"]]
    assert words(~S'"bd sn" |> s |> then(&p(:d1, &1))') == [["bd"], ["sn"]]
    assert words("d1 do\n  ~m\"bd\"s\n  \"hh\"\nend") |> Enum.sort() == [["bd"], ["hh"]]
    assert words(~S|x = "bd sn"; d1 s(x)|) == [["bd"], ["sn"]]
    assert words(~S|d1 ["bd", "sn"]|) == [["bd"], ["sn"]]
    assert words(~S|if true do d1(s("bd")) end|) == [["bd"]]
  end

  test "every word that shaped an event is there" do
    assert words(~S|d1 s("bd*2")|) == [["2", "bd"], ["2", "bd"]]
    assert words(~S|d1 n("0 .. 2")|) == List.duplicate(["0", "2"], 3)
    assert words(~S|d1 s("bd:3")|) == [["3", "bd"]]
    assert words(~S|d1 s("bd(3,8)")|) == List.duplicate(["3", "8", "bd"], 3)
    assert words(~S'd1 s("bd sn") |> gain("0.5 1")') == [["0.5", "bd"], ["1", "sn"]]
    assert words(~S'd1 s("bd") |> fast("2")') == [["2", "bd"], ["2", "bd"]]
    assert words(~S|d1 s("<bd sn>")|, cycles: 2) == [["bd"], ["sn"]]
    assert words(~S'd1 n("0 1") |> scale("c:minor")') |> hd() |> Enum.member?("0")
    assert words(~S'd1 n("[0,4]") |> arp("0 1")') |> length() == 2
    assert words(~S'd1 n("0 1") |> every(1, &add(&1, n("7")))') == [["0", "7"], ["1", "7"]]
    assert words(~S'd1 s("bd sn") |> within(0, 0.5, &fast(&1, "2"))') |> List.last() == ["sn"]
  end

  test "the same text twice points at each place" do
    code = ~S|d1 stack([s("bd"), s("bd")])|
    assert %{ok: true} = Eval.eval(code, "a.exs", 0, 7)
    haps = Clock.slots()[:d1] |> Pattern.first_cycle()
    assert [[{_, _, 0, 13, 15}], [{_, _, 0, 22, 24}]] = Enum.map(haps, & &1.context.locations)

    code = "d2 \"bd\"\nd1 \"bd\""
    assert %{ok: true} = Eval.eval(code, "a.exs", 0, 7)

    for {slot, row} <- [d2: 0, d1: 1] do
      assert [%{context: %{locations: [{_, _, ^row, 4, 6}]}}] =
               Clock.slots()[slot] |> Pattern.first_cycle()
    end
  end

  test "lines, columns after wide characters, and strings over several lines" do
    assert words("\n\nd1 s(\"bd sn\")", line: 40) == [["bd"], ["sn"]]
    assert words(~S|_ = "é😀"; d1 s("é bd")|) == [["é"], ["bd"]]
    assert words("d1 s(\"bd\n  sn cp\")") == [["bd"], ["sn"], ["cp"]]
    assert words("d1 s(\"\"\"\n  bd\n    sn\n\n  cp\n  \"\"\")") == [["bd"], ["sn"], ["cp"]]
    assert words("  d1 ~m\"\"\"\n  bd\n  sn\n  \"\"\"s") == [["bd"], ["sn"]]
  end

  test "escapes, interpolation and changed strings have no position" do
    assert words(~S|d1 s("bd\tsn")|) == [[], []]
    assert words(~S|x = "bd"; d1 s("#{x} sn")|) == [[], []]
    assert words(~S|d1 s("bd " <> "sn")|) == [[], []]
  end

  test "strings that are not values are left alone" do
    code = ~S'''
    x = case "bd" do
      "sn" -> "no"
      "bd" -> "bd cp"
    end
    %{"k" => y} = %{"k" => "hh"}
    f = fn "a" -> "b"; other -> other end
    "z" <> rest = "zq"
    defmodule Ebb.HighlightTest.Tmp do
      @moduledoc "doc"
      def go("in"), do: "out"
    end
    d1 s(x)
    {y, f.("a"), rest, Ebb.HighlightTest.Tmp.go("in"), "a" == "a", ["l"], {"t", 1}, {1, "u", 3}}
    '''

    reply = Eval.eval(code, "a.exs", 0, 7)
    assert reply.error == nil
    assert reply.value == ~s|{"hh", "b", "q", "out", true, ["l"], {"t", 1}, {1, "u", 3}}|
    assert [_, _] = Clock.slots()[:d1] |> Pattern.first_cycle()
  end

  test "code without a gen is not tracked" do
    assert %{ok: true} = Eval.eval(~S|d1 s("bd")|, "a.exs", 0, nil)
    assert [%{context: context}] = Clock.slots()[:d1] |> Pattern.first_cycle()
    refute Enum.any?(context[:locations] || [], &match?({_, _, _, _, _}, &1))
  end

  # -- over the connection ---------------------------------------------------------

  defp connect(port) do
    {:ok, conn} =
      :gen_tcp.connect(~c"127.0.0.1", port, [:binary, packet: :line, active: false])

    conn
  end

  defp ask(conn, req) do
    :ok = :gen_tcp.send(conn, [JSON.encode!(req), ?\n])
    next(conn)
  end

  defp next(conn, timeout \\ 2000) do
    with {:ok, line} <- :gen_tcp.recv(conn, 0, timeout), do: JSON.decode!(line)
  end

  test "a subscriber gets each event; others and unsubscribed ones don't", %{port: port} do
    [conn, other] = [connect(port), connect(port)]
    assert ask(conn, %{op: "highlights", on: true, id: 1}) == %{"ok" => true, "id" => 1}
    # asking twice doesn't send everything twice
    assert ask(conn, %{op: "highlights", on: true}) == %{"ok" => true}

    before = System.os_time(:microsecond) / 1_000_000
    assert %{ok: true} = Eval.eval(~S|d1 s("bd hh")|, "set.exs", 6, 3)
    first = next(conn)

    assert %{"event" => "highlight", "slot" => "d1", "color" => nil, "dur" => dur} = first
    assert_in_delta dur, 0.25, 1.0e-6
    assert first["ranges"] in [[["set.exs", 3, 6, 6, 8]], [["set.exs", 3, 6, 9, 11]]]
    assert first["time"] > before and first["time"] < before + 1
    second = next(conn)
    assert_in_delta second["time"] - first["time"], 0.25, 0.001

    assert {:error, :timeout} = next(other, 200)
    :ok = :gen_tcp.send(conn, ~s|{"op":"highlights","on":false}\n|)
    assert eventually_ok(conn)
    assert {:error, :timeout} = next(conn, 600)
  end

  defp eventually_ok(conn) do
    case next(conn) do
      %{"ok" => true} -> true
      %{"event" => _} -> eventually_ok(conn)
    end
  end

  test "once has no slot, color comes along, and trees send nothing", %{port: port} do
    conn = connect(port)
    assert %{"ok" => true} = ask(conn, %{op: "highlights", on: true})
    assert %{"ok" => true} = ask(conn, %{op: "play", slot: "d2", pattern: ["s", "hh*8"]})
    code = ~S'once s("bd") |> color("red")'
    assert %{ok: true} = Eval.eval(code, "a.exs", 0, 1)
    assert %{"slot" => nil, "color" => "red", "ranges" => [_, _]} = next(conn)
    assert %{"error" => _} = ask(conn, %{op: "highlights"})
  end

  test "time and dur follow what SuperDirt does with the event", %{port: port} do
    conn = connect(port)
    assert %{"ok" => true} = ask(conn, %{op: "highlights", on: true})

    # one event of a cycle, 0.5 s at 2 cps
    for {controls, dur} <- [
          {"", 0.5},
          {"|> legato(0.5)", 0.25},
          {"|> clip(2) |> legato(0.5)", 0.5},
          {"|> duration(0.25) |> clip(2)", 0.25},
          {"|> legato(\"x\")", 0.5}
        ] do
      assert %{ok: true} = Eval.eval("once s(\"bd\") #{controls}", "a.exs", 0, 1)
      assert_in_delta next(conn)["dur"], dur, 1.0e-6, controls
    end

    now = System.os_time(:microsecond) / 1_000_000
    assert %{ok: true} = Eval.eval(~S'once s("bd") |> nudge(5)', "a.exs", 0, 1)
    assert_in_delta next(conn)["time"] - now, 5.1, 0.5
  end

  test "the note feed tells what plays, separately from highlights", %{port: port} do
    [notes, lights] = [connect(port), connect(port)]
    assert ask(notes, %{op: "notes", on: true, id: 2}) == %{"ok" => true, "id" => 2}
    assert %{"ok" => true} = ask(lights, %{op: "highlights", on: true})

    play = fn code, gen ->
      assert %{ok: true} = Eval.eval(code, "a.exs", 0, gen)
      note = next(notes)
      assert Map.keys(note) |> Enum.sort() == ~w(color dur event n note orbit s slot time)
      note
    end

    assert %{"event" => "note", "slot" => nil, "s" => "bd", "n" => 3, "note" => nil, "dur" => 0.5} =
             play.(~S'once s("bd:3")', nil)

    assert {:error, :timeout} = next(lights, 100)

    assert %{"s" => "superpiano", "n" => nil, "note" => -3, "color" => "red"} =
             play.(~S'once note("a4") |> s("superpiano") |> color("red")', 1)

    assert %{"event" => "highlight"} = next(lights)
    assert %{"s" => nil, "n" => 0.5, "note" => nil} = play.(~S'once n(0.5)', nil)
    # a bare string plays as a sound
    assert %{"s" => "hh", "n" => nil} = play.(~S'once "hh"', nil)
    # what isn't a number is null
    assert %{"note" => nil} = play.(~S'once control(:note, "x") |> s("bd")', nil)

    first = play.(~S'once n("[0,4,7]") |> s("superpiano")', nil)
    assert Enum.sort([first["n"], next(notes)["n"], next(notes)["n"]]) == [0, 4, 7]

    assert %{"ok" => true} = ask(notes, %{op: "play", slot: "d2", pattern: ["s", "cp"]})
    assert %{"slot" => "d2", "s" => "cp"} = next(notes)
    :ok = Clock.hush()
    Process.sleep(200)
    :ok = :gen_tcp.send(notes, ~s|{"op":"notes","on":false}\n|)
    assert eventually_ok(notes)
    assert %{ok: true} = Eval.eval(~S'once s("bd")', "a.exs", 0, 1)
    assert {:error, :timeout} = next(notes, 200)
  end

  test "d1 to d12 have their own orbits, unless the pattern sets one", %{port: port, dirt: dirt} do
    notes = connect(port)
    assert %{"ok" => true} = ask(notes, %{op: "notes", on: true})

    code = ~S'''
    d1 "a"
    d2 s("b")
    d12 s("c")
    d14 s("d")
    d3 s("e") |> orbit(7)
    d4 stack([s("f") |> orbit(0), s("g")])
    p :drums, s("h")
    d5 s("i") |> orbit(2.5)
    '''

    assert %{ok: true} = Eval.eval(code, "a.exs", 0, nil)
    expected = %{"a" => 0, "b" => 1, "c" => 11, "d" => 0, "e" => 7, "f" => 0, "g" => 3}
    expected = Map.merge(expected, %{"h" => 0, "i" => 2})
    assert Map.new(1..9, fn _ -> with(m <- next(notes), do: {m["s"], m["orbit"]}) end) == expected

    sent =
      Map.new(1..9, fn _ ->
        {:ok, {_, _, packet}} = :gen_udp.recv(dirt, 0, 2000)
        {:bundle, _, [{:message, "/dirt/play", args}]} = Ebb.OSC.decode(packet)
        args = args |> Enum.chunk_every(2) |> Map.new(fn [k, v] -> {k, v} end)
        {args["s"], args["orbit"]}
      end)

    # nothing is sent for d13 to d16 or a named slot
    assert sent == Map.merge(expected, %{"d" => nil, "h" => nil, "i" => 2.5})
    # and the pattern itself is unchanged
    assert [%{value: %{s: "b"} = value}] = Clock.slots()[:d2] |> Pattern.first_cycle()
    refute Map.has_key?(value, :orbit)

    Clock.hush()
    assert %{ok: true} = Eval.eval(~S'once s("z")', "a.exs", 0, nil)
    assert wait_for_note(notes, "z")["orbit"] == 0
  end

  defp wait_for_note(conn, s),
    do: with(%{"s" => other} when other != s <- next(conn), do: wait_for_note(conn, s))

  test "color never reaches SuperDirt" do
    assert Clock.dirt_args(%{s: "bd", color: "red"}, 1.0, 0.0, 1.0) |> Enum.member?("color") ==
             false

    assert [%{value: %{color: "#f00"}}] = Ebb.Controls.colour("#f00") |> Pattern.first_cycle()
  end

  @tag server: [server_token: "secret"]
  test "the request can carry the token", %{port: port} do
    conn = connect(port)
    assert %{"error" => _} = ask(conn, %{op: "highlights", on: true})
    assert %{"error" => _} = ask(conn, %{op: "highlights", on: true, token: "wrong"})
    assert %{"error" => _} = ask(conn, %{op: "notes", on: true, token: "wrong"})
    assert %{"ok" => true} = ask(conn, %{op: "notes", on: true, token: "secret"})
    assert %{"ok" => true} = ask(conn, %{op: "highlights", on: true})
  end

  test "a client that stops reading is dropped and the clock keeps time", %{port: port} do
    {:ok, stuck} =
      :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false, recbuf: 1024, buffer: 1024])

    :ok = :gen_tcp.send(stuck, ~s|{"op":"highlights","on":true}\n|)
    words = Enum.map_join(1..200, " ", &"w#{&1}")
    assert %{ok: true} = Eval.eval(~s|d1 s("[#{words}]*4")|, String.duplicate("x", 2000), 0, 1)
    wait_until(fn -> Registry.lookup(Ebb.Events, :highlights) != [] end)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        wait_until(fn -> Registry.lookup(Ebb.Events, :highlights) == [] end)
      end)

    refute log =~ "fell behind"
    assert Clock.slots() |> Map.keys() == [:d1]
  end

  defp wait_until(fun, tries \\ 150) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("never happened")
      true -> Process.sleep(50) && wait_until(fun, tries - 1)
    end
  end
end

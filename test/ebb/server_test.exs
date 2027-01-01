defmodule Ebb.ServerTest do
  # The JSON pattern server, over real TCP.
  use ExUnit.Case
  use Ebb
  import ExUnit.CaptureLog
  alias Ebb.Server

  setup context do
    {:ok, dirt} = :gen_udp.open(0, [:binary, active: false])
    {:ok, dirt_port} = :inet.port(dirt)

    start_supervised!(
      {Clock, name: :srv_clock, port: dirt_port, cps: 2.0, latency: 0.1, store: false}
    )

    opts = [name: :srv, clock: :srv_clock, server_port: 0] ++ Map.get(context, :server, [])
    server = start_supervised!({Server, opts})
    {:ok, conn} = connect(Server.port(server))
    %{dirt: dirt, conn: conn, port: Server.port(server)}
  end

  defp connect(port),
    do: :gen_tcp.connect(~c"127.0.0.1", port, [:binary, packet: :line, active: false])

  defp ask(conn, req) do
    :ok = :gen_tcp.send(conn, [JSON.encode!(req), ?\n])
    answer(conn)
  end

  defp answer(conn) do
    {:ok, line} = :gen_tcp.recv(conn, 0, 3000)
    JSON.decode!(line)
  end

  defp next_play(dirt, s) do
    {:ok, {_, _, packet}} = :gen_udp.recv(dirt, 0, 2000)
    {:bundle, _, [{:message, "/dirt/play", args}]} = OSC.decode(packet)
    args = args |> Enum.chunk_every(2) |> Map.new(fn [k, v] -> {k, v} end)
    if args["s"] == s, do: args, else: next_play(dirt, s)
  end

  describe "Ebb.emit" do
    test "sends an event without a slot, and the connection lives on", %{conn: c, port: port} do
      {:ok, other} = connect(port)
      for conn <- [c, other], do: assert(%{"ok" => true} = ask(conn, %{op: "ping"}))

      assert Ebb.emit(%{event: :scene, name: "verse", bars: [1, %{beats: 4}]}) == :ok
      want = %{"event" => "scene", "name" => "verse", "bars" => [1, %{"beats" => 4}]}
      for conn <- [c, other], do: assert(answer(conn) == want)
      for conn <- [c, other], do: assert(%{"ok" => true} = ask(conn, %{op: "ping"}))

      Ebb.emit(%{"event" => "scene", "slot" => "d1"})
      assert answer(c) == %{"event" => "scene", "slot" => "d1"}
      Ebb.emit(%{event: "scene", slot: nil})
      assert answer(c) == %{"event" => "scene", "slot" => nil}
    end

    test "what can't be sent raises for the caller and disturbs nobody", %{conn: c} do
      assert %{"ok" => true} = ask(c, %{op: "ping"})
      assert_raise ArgumentError, ~r/needs a name/, fn -> Ebb.emit(%{name: "verse"}) end
      assert_raise ArgumentError, ~r/needs a name/, fn -> Ebb.emit(%{event: nil}) end
      assert_raise Protocol.UndefinedError, fn -> Ebb.emit(%{event: "scene", pid: self()}) end
      assert %{"ok" => true, "version" => _} = ask(c, %{op: "ping"})
    end

    @tag server: [server_token: "secret"]
    test "only reaches clients that are signed in", %{conn: c} do
      assert %{"error" => _} = ask(c, %{op: "ping"})
      Ebb.emit(%{event: "scene"})
      assert :gen_tcp.recv(c, 0, 150) == {:error, :timeout}
      assert %{"ok" => true} = ask(c, %{op: "hello", token: "secret"})
      Ebb.emit(%{event: "scene"})
      assert answer(c) == %{"event" => "scene"}
    end
  end

  test "play a tree, and hear it", %{conn: c, dirt: dirt} do
    tree = ["every", 1, ["fast", 2], ["#", ["s", "bd sd"], ["gain", 0.9]]]
    assert ask(c, %{id: 1, op: "play", slot: "d1", pattern: tree}) == %{"id" => 1, "ok" => true}
    assert_in_delta next_play(dirt, "sd")["gain"], 0.9, 1.0e-6
    assert ask(c, %{op: "slots"}) == %{"ok" => true, "slots" => ["d1"], "cps" => 2.0}
  end

  test "an error comes back and the old pattern keeps playing", %{conn: c} do
    assert %{"ok" => true} = ask(c, %{op: "play", slot: "d1", pattern: ["s", "bd"]})

    assert ask(c, %{id: 7, op: "play", slot: "d1", pattern: ["fsat", 2, "bd"]}) ==
             %{"id" => 7, "error" => ~s|tree: unknown function "fsat" (did you mean fast?)|}

    assert %{"error" => "mini:" <> _} = ask(c, %{op: "play", slot: "d1", pattern: "bd("})
    assert Clock.slots(:srv_clock) |> Map.keys() == [:d1]
  end

  test "query returns events without playing them", %{conn: c} do
    assert ask(c, %{op: "query", pattern: ["n", "0 [1 2]"]}) == %{
             "ok" => true,
             "events" => [
               %{"begin" => 0.0, "end" => 0.5, "value" => %{"n" => 0}},
               %{"begin" => 0.5, "end" => 0.75, "value" => %{"n" => 1}},
               %{"begin" => 0.75, "end" => 1.0, "value" => %{"n" => 2}}
             ]
           }

    assert %{"events" => evs} = ask(c, %{op: "query", pattern: "a b", from: 1, to: 3})
    assert length(evs) == 4
    assert %{"error" => "query:" <> _} = ask(c, %{op: "query", pattern: "a", from: 0, to: 100})
    assert Clock.slots(:srv_clock) == %{}
  end

  test "stop, mute, solo, hush, unhush, tempo", %{conn: c} do
    for slot <- ["d1", "d2", "drums"],
        do: assert(%{"ok" => true} = ask(c, %{op: "play", slot: slot, pattern: "bd"}))

    assert Clock.slots(:srv_clock) |> Map.keys() |> Enum.sort_by(&to_string/1) == [
             :d1,
             :d2,
             "drums"
           ]

    assert %{"ok" => true} = ask(c, %{op: "mute", slot: "drums"})
    assert MapSet.member?(:sys.get_state(:srv_clock).muted, "drums")
    assert %{"ok" => true} = ask(c, %{op: "unmute", slot: "all"})
    assert %{"ok" => true} = ask(c, %{op: "solo", slots: ["d1", "drums"]})
    assert :sys.get_state(:srv_clock).solo == [:d1, "drums"]
    assert %{"error" => ~s|no slot "d9" is playing|} = ask(c, %{op: "solo", slots: ["d9"]})
    assert %{"ok" => true} = ask(c, %{op: "solo", slots: []})
    assert %{"ok" => true} = ask(c, %{op: "stop", slot: "d2"})
    assert %{"ok" => true} = ask(c, %{op: "setbpm", value: 120})
    assert Clock.cps(:srv_clock) == 0.5
    assert %{"ok" => true} = ask(c, %{op: "hush"})
    assert Clock.slots(:srv_clock) == %{}
    assert %{"ok" => true} = ask(c, %{op: "unhush"})
    assert map_size(Clock.slots(:srv_clock)) == 2
  end

  test "slot names from the network never become atoms", %{conn: c} do
    ask(c, %{op: "play", slot: "warm_up", pattern: "bd"})
    atoms = :erlang.system_info(:atom_count)
    for i <- 1..20, do: ask(c, %{op: "play", slot: "s#{i}", pattern: ["s", "bd"]})
    assert :erlang.system_info(:atom_count) == atoms
    assert %{"error" => "slot names" <> _} = ask(c, %{op: "play", slot: "../x", pattern: "bd"})
  end

  test "bad requests get one-line errors and the connection stays up", %{conn: c} do
    assert ask(c, %{op: "frob"}) == %{"error" => ~s|unknown op "frob"|}
    assert ask(c, %{op: "play"}) == %{"error" => "play: missing or wrong fields"}
    assert ask(c, %{}) == %{"error" => ~s|a request needs an "op"|}
    :gen_tcp.send(c, "{not json\n")
    assert answer(c) == %{"error" => "not valid JSON"}
    :gen_tcp.send(c, "[1]\n")
    assert answer(c) == %{"error" => "a request is a JSON object"}
    assert %{"ok" => true, "version" => _, "cps" => 2.0} = ask(c, %{op: "ping"})
  end

  test "a later failure is pushed to the client", %{conn: c} do
    assert %{"ok" => true} = ask(c, %{op: "play", slot: "d1", pattern: "bd"})
    limit = Fraction.new(1, 2)
    ok = Pattern.reify("bomb")

    bomb =
      Pattern.new(fn st ->
        if Fraction.gte?(st.span.begin, limit), do: raise("boom"), else: Pattern.query(ok, st)
      end)

    capture_log(fn ->
      :ok = Clock.play(:srv_clock, :d1, bomb)
      assert %{"event" => "failed", "slot" => "d1", "message" => msg} = answer(c)
      assert msg =~ "boom; back to its previous pattern"
    end)
  end

  test "an over-long request is refused and the connection carries on", %{conn: c} do
    :gen_tcp.send(c, [String.duplicate("x", 200_000), ?\n])
    assert answer(c) == %{"error" => "request longer than 65536 bytes"}
    assert %{"ok" => true} = ask(c, %{op: "ping"})
  end

  @tag server: [server_token: "s3cret"]
  test "a token, when set, is needed first", %{conn: c} do
    assert %{"error" => "send {" <> _} = ask(c, %{op: "ping"})
    assert %{"error" => _} = ask(c, %{op: "hello", token: "wrong"})
    assert %{"ok" => true} = ask(c, %{op: "hello", token: "s3cret"})
    assert %{"ok" => true} = ask(c, %{op: "ping"})
  end

  test "a non-loopback host without a token is refused" do
    log =
      capture_log(fn ->
        assert Server.start_link(name: :open_srv, server_host: "0.0.0.0", server_port: 0) ==
                 :ignore
      end)

    assert log =~ "needs server_token set"
  end
end

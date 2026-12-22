# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.EvalTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  import Ebb.Live, only: [eval_source: 1, eval_source: 4]
  alias Ebb.{Clock, Eval}

  setup do
    {:ok, sock} = :gen_udp.open(0, [:binary, active: false])
    {:ok, port} = :inet.port(sock)
    start_supervised!({Clock, port: port, cps: 2.0, latency: 0.1})
    start_supervised!({Eval, timeout: 500})
    :ok
  end

  test "plays, and returns the slots, value and gen" do
    code = ~S'''
    d1 s("bd sn")
    p :drums, s("hh")
    1 + 1
    '''

    assert eval_source(code, "a.exs", 0, 3) == %{
             ok: true,
             slots: ["d1", "drums"],
             value: "2",
             output: "",
             gen: 3,
             error: nil,
             errors: []
           }

    assert Clock.slots() |> Map.keys() |> Enum.sort() == [:d1, :drums]
  end

  test "variables and imports last between evaluations, also after an error" do
    assert %{ok: true} = eval_source(~S|kick = s("bd*4"); import Bitwise|)
    assert %{ok: false} = eval_source("kick = 1; raise \"no\"")
    assert %{ok: true, slots: ["d1"]} = eval_source("d1 kick")
    assert %{ok: true, value: "8"} = eval_source("1 <<< 3")
  end

  test "errors carry a 0-based line, and the text the 1-based one" do
    for code <- [
          "\nd1 s(",
          "\nd1 nope",
          "\nnope(1)",
          "\nraise \"boom\"",
          "\nthrow :x",
          "\n1 + )",
          "\n[1}",
          "\nd1 ~m\"bd [\""
        ] do
      reply = eval_source(code, "a.exs", 6, 4)
      assert %{ok: false, slots: [], value: nil, gen: 4, errors: [error]} = reply

      assert %{slot: nil, line: 7, message: message} = error,
             "#{inspect(code)}: #{inspect(error)}"

      refute message =~ "a.exs"
      assert reply.error == "a.exs:8: " <> message
    end

    assert eval_source("nope").error =~ ~s(undefined variable "nope")
    assert %{ok: false, errors: [%{message: "exit: :x"}]} = eval_source("exit :x")
  end

  test "rejected patterns carry their slot and line, and later code still runs" do
    code = ~S"""
    d1 "bd"
    for _ <- [1] do
      d2 "bd ["
    end
    "bd ["
    |> then(&p(:drums, &1))
    once "sn ["
    d3 do
      s("bd")
    end
    """

    capture_io(:stderr, fn ->
      reply = eval_source(code)
      assert %{ok: false, slots: ["d1", "d3"], value: nil, errors: errors} = reply

      assert [{"d2", 2}, {"drums", 4}, {nil, 6}] = Enum.map(errors, &{&1.slot, &1.line})
      assert hd(errors).message =~ ":d2 not changed: "
      assert reply.error =~ "editor:3: :d2 not changed: "
      assert reply.error =~ "\neditor:7: once: "
    end)

    assert %{ok: false, slots: ["d3"]} = eval_source(~S|d3 "bd"; raise "boom"|)
  end

  test "printed text is returned, and long text is cut" do
    assert %{output: "é\n1\n", value: "1"} = eval_source(~S|IO.puts("é"); IO.inspect(1)|)
    assert %{output: output} = eval_source(~S|IO.write(String.duplicate("é", 10_001))|)
    assert output == String.duplicate("é", 10_000) <> "…"
    assert %{output: output} = eval_source(~S|IO.write(String.duplicate("é", 10_000))|)
    assert output == String.duplicate("é", 10_000)
    assert %{value: value} = eval_source(~S|String.duplicate("a", 3000)|)
    assert String.length(value) == 2001 and String.ends_with?(value, "…")
  end

  test "code that never ends is stopped and the next one runs" do
    reply = eval_source(~S|d1 "bd"; IO.puts("hi"); Process.sleep(:infinity)|)
    message = "still running after 500 ms; stopped"

    assert %{ok: false, slots: ["d1"], output: "hi\n", value: nil, error: ^message} = reply
    assert reply.errors == [%{slot: nil, line: nil, message: message}]
    assert %{ok: true} = eval_source("1")

    for {code, value} <- [
          {"", "nil"},
          {"# c", "nil"},
          {"(1; 2)", "2"},
          {"(1)", "1"},
          {"[1, 2]", "[1, 2]"},
          {"(1; 2)\n3", "3"}
        ] do
      assert %{ok: true, value: ^value} = eval_source(code)
    end
  end

  test "request takes base64 and prints one line of JSON" do
    b64 = &Base.encode64/1
    out = capture_io(fn -> Eval.request(b64.(~S|d1 "é"|), b64.("a b.exs"), 0, nil) end)
    assert [json] = String.split(out, "\n", trim: true)
    reply = JSON.decode!(json)
    assert %{"ok" => true, "slots" => ["d1"], "gen" => nil} = reply

    assert Enum.sort(Map.keys(reply)) == ~w(error errors gen ok output slots value)
  end

  test "without the evaluator it says so" do
    stop_supervised!(Eval)
    assert %{ok: false, error: "Ebb.Eval is not running"} = eval_source("1")
  end
end

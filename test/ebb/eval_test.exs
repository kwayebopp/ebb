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

    assert eval_source(code, "a.exs", 0, 3) ==
             %{ok: true, slots: ["d1", "drums"], value: "2", gen: 3}

    assert Clock.slots() |> Map.keys() |> Enum.sort() == [:d1, :drums]
  end

  test "variables and imports last between evaluations, also after an error" do
    assert %{ok: true} = eval_source(~S|kick = s("bd*4"); import Bitwise|)
    assert %{ok: false} = eval_source("kick = 1; raise \"no\"")
    assert %{ok: true, slots: ["d1"]} = eval_source("d1 kick")
    assert %{ok: true, value: "8"} = eval_source("1 <<< 3")
  end

  test "errors name the source and its 1-based line" do
    for code <- ["\nd1 s(", "\nd1 nope", "\nnope(1)", "\nraise \"boom\"", "\nd1 ~m\"bd [\""] do
      assert %{ok: false, error: error, slots: [], gen: 4} = eval_source(code, "a.exs", 6, 4)
      assert error =~ "a.exs:8", "#{inspect(code)} gave: #{error}"
    end

    assert eval_source("\nnope", "a.exs", 6, 4).error =~ ~s(undefined variable "nope")
    assert %{ok: false, error: "a.exs:1: throw: :x"} = eval_source("throw :x", "a.exs", 0, 1)
    assert %{ok: false} = eval_source("exit :x")
  end

  test "a rejected pattern is an error, and slots played before it are listed" do
    capture_io(:stderr, fn ->
      reply = eval_source(~S|d1 "bd"; d2 "bd ["; once "sn ["|)
      assert %{ok: false, slots: ["d1"], error: error} = reply
      assert error =~ ":d2 not changed: "
      assert error =~ "once: "
    end)

    assert %{ok: false, slots: ["d3"]} = eval_source(~S|d3 "bd"; raise "boom"|)
  end

  test "code that never ends is stopped and the next one runs" do
    assert %{ok: false, error: error} = eval_source("Process.sleep(:infinity)")
    assert error =~ "still running after 500 ms"
    assert %{ok: true} = eval_source("1")
  end

  test "request takes base64 and prints one line of JSON" do
    b64 = &Base.encode64/1
    out = capture_io(fn -> Eval.request(b64.(~S|d1 "é"|), b64.("a b.exs"), 0, nil) end)
    assert [json] = String.split(out, "\n", trim: true)
    assert %{"ok" => true, "slots" => ["d1"], "gen" => nil} = JSON.decode!(json)
  end

  test "without the evaluator it says so" do
    stop_supervised!(Eval)
    assert %{ok: false, error: "Ebb.Eval is not running"} = eval_source("1")
  end
end

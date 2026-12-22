defmodule Ebb.ControlsTest do
  use ExUnit.Case, async: true
  use Ebb
  doctest Ebb.Controls

  defp values(pat), do: pat |> first_cycle() |> Enum.map(& &1.value)

  test "s splits name:number" do
    assert values(s("bd:3 sd")) == [%{s: "bd", n: 3}, %{s: "sd"}]
    assert values(sound("hh")) == [%{s: "hh"}]
  end

  test "controls chain with structure from the left" do
    assert values(s("bd sd") |> gain("0.5 1 0.8")) == [
             %{s: "bd", gain: 0.5},
             %{s: "bd", gain: 1},
             %{s: "sd", gain: 1},
             %{s: "sd", gain: 0.8}
           ]

    assert values(s("bd") |> lpf(300) |> room(0.2)) == [%{s: "bd", cutoff: 300, room: 0.2}]
  end

  test "note names, Tidal style (c5 = 0)" do
    assert values(note("c e g a4 cs5 eb")) == [0, 4, 7, -3, 1, 3] |> Enum.map(&%{note: &1})
    assert values(n("c6")) == [%{n: 12}]
    assert values(note("1.5")) == [%{note: 1.5}]
  end

  test "generic control" do
    assert values(control(:foo, "1")) == [%{foo: 1}]
  end

  test "s, n and note given a control map name the likely misplaced parenthesis" do
    for {f, what} <- [
          {&s/1, "sound names"},
          {&n/1, "numbers or note names"},
          {&note/1, "numbers or note names"}
        ] do
      e = assert_raise ArgumentError, fn -> values(f.("hh*2" |> gain(0.8))) end

      assert e.message =~
               "got a control map %{gain: 0.8} instead of #{what}; check the parentheses"
    end
  end

  test "a pattern whose own values are control maps still plays" do
    assert Ebb.Clock.dirt_args(%{s: "bd", gain: 0.8}, 1.0, 0.0, 1.0)
           |> Enum.chunk_every(2)
           |> Map.new(&List.to_tuple/1)
           |> Map.take(["s", "gain"]) == %{"s" => "bd", "gain" => 0.8}
  end

  test "non-number factors fail with a clear message" do
    for f <- [&fast/2, &slow/2, &ply/2] do
      e = assert_raise ArgumentError, fn -> values(f.("bd sd", "x")) end
      assert e.message == ~s|expected a number, got "x"|
    end
  end

  test "add on control maps" do
    assert values(n("0 2") |> add(n(12))) == [%{n: 12}, %{n: 14}]
  end
end

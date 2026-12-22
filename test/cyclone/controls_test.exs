defmodule Cyclone.ControlsTest do
  use ExUnit.Case, async: true
  use Cyclone
  doctest Cyclone.Controls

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

  test "add on control maps" do
    assert values(n("0 2") |> add(n(12))) == [%{n: 12}, %{n: 14}]
  end
end

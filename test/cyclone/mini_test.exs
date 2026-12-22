defmodule Cyclone.MiniTest do
  use ExUnit.Case, async: true
  alias Cyclone.{Mini, Pattern}

  defp values(code, b \\ 0, e \\ 1) do
    code
    |> Mini.parse!()
    |> Pattern.query_arc(b, e)
    |> Pattern.sort_haps()
    |> Enum.map(& &1.value)
  end

  test "words are strings, numbers are numbers" do
    assert values("bd 1 -2 0.5 .25 c#4") == ["bd", 1, -2, 0.5, 0.25, "c#4"]
  end

  test "ranges also work directly after a number (Strudel reads `0..3` as one word)" do
    assert values("0..3") == [0, 1, 2, 3]
    assert values("3..1") == [3, 2, 1]
  end

  test "tail makes lists" do
    assert values("bd:3") == [["bd", 3]]
  end

  test "haps remember their source location" do
    [a, b] = "a  bc" |> Mini.parse!() |> Pattern.first_cycle()
    assert a.context.locations == [{0, 1}]
    assert b.context.locations == [{3, 5}]
  end

  test "euclid with only pulses segments" do
    assert length(values("a(4)")) == 4
  end

  test "^ marks the step source" do
    assert Mini.parse!("a [^b c]").steps == Cyclone.Fraction.new(4)
    assert Mini.parse!("a [b c]").steps == Cyclone.Fraction.new(2)
  end

  test "parse errors carry a position" do
    assert {:error, msg} = Mini.parse("a [b c")
    assert msg == ~s|mini: expected "]" but the pattern ended at column 7: a [b c‸|

    assert_raise Mini.ParseError,
                 ~s|mini: unexpected "]" at column 3: a ‸] b|,
                 fn ->
                   Mini.parse!("a ] b")
                 end

    assert {:error, _} = Mini.parse("")
    assert {:error, _} = Mini.parse("a $ b")
  end
end

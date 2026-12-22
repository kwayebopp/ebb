defmodule Cyclone.PatternTest do
  use ExUnit.Case, async: true
  use Cyclone

  # {whole, value} for haps whose whole equals their part, else {whole, part, value}
  defp haps(pat, b \\ 0, e \\ 1) do
    pat
    |> query_arc(b, e)
    |> sort_haps()
    |> Enum.map(fn h ->
      w = h.whole && "#{inspect(h.whole.begin)}-#{inspect(h.whole.end)}"
      p = "#{inspect(h.part.begin)}-#{inspect(h.part.end)}"
      if w == p, do: {w, h.value}, else: {w, p, h.value}
    end)
  end

  test "pure has one hap per cycle, split at cycle boundaries" do
    assert haps(pure(:x), Fraction.new(1, 2), 2) == [{"0-1", "1/2-1", :x}, {"1-2", :x}]
  end

  test "silence and gap" do
    assert haps(silence()) == []
    assert gap(3).steps == Fraction.new(3)
  end

  test "fastcat, slowcat and stack" do
    assert haps(fastcat([1, 2])) == [{"0-1/2", 1}, {"1/2-1", 2}]
    assert haps(slowcat([1, 2]), 0, 3) == [{"0-1", 1}, {"1-2", 2}, {"2-3", 1}]
    assert haps(stack([1, 2])) |> Enum.map(&elem(&1, 1)) |> Enum.sort() == [1, 2]
    assert haps(pure(1) |> stack(pure(2))) |> length() == 2
  end

  test "patterned arguments use inner join" do
    assert haps(fast("a b", "<1 2>"), 1, 2) == [
             {"1-5/4", "a"},
             {"5/4-3/2", "b"},
             {"3/2-7/4", "a"},
             {"7/4-2", "b"}
           ]
  end

  test "steps are tracked" do
    assert Mini.parse!("a b c").steps == Fraction.new(3)
    assert Mini.parse!("a b@3").steps == Fraction.new(4)
    assert fast("a b", 2).steps == Fraction.new(2)
    assert polymeter(["a b c", "d e"]).steps == Fraction.new(6)
    assert pace("a b c", 4) |> haps() |> length() == 4
    assert euclid("a", 3, 8).steps == Fraction.new(8)
  end

  test "bjorklund" do
    assert bjorklund(3, 8) == [true, false, false, true, false, false, true, false]
    assert bjorklund(5, 8) == [true, false, true, true, false, true, true, false]
    assert bjorklund(-3, 8) == [false, true, true, false, true, true, false, true]
  end

  test "shift operators" do
    assert haps(0.25 ~> fastcat([1, 2])) == haps(late(fastcat([1, 2]), 0.25))
    assert haps(0.25 <~ fastcat([1, 2])) == haps(early(fastcat([1, 2]), 0.25))
  end

  test "transformation shorthands" do
    base = "a b"
    expect = haps(every(base, 2, &fast(&1, 2)))
    assert haps(every(base, 2, fast: 2)) == expect
    assert haps(every(base, 2, {:fast, 2})) == expect
    assert haps(every(base, 2, :rev)) == haps(every(base, 2, &rev/1))

    assert haps(off("0", 0.5, add: 1, mul: 2)) == [
             {"-1/2-1/2", "0-1/2", 2},
             {"0-1", 0},
             {"1/2-3/2", "1/2-1", 2}
           ]

    assert_raise ArgumentError, ~r/unknown pattern function nope/, fn -> every(base, 2, :nope) end
  end

  test "segment gives structure to signals" do
    assert haps(segment(saw(), 2)) == [{"0-1/2", 0.0}, {"1/2-1", 0.5}]
  end

  test "random functions are deterministic" do
    assert haps(degrade("a*16"), 0, 4) == haps(degrade("a*16"), 0, 4)
    kept = haps(degrade("a*16"), 0, 4) |> length()
    assert kept > 16 and kept < 48
  end

  test "rand_cat picks one pattern per cycle" do
    values = rand_cat(["a", "b"]) |> haps(0, 8) |> Enum.map(&elem(&1, 1))
    assert length(values) == 8
    assert Enum.all?(values, &(&1 in ["a", "b"]))
  end

  test "when_ applies a function where the boolean pattern is true" do
    assert haps(when_("1 2", "true false", add: 10)) == [{"0-1/2", 11}, {"1/2-1", 2}]
  end

  test "inspect shows the first cycle" do
    assert inspect(Mini.parse!("a b")) == ~s(#Pattern<0:"a" 1/2:"b">)
  end
end

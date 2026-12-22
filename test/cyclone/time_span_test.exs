defmodule Cyclone.TimeSpanTest do
  use ExUnit.Case, async: true
  alias Cyclone.Fraction, as: F
  alias Cyclone.TimeSpan, as: T

  test "span_cycles splits at cycle boundaries" do
    assert T.span_cycles(T.new(F.new(1, 2), F.new(5, 2))) == [
             T.new(F.new(1, 2), 1),
             T.new(1, 2),
             T.new(2, F.new(5, 2))
           ]

    assert T.span_cycles(T.new(0, 1)) == [T.new(0, 1)]
    assert T.span_cycles(T.new(1, 1)) == [T.new(1, 1)]
  end

  test "intersection" do
    assert T.intersection(T.new(0, 1), T.new(F.new(1, 2), 2)) == T.new(F.new(1, 2), 1)
    assert T.intersection(T.new(0, 1), T.new(2, 3)) == nil
    # touching at the end of a non-zero span is not an intersection
    assert T.intersection(T.new(0, 1), T.new(1, 2)) == nil
    # a zero-width span inside another is
    assert T.intersection(T.new(0, 1), T.new(F.new(1, 2), F.new(1, 2))) ==
             T.new(F.new(1, 2), F.new(1, 2))
  end

  test "whole_cycle, cycle_arc, with_cycle" do
    assert T.whole_cycle(F.new(5, 4)) == T.new(1, 2)
    assert T.cycle_arc(T.new(F.new(5, 4), F.new(3, 2))) == T.new(F.new(1, 4), F.new(1, 2))
    assert T.with_cycle(T.new(F.new(5, 4), F.new(3, 2)), &F.mul(&1, 2)) == T.new(F.new(3, 2), 2)
  end
end

defmodule Cyclone.FractionTest do
  use ExUnit.Case, async: true
  alias Cyclone.Fraction, as: F

  test "normalises sign and common factors" do
    assert F.new(2, 4) == F.new(1, 2)
    assert F.new(1, -2) == %F{n: -1, d: 2}
    assert F.new(0, 5) == F.zero()
  end

  test "converts floats through their decimal form" do
    assert F.new(0.1) == F.new(1, 10)
    assert F.new(-1.25) == F.new(-5, 4)
    assert F.new(3.0) == F.new(3)
  end

  test "arithmetic" do
    assert F.add(F.new(1, 3), F.new(1, 6)) == F.new(1, 2)
    assert F.sub(1, F.new(1, 4)) == F.new(3, 4)
    assert F.mul(F.new(2, 3), 3) == F.new(2)
    assert F.div(1, F.new(2, 3)) == F.new(3, 2)
    assert_raise ArithmeticError, fn -> F.div(1, 0) end
  end

  test "sam, next_sam and cycle_pos, including negatives" do
    assert F.sam(F.new(7, 4)) == F.new(1)
    assert F.sam(F.new(-1, 4)) == F.new(-1)
    assert F.next_sam(F.new(-1, 4)) == F.zero()
    assert F.cycle_pos(F.new(-1, 4)) == F.new(3, 4)
    assert F.ceil(F.new(1, 4)) == F.one()
  end

  test "comparison" do
    assert F.lt?(F.new(1, 3), F.new(1, 2))
    assert F.max(F.new(1, 3), F.new(1, 2)) == F.new(1, 2)
    assert F.compare(F.new(2, 4), 0.5) == :eq
  end
end

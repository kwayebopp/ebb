# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Fraction do
  @moduledoc """
  Exact rational numbers, used for pattern time.

  A fraction is always normalised: the denominator is positive and
  numerator and denominator share no common factor, so two equal
  fractions are also structurally equal (`==` and pattern matching work).

  Floats are converted through their shortest decimal representation,
  so `new(0.1)` is `1/10` rather than the exact binary value.
  """

  import Kernel, except: [div: 2, floor: 1, ceil: 1, abs: 1, min: 2, max: 2]

  @enforce_keys [:n, :d]
  defstruct [:n, :d]

  @type t :: %__MODULE__{n: integer(), d: pos_integer()}
  @type like :: t() | integer() | float()

  @doc "Builds a fraction from an integer, float, fraction, or numerator/denominator pair."
  @spec new(like()) :: t()
  def new(%__MODULE__{} = f), do: f
  def new(n) when is_integer(n), do: %__MODULE__{n: n, d: 1}
  def new(x) when is_float(x), do: from_float(x)
  def new(other), do: raise(ArgumentError, "expected a number, got #{inspect(other)}")

  @spec new(integer(), integer()) :: t()
  def new(_n, 0), do: raise(ArithmeticError, "fraction with zero denominator")

  def new(n, d) when is_integer(n) and is_integer(d) do
    g = Integer.gcd(n, d)
    sign = if d < 0, do: -1, else: 1
    %__MODULE__{n: sign * Kernel.div(n, g), d: sign * Kernel.div(d, g)}
  end

  defp from_float(x) do
    s = Float.to_string(x)

    if String.contains?(s, "e") do
      {n, d} = Float.ratio(x)
      new(n, d)
    else
      [int, frac] = String.split(s, ".")
      d = Integer.pow(10, byte_size(frac))
      sign = if String.starts_with?(int, "-"), do: -1, else: 1
      whole = String.to_integer(int)
      new(whole * d + sign * String.to_integer(frac), d)
    end
  end

  def zero, do: %__MODULE__{n: 0, d: 1}
  def one, do: %__MODULE__{n: 1, d: 1}

  def add(a, b) do
    a = new(a)
    b = new(b)
    new(a.n * b.d + b.n * a.d, a.d * b.d)
  end

  def sub(a, b) do
    a = new(a)
    b = new(b)
    new(a.n * b.d - b.n * a.d, a.d * b.d)
  end

  def mul(a, b) do
    a = new(a)
    b = new(b)
    new(a.n * b.n, a.d * b.d)
  end

  def div(a, b) do
    a = new(a)
    b = new(b)
    if b.n == 0, do: raise(ArithmeticError, "division of fraction by zero")
    new(a.n * b.d, a.d * b.n)
  end

  def neg(a), do: mul(a, -1)

  def abs(a) do
    %__MODULE__{n: n, d: d} = new(a)
    %__MODULE__{n: Kernel.abs(n), d: d}
  end

  @doc "Largest integer not greater than the fraction, as a fraction."
  def floor(a) do
    a = new(a)
    new(Integer.floor_div(a.n, a.d))
  end

  def ceil(a) do
    a = new(a)
    new(-Integer.floor_div(-a.n, a.d))
  end

  @doc "Start of the cycle this time falls in."
  def sam(a), do: floor(a)
  @doc "Start of the next cycle."
  def next_sam(a), do: add(sam(a), 1)
  @doc "Position within the cycle, in [0, 1)."
  def cycle_pos(a), do: sub(a, sam(a))

  @spec compare(like(), like()) :: :lt | :eq | :gt
  def compare(a, b) do
    a = new(a)
    b = new(b)
    l = a.n * b.d
    r = b.n * a.d

    cond do
      l < r -> :lt
      l > r -> :gt
      true -> :eq
    end
  end

  def eq?(a, b), do: compare(a, b) == :eq
  def lt?(a, b), do: compare(a, b) == :lt
  def gt?(a, b), do: compare(a, b) == :gt
  def lte?(a, b), do: compare(a, b) != :gt
  def gte?(a, b), do: compare(a, b) != :lt

  def min(a, b), do: if(lte?(a, b), do: new(a), else: new(b))
  def max(a, b), do: if(gte?(a, b), do: new(a), else: new(b))

  def to_float(a) do
    a = new(a)
    a.n / a.d
  end

  @doc "Integer value if the fraction is whole, otherwise a float."
  def to_number(%__MODULE__{n: n, d: 1}), do: n
  def to_number(a), do: to_float(a)

  defimpl Inspect do
    def inspect(%{n: n, d: 1}, _opts), do: Integer.to_string(n)
    def inspect(%{n: n, d: d}, _opts), do: "#{n}/#{d}"
  end

  defimpl String.Chars do
    def to_string(f), do: Inspect.inspect(f, %Inspect.Opts{})
  end
end

# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.TimeSpan do
  @moduledoc """
  A span of time `[begin, end)` measured in cycles, with exact fractions.
  """

  alias Ebb.Fraction, as: F

  @enforce_keys [:begin, :end]
  defstruct [:begin, :end]

  @type t :: %__MODULE__{begin: F.t(), end: F.t()}

  @spec new(F.like(), F.like()) :: t()
  def new(b, e), do: %__MODULE__{begin: F.new(b), end: F.new(e)}

  @doc "The whole cycle that contains `t`."
  def whole_cycle(t), do: new(F.sam(t), F.next_sam(t))

  @doc """
  Splits the span at cycle boundaries. A zero-width span is returned as is.
  """
  @spec span_cycles(t()) :: [t()]
  def span_cycles(%__MODULE__{begin: b, end: e} = span) do
    if F.eq?(b, e), do: [span], else: do_span_cycles(b, e, F.sam(e), [])
  end

  defp do_span_cycles(b, e, end_sam, acc) do
    cond do
      not F.gt?(e, b) ->
        Enum.reverse(acc)

      F.eq?(F.sam(b), end_sam) ->
        Enum.reverse([new(b, e) | acc])

      true ->
        next = F.next_sam(b)
        do_span_cycles(next, e, end_sam, [new(b, next) | acc])
    end
  end

  @doc "Applies `fun` to both ends of the span."
  def with_time(%__MODULE__{begin: b, end: e}, fun), do: new(fun.(b), fun.(e))

  @doc "Applies `fun` to both ends relative to the cycle of the span's begin."
  def with_cycle(%__MODULE__{begin: b, end: e}, fun) do
    sam = F.sam(b)
    new(F.add(sam, fun.(F.sub(b, sam))), F.add(sam, fun.(F.sub(e, sam))))
  end

  @doc "The span shifted so that it starts within cycle 0."
  def cycle_arc(%__MODULE__{begin: b, end: e}) do
    sam = F.sam(b)
    new(F.sub(b, sam), F.sub(e, sam))
  end

  def duration(%__MODULE__{begin: b, end: e}), do: F.sub(e, b)
  def midpoint(%__MODULE__{begin: b, end: e}), do: F.add(b, F.div(F.sub(e, b), 2))

  @doc """
  Intersection of two spans, or `nil` when they don't meet. A zero-width
  intersection at the end of a non-zero-width span counts as no intersection.
  """
  @spec intersection(t(), t()) :: t() | nil
  def intersection(%__MODULE__{} = a, %__MODULE__{} = b) do
    ib = F.max(a.begin, b.begin)
    ie = F.min(a.end, b.end)

    cond do
      F.gt?(ib, ie) -> nil
      F.eq?(ib, ie) and F.eq?(ib, a.end) and F.lt?(a.begin, a.end) -> nil
      F.eq?(ib, ie) and F.eq?(ib, b.end) and F.lt?(b.begin, b.end) -> nil
      true -> new(ib, ie)
    end
  end

  def equals?(a, b), do: F.eq?(a.begin, b.begin) and F.eq?(a.end, b.end)

  defimpl Inspect do
    def inspect(%{begin: b, end: e}, _opts), do: "#{inspect(b)} → #{inspect(e)}"
  end
end

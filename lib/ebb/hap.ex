# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Hap do
  @moduledoc """
  A "happening": a value active over a span of time.

  `whole` is the full extent of the event (`nil` for continuous values from
  signals). `part` is the fragment of the whole that falls inside the span
  that was queried. An event should be triggered only from the fragment
  that holds its onset, see `has_onset?/1`.

  `context` carries metadata, such as the `:locations` in the mini-notation
  source that produced the hap.
  """

  alias Ebb.TimeSpan

  @enforce_keys [:whole, :part, :value]
  defstruct [:whole, :part, :value, context: %{}]

  @type t :: %__MODULE__{
          whole: TimeSpan.t() | nil,
          part: TimeSpan.t(),
          value: any(),
          context: map()
        }

  def new(whole, part, value, context \\ %{}),
    do: %__MODULE__{whole: whole, part: part, value: value, context: context}

  @doc """
  Merges two contexts. Keys from `b` win, except `:locations`, which are
  concatenated so a hap remembers every source position that produced it.
  """
  def combine_context(a, b) do
    locs = Map.get(a, :locations, []) ++ Map.get(b, :locations, [])
    a |> Map.merge(b) |> then(&if(locs == [], do: &1, else: Map.put(&1, :locations, locs)))
  end

  def whole_or_part(%__MODULE__{whole: nil, part: part}), do: part
  def whole_or_part(%__MODULE__{whole: whole}), do: whole

  @doc "True when the part starts where the whole starts."
  def has_onset?(%__MODULE__{whole: nil}), do: false

  def has_onset?(%__MODULE__{whole: w, part: p}),
    do: Ebb.Fraction.eq?(w.begin, p.begin)

  def with_span(%__MODULE__{whole: w, part: p} = hap, fun),
    do: %{hap | whole: w && fun.(w), part: fun.(p)}

  def with_value(%__MODULE__{} = hap, fun), do: %{hap | value: fun.(hap.value)}

  @doc "Whole duration of the event, or nil for continuous haps."
  def duration(%__MODULE__{whole: nil}), do: nil
  def duration(%__MODULE__{whole: w}), do: TimeSpan.duration(w)

  defimpl Inspect do
    def inspect(%{whole: w, part: p, value: v}, _opts) do
      value = Kernel.inspect(v)

      cond do
        is_nil(w) -> "~(#{inspect(p)} | #{value})"
        Ebb.TimeSpan.equals?(w, p) -> "[#{inspect(w)} | #{value}]"
        true -> "[#{inspect(w)} | part #{inspect(p)} | #{value}]"
      end
    end
  end
end

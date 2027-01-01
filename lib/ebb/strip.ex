# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Strip do
  @moduledoc """
  A slot's mixer strip: a level, a filter and two effect sends, applied to
  each of its events on the way to SuperDirt. See `Ebb.Live.mix/2`.

  | key | range | default | does |
  |---|---|---|---|
  | `level` | 0 to 1.5 | 1 | multiplies `gain`; at 0 nothing is sent |
  | `filter` | -1 to 1 | 0 | below 0 takes away highs, above 0 lows, in place of the pattern's `djf` |
  | `reverb` | 0 to 1 | 0 | adds to `room`; `size` is 0.7 unless the event has one |
  | `delay` | 0 to 1 | 0 | adds to `delay`; 3/16 of a cycle with feedback 0.5 unless the event says otherwise |

  A strip belongs to the slot's name and not to its pattern, so it can be set
  before the slot plays and stays when the pattern changes.
  """

  alias Ebb.Fraction

  @default %{level: 1, filter: 0, reverb: 0, delay: 0}
  @ranges %{level: {0, 1.5}, filter: {-1, 1}, reverb: {0, 1}, delay: {0, 1}}

  @doc "The strip of a slot that was never set."
  def default, do: @default

  @doc """
  Checks a change, such as `[level: 0.8]` or `[reset: true]`, and clamps its
  numbers. Returns `{:ok, change}` for `change/2`, or `{:error, message}`.
  """
  def check(changes) when is_list(changes) or (is_map(changes) and not is_struct(changes)) do
    Enum.reduce_while(changes, {:ok, %{}}, fn
      {:reset, reset}, {:ok, acc} when is_boolean(reset) ->
        {:cont, {:ok, Map.put(acc, :reset, reset)}}

      {key, x}, {:ok, acc} when is_map_key(@ranges, key) and is_number(x) ->
        {low, high} = @ranges[key]
        {:cont, {:ok, Map.put(acc, key, x |> max(low) |> min(high))}}

      {key, x}, _ when is_map_key(@ranges, key) ->
        {:halt, {:error, "#{key} must be a number, got #{inspect(x)}"}}

      {:reset, x}, _ ->
        {:halt, {:error, "reset must be true or false, got #{inspect(x)}"}}

      other, _ ->
        key = with {key, _} <- other, do: key
        {:halt, {:error, "a strip has level, filter, reverb and delay, not #{inspect(key)}"}}
    end)
  end

  def check(other), do: {:error, "expected changes such as level: 0.8, got #{inspect(other)}"}

  @doc "Applies a checked change. A reset comes before the other keys."
  def change(strip, change) do
    {reset, change} = Map.pop(change, :reset, false)
    Map.merge(if(reset, do: @default, else: strip), change)
  end

  @doc "An event's controls after the strip, or `nil` if it isn't to be sent."
  def apply(_strip = %{level: level}, _controls) when level == 0, do: nil

  def apply(strip, controls),
    do: controls |> level(strip) |> filter(strip) |> reverb(strip) |> delay(strip)

  defp level(controls, %{level: level}) when level == 1, do: controls
  defp level(controls, %{level: l}), do: Map.put(controls, :gain, number(controls[:gain], 1) * l)

  defp filter(controls, %{filter: f}) when f == 0, do: controls
  defp filter(controls, %{filter: f}), do: Map.put(controls, :djf, (f + 1) / 2)

  defp reverb(controls, %{reverb: r}) when r == 0, do: controls
  defp reverb(controls, %{reverb: r}), do: controls |> add(:room, r) |> default(:size, 0.7)

  defp delay(controls, %{delay: d}) when d == 0, do: controls

  defp delay(controls, %{delay: d}) do
    # with lock, delaytime is in cycles
    controls =
      if controls[:delaytime] == nil,
        do: Map.merge(controls, %{delaytime: 3 / 16, lock: 1}),
        else: controls

    controls |> add(:delay, d) |> default(:delayfeedback, 0.5)
  end

  defp add(controls, key, x), do: Map.put(controls, key, min(number(controls[key], 0) + x, 1))

  defp default(controls, key, x),
    do: if(controls[key] == nil, do: Map.put(controls, key, x), else: controls)

  defp number(%Fraction{} = f, _default), do: Fraction.to_float(f)
  defp number(x, _default) when is_number(x), do: x
  defp number(_, default), do: default
end

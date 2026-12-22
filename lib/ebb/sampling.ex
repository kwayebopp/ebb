# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Sampling do
  @moduledoc """
  Cutting samples up, after Tidal and Strudel: `chop`, `striate`,
  `slice`, `splice`, `loop_at` and `fit`.
  """

  import Kernel, except: [struct: 2]
  import Ebb.Pattern
  alias Ebb.Hap
  alias Ebb.Fraction, as: F

  @doc "Cuts each event's sample into `n` parts, played in turn within the event."
  def chop(pat, n) do
    patternify(pat, [n], fn p, [n] ->
      n = trunc(n)
      slices = for i <- 0..(n - 1)//1, do: %{begin: i / n, end: (i + 1) / n}

      p
      |> squeeze_bind(fn o -> fastcat(Enum.map(slices, &merge_slice(o, &1))) end)
      |> set_steps(p.steps && F.mul(p.steps, n))
    end)
  end

  # A slice of an event that is already a slice.
  defp merge_slice(%{begin: b, end: e} = o, %{begin: sb, end: se}) do
    d = e - b
    Map.merge(o, %{begin: b + sb * d, end: b + se * d})
  end

  defp merge_slice(%{} = o, slice), do: Map.merge(o, slice)
  defp merge_slice(o, slice), do: Map.merge(%{s: o}, slice)

  @doc "Plays part `i` of `n` of every event's sample, cycling through the parts."
  def striate(pat, n) do
    patternify(pat, [n], fn p, [n] ->
      n = trunc(n)

      p
      |> set(slowcat(for i <- 0..(n - 1)//1, do: %{begin: i / n, end: (i + 1) / n}))
      |> fast(n)
    end)
  end

  @doc """
  Plays slice `i` (a pattern) of the sample cut into `n` equal parts:
  `s("break") |> slice(8, "0 3 <2 5> 7")`.
  """
  def slice(pat, n, i), do: pat |> sliced(n, i) |> fmap(&Map.delete(&1, :_slices))

  defp sliced(pat, n, i) do
    pat = reify(pat)
    ipat = reify(i)

    n
    |> reify()
    |> inner_bind(fn n ->
      outer_bind(ipat, fn i ->
        outer_bind(pat, fn o ->
          o = if is_map(o), do: o, else: %{s: o}
          i = trunc(i)
          pure(Map.merge(o, %{begin: i / n, end: (i + 1) / n, _slices: n}))
        end)
      end)
    end)
  end

  @doc "As `slice/3`, changing `speed` so each slice fills its event."
  def splice(pat, n, i) do
    pat
    |> sliced(n, i)
    |> with_hap(fn h ->
      v = h.value
      d = h |> Hap.duration() |> F.to_float()
      speed = 1 / v._slices / d * Map.get(v, :speed, 1)
      %{h | value: v |> Map.delete(:_slices) |> Map.merge(%{speed: speed, unit: "c"})}
    end)
  end

  @doc "Fits a sample to `factor` cycles: slows `pat` and sets `speed` and `unit`."
  def loop_at(pat, factor) do
    patternify(pat, [factor], fn p, [f] ->
      p
      |> fmap(&Map.merge(&1, %{speed: 1 / f * Map.get(&1, :speed, 1), unit: "c"}))
      |> slow(f)
    end)
  end

  @doc "Sets `speed` (with `unit: \"c\"`) so each sample lasts `1 / n` of a cycle."
  def fit(pat, n) do
    patternify(pat, [n], fn p, [n] ->
      fmap(p, &Map.merge(&1, %{speed: 1 / n * Map.get(&1, :speed, 1), unit: "c"}))
    end)
  end
end

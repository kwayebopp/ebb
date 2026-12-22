# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Signals do
  @moduledoc """
  More signals and randomness, after Strudel's `signal.mjs` and Tidal:
  bipolar signals (`sine2`, `saw2` ...), `perlin`, `brand`, `randrun`,
  `choose`, `wchoose`, `shuffle`, `scramble`, `seed`, and value helpers
  (`range2`, `rangex`, `round_`, `floor_`, `ceil_`).

  `round_`, `floor_` and `ceil_` end in `_` so they don't clash with
  Kernel; trees from other languages call them `round`, `floor`, `ceil`.
  """

  import Kernel, except: [struct: 2]
  import Ebb.Pattern
  alias Ebb.Hap
  alias Ebb.Fraction, as: F

  # -- bipolar signals (-1 to 1) ------------------------------------------------

  @doc "Maps 0..1 to -1..1."
  def to_bipolar(pat), do: pat |> reify() |> fmap(&(&1 * 2 - 1))
  @doc "Maps -1..1 to 0..1."
  def from_bipolar(pat), do: pat |> reify() |> fmap(&((&1 + 1) / 2))

  @doc "Sine wave between -1 and 1."
  def sine2, do: signal(&:math.sin(2 * :math.pi() * &1))
  @doc "Cosine wave between -1 and 1."
  def cosine2, do: Ebb.Pattern._early(sine2(), F.new(1, 4))
  @doc "Saw wave between -1 and 1."
  def saw2, do: to_bipolar(saw())
  @doc "Falling saw wave between -1 and 1."
  def isaw2, do: to_bipolar(isaw())
  @doc "Square wave: 1 for the first half of each cycle, 0 for the second."
  def isquare, do: signal(&(1 - Float.floor(2 * (&1 - Float.floor(&1)))))
  @doc "Square wave between -1 and 1."
  def square2, do: to_bipolar(square())
  @doc "`isquare/0` between -1 and 1."
  def isquare2, do: to_bipolar(isquare())
  @doc "Triangle wave between -1 and 1."
  def tri2, do: to_bipolar(tri())
  @doc "Inverted triangle wave: rises, then falls."
  def itri, do: fastcat([saw(), isaw()])
  @doc "`itri/0` between -1 and 1."
  def itri2, do: to_bipolar(itri())

  # -- randomness -----------------------------------------------------------------

  @doc "Continuous random numbers between -1 and 1."
  def rand2, do: to_bipolar(rand())

  @doc "Random booleans, true with probability `p`."
  def brand_by(p), do: patternify(rand(), [p], fn r, [p] -> fmap(r, &(&1 < p)) end)
  @doc "Random booleans, true half the time."
  def brand, do: brand_by(0.5)

  @doc "Perlin noise between 0 and 1: smooth random curves, one bend a cycle."
  def perlin do
    new(fn st ->
      seed = Map.get(st.controls, :rand_seed, 0)
      [Hap.new(nil, st.span, perlin_at(F.to_float(st.span.begin), seed))]
    end)
  end

  defp perlin_at(t, seed) do
    ta = Float.floor(t)
    x = t - ta
    smoother = 6 * :math.pow(x, 5) - 15 * :math.pow(x, 4) + 10 * :math.pow(x, 3)
    ra = time_to_rand(ta + seed)
    rb = time_to_rand(ta + 1 + seed)
    ra + smoother * (rb - ra)
  end

  @doc "`0 .. n-1` in a random order, a new order each cycle."
  def randrun(n) when is_number(n) do
    n = trunc(n)

    if n < 1 do
      silence()
    else
      new(fn st ->
        seed = Map.get(st.controls, :rand_seed, 0)
        t = F.to_float(st.span.begin)
        cycle = Float.floor(t)

        order =
          rands_at(cycle + 0.5 + seed, n)
          |> Enum.with_index()
          |> Enum.sort_by(&elem(&1, 0))
          |> Enum.map(&elem(&1, 1))

        [Hap.new(nil, st.span, Enum.at(order, rem(trunc((t - cycle) * n), n)))]
      end)
      |> segment(n)
    end
  end

  def randrun(n), do: patternify(pure(nil), [n], fn _, [n] -> randrun(n) end)

  # Strudel's timeToRands: `n` numbers from one seed.
  defp rands_at(t, n) do
    frac = t / 300 - trunc(t / 300)
    seed = xorwise(trunc(frac * 536_870_912))

    {rands, _} =
      Enum.map_reduce(1..n, seed, fn _, s -> {rem(s, 536_870_912) / 536_870_912, xorwise(s)} end)

    rands
  end

  defp xorwise(x) do
    import Bitwise
    x = int32(x)
    a = int32(bxor(int32(x <<< 13), x))
    b = int32(bxor(a >>> 17, a))
    int32(bxor(int32(b <<< 5), b))
  end

  defp int32(x) do
    x = Bitwise.band(x, 0xFFFFFFFF)
    if x >= 0x80000000, do: x - 0x100000000, else: x
  end

  @doc """
  Picks from `xs` at random, continuously: `n(choose([0, 2, 7]))` with
  structure from elsewhere, e.g. `s("hh*8") |> n(segment(choose([0, 2]), 8))`.
  """
  def choose(xs) when is_list(xs), do: choose_with(rand(), xs)

  @doc "Picks from `xs` using `pat` (values 0..1) as the chooser."
  def choose_with(pat, xs) when is_list(xs) do
    xs = xs |> Enum.map(&reify/1) |> List.to_tuple()
    n = tuple_size(xs)

    if n == 0,
      do: silence(),
      else:
        pat
        |> reify()
        |> fmap(&elem(xs, &1 |> Kernel.*(n) |> floor() |> max(0) |> min(n - 1)))
        |> outer_join()
  end

  @doc "Alias of `rand_cat/1`: a random one of `pats` each cycle."
  def randcat(pats), do: rand_cat(pats)

  @doc """
  Picks from weighted choices: `wchoose([["bd", 3], ["sd", 1]])` is `bd`
  three times as often.
  """
  def wchoose(pairs), do: rand() |> wchoose_with(pairs) |> outer_join()
  @doc "As `wchoose/1`, one choice a cycle."
  def wchoose_cycles(pairs), do: rand() |> segment(1) |> wchoose_with(pairs) |> inner_join()
  @doc "Alias of `wchoose_cycles/1`."
  def wrandcat(pairs), do: wchoose_cycles(pairs)

  defp wchoose_with(pat, pairs) do
    pairs =
      Enum.map(pairs, fn
        [v, w] -> {reify(v), w / 1}
        {v, w} -> {reify(v), w / 1}
      end)

    total = pairs |> Enum.map(&elem(&1, 1)) |> Enum.sum()
    {cumulative, _} = Enum.map_reduce(pairs, 0.0, fn {v, w}, acc -> {{v, acc + w}, acc + w} end)
    {last, _} = List.last(cumulative)

    fmap(pat, fn r ->
      case Enum.find(cumulative, fn {_, c} -> c > r * total end) do
        {v, _} -> v
        nil -> last
      end
    end)
  end

  @doc "Sets the random seed for `rand` and everything built on it."
  def seed(pat, n) do
    patternify(
      pat,
      [n],
      fn p, [n] ->
        new(fn st -> query(p, %{st | controls: Map.put(st.controls, :rand_seed, n)}) end, p.steps)
      end,
      preserve_steps: true
    )
  end

  @doc "Alias of `degrade/1`."
  def deg(pat), do: degrade(pat)
  @doc "Alias of `degrade_by/2`."
  def deg_by(pat, x), do: degrade_by(pat, x)
  @doc "Keeps the half of events that `degrade/1` drops."
  def undegrade(pat), do: undegrade_by(pat, 0.5)

  @doc "Applies `f`, always (as Tidal's `always`)."
  def always(pat, f), do: to_fun(f).(reify(pat))
  @doc "Never applies `f`: for switching a `sometimes` off."
  def never(pat, _f), do: reify(pat)

  @doc "Splits each cycle into `n` parts and plays them in a random order."
  def shuffle(pat, n),
    do: patternify(pat, [n], fn p, [n] -> rearrange(randrun(n), trunc(n), p) end)

  @doc "Splits each cycle into `n` parts and picks `n` of them at random, with repeats."
  def scramble(pat, n),
    do: patternify(pat, [n], fn p, [n] -> rearrange(segment(irand(trunc(n)), n), trunc(n), p) end)

  defp rearrange(ipat, n, pat) do
    parts = for i <- 0..(n - 1)//1, do: zoom(pat, F.new(i, n), F.new(i + 1, n))
    parts = List.to_tuple(parts)
    ipat |> fmap(&(elem(parts, &1) |> repeat_cycles(n) |> fast(n))) |> inner_join()
  end

  # -- values ------------------------------------------------------------------------

  @doc "Scales -1..1 values to `lo..hi`."
  def range2(pat, lo, hi), do: pat |> from_bipolar() |> range(lo, hi)

  @doc "Scales 0..1 values to `lo..hi` exponentially (for frequencies)."
  def rangex(pat, lo, hi) do
    patternify(pat, [lo, hi], fn p, [lo, hi] ->
      p |> range(:math.log(lo), :math.log(hi)) |> fmap(&:math.exp/1)
    end)
  end

  @doc "Rounds numbers (and the numbers in control maps) to integers."
  def round_(pat), do: num_map(pat, &Kernel.round/1)
  @doc "Rounds numbers down."
  def floor_(pat), do: num_map(pat, &Kernel.floor/1)
  @doc "Rounds numbers up."
  def ceil_(pat), do: num_map(pat, &Kernel.ceil/1)

  defp num_map(pat, f) do
    pat
    |> reify()
    |> fmap(fn
      v when is_number(v) -> f.(v)
      %F{} = v -> v |> F.to_float() |> f.()
      %{} = m -> Map.new(m, fn {k, v} -> {k, if(is_number(v), do: f.(v), else: v)} end)
      v -> v
    end)
  end
end

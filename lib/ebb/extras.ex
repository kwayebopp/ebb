# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/core/controls.mjs),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal> (Sound.Tidal.UI), (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Extras do
  @moduledoc """
  Functions that need controls (`gain`, `speed`, ...) or that Tidal has
  and Strudel lacks: echoes, ghost notes, `chew`, `fix`/`contrast`,
  `sew`/`stitch`, `rot`, `rolled`, `quantise` and Tidal's euclid variants.

  All are imported by `use Ebb`, and work as transform shorthands
  (`every(4, :rolled)`, `fix(%{s: "sn"}, speed: 2)`).
  """

  import Kernel, except: [struct: 2]
  import Ebb.Pattern
  alias Ebb.{Controls, Hap, State, TimeSpan}
  alias Ebb.Fraction, as: F

  # -- building blocks (Strudel) ------------------------------------------

  @doc """
  Stacks `times` copies of `pat`, the `i`-th shifted `i * time` cycles
  later and passed through `f.(pattern, i)`:

      n("0") |> echo_with(4, 1/8, fn p, i -> add(p, n(i * 2)) end)
  """
  def echo_with(pat, times, time, f) when is_function(f, 2) do
    patternify(pat, [times, time], fn p, [times, time] ->
      times = trunc(times)

      if times < 1,
        do: silence(),
        else: stack(for(i <- 0..(times - 1), do: f.(late(p, F.mul(F.new(time), i)), i)))
    end)
  end

  @doc "Alias of `echo_with/4`."
  def stut_with(pat, times, time, f), do: echo_with(pat, times, time, f)

  @doc "`times` echoes, `time` cycles apart, each with gain multiplied by `feedback` once more."
  def echo(pat, times, time, feedback) do
    patternify(pat, [feedback], fn p, [fb] ->
      echo_with(p, times, time, fn q, i -> Controls.gain(q, :math.pow(fb, i)) end)
    end)
  end

  @doc "Like `echo/4` with the last two arguments swapped (Tidal's order)."
  def stut(pat, times, feedback, time), do: echo(pat, times, time, feedback)

  @doc "Swaps true and false (1 and 0) in a pattern of booleans."
  def inv(pat) do
    pat = reify(pat)
    pat |> fmap(&(not truthy?(&1))) |> set_steps(pat.steps)
  end

  @doc "Alias of `inv/1`."
  def invert(pat), do: inv(pat)

  @doc """
  Splits `pat` into `n` pieces per cycle and plays them in the order of
  `indices`, each squeezed into its index's event: `bite(4, "0 [2 1]")`.
  """
  def bite(pat, n, indices) do
    pat = reify(pat)

    indices
    |> reify()
    |> fmap(fn i ->
      fn n ->
        a = F.div(F.new(trunc(i)), F.new(n)) |> F.cycle_pos()
        zoom(pat, a, F.add(a, F.div(1, F.new(n))))
      end
    end)
    |> app_left(reify(n))
    |> squeeze_join()
  end

  @doc "Merges neighbouring fragments of the same event back into one."
  def defragment_haps(pat) do
    pat
    |> reify()
    |> discrete_only()
    |> with_haps(fn haps, _ ->
      haps
      |> Enum.group_by(&{&1.whole, &1.value})
      |> Enum.flat_map(fn {_, group} ->
        group
        |> Enum.sort_by(&F.to_float(&1.part.begin))
        |> Enum.chunk_while(nil, &join_fragment/2, &{:cont, &1, nil})
      end)
    end)
  end

  defp join_fragment(h, nil), do: {:cont, h}

  defp join_fragment(h, acc) do
    if F.eq?(acc.part.end, h.part.begin),
      do: {:cont, %{acc | part: TimeSpan.new(acc.part.begin, h.part.end)}},
      else: {:cont, acc, h}
  end

  @doc "Applies `f` to whole cycles at random, with probability `x`."
  def some_cycles_by(pat, x, f) do
    pat = reify(pat)
    f = to_fun(f)

    x
    |> reify()
    |> fmap(fn x ->
      stack([
        degrade_by_with(pat, segment(rand(), 1), x),
        f.(degrade_by_with(pat, rand() |> fmap(&(1 - &1)) |> segment(1), 1 - x))
      ])
    end)
    |> inner_join()
  end

  @doc "`some_cycles_by(0.5, f)`."
  def some_cycles(pat, f), do: some_cycles_by(pat, 0.5, f)
  @doc "Alias of `some_cycles/2` (Tidal's name)."
  def somecycles(pat, f), do: some_cycles(pat, f)
  @doc "Alias of `some_cycles_by/3`."
  def somecycles_by(pat, x, f), do: some_cycles_by(pat, x, f)

  @doc "Picks one of `pats` at random for each cycle (as `rand_cat/1`)."
  def choose_cycles(pats), do: rand_cat(pats)
  @doc "Alias of `choose_cycles/1` (Tidal's name)."
  def cycle_choose(pats), do: rand_cat(pats)

  # -- ghost notes (Tidal) --------------------------------------------------

  @doc "Adds copies of `pat` passed through `f`, `t * 1.5` and `t * 2.5` cycles later."
  def ghost_with(pat, t, f) do
    pat = reify(pat)
    f = to_fun(f)
    later = fn k -> t |> reify() |> fmap(&F.mul(F.new(&1), k)) end
    stack([pat, late(f.(pat), later.(F.new(3, 2))), late(f.(pat), later.(F.new(5, 2)))])
  end

  @doc "Quieter, shorter, higher ghost notes `t` cycles after each event."
  def ghost_by(pat, t) do
    ghost_with(pat, t, fn p ->
      p |> mul(%{gain: 0.7}) |> set(%{end: 0.2}) |> mul(%{speed: 1.25})
    end)
  end

  @doc "`ghost_by(1/8)`."
  def ghost(pat), do: ghost_by(pat, F.new(1, 8))

  # -- chew (Tidal) -----------------------------------------------------------

  @doc """
  Like `bite/3`, but also changes each piece's playback speed to match how
  much it was squeezed or stretched.
  """
  def chew(pat, n, indices) do
    pat = reify(pat)
    indices = reify(indices)

    n
    |> reify()
    |> fmap(fn n ->
      n = trunc(n)

      indices
      |> with_hap(fn h ->
        i = Integer.mod(trunc(h.value), n)
        piece = zoom(pat, F.new(i, n), F.new(i + 1, n))
        speed = F.to_float(F.div(1, TimeSpan.duration(Hap.whole_or_part(h))))
        Hap.with_value(h, fn _ -> mul(piece, %{speed: speed}) end)
      end)
      |> squeeze_join()
      |> mul(%{speed: 1 / n})
    end)
    |> inner_join()
  end

  # -- fix, unfix, contrast (Tidal) -------------------------------------------

  @doc """
  Applies `f` to the events whose controls include those in `match` (a
  control map, keyword list or a pattern of maps) and `g` to the rest:

      s("bd sn") |> contrast(%{s: "sn"}, crush: 4, room: 0.5)

  The matcher comes before the functions, unlike Tidal, so pipes read well.
  """
  def contrast(pat, match, f, g) do
    match = reify(if Keyword.keyword?(match) and match != [], do: Map.new(match), else: match)

    tagged =
      pat
      |> reify()
      |> with_haps(fn haps, st ->
        Enum.map(haps, fn h ->
          at = Hap.whole_or_part(h).begin

          wanted =
            match |> query(State.set_span(st, TimeSpan.new(at, at))) |> Enum.map(& &1.value)

          Hap.with_value(h, &{Enum.any?(wanted, fn w -> controls_match?(w, &1) end), &1})
        end)
      end)

    matched = tagged |> filter_values(&elem(&1, 0)) |> fmap(&elem(&1, 1))
    unmatched = tagged |> filter_values(&(not elem(&1, 0))) |> fmap(&elem(&1, 1))
    stack([to_fun(f).(matched), to_fun(g).(unmatched)])
  end

  @doc "Applies `f` only to events whose controls include `match`: `fix(%{s: \"sn\"}, speed: 2)`."
  def fix(pat, match, f), do: contrast(pat, match, f, & &1)

  @doc "Applies `f` only to events whose controls don't include `match`."
  def unfix(pat, match, f), do: contrast(pat, match, & &1, f)

  @doc false
  # Every control in `want` is in `have` with an equal value; numbers are
  # compared as numbers (n: 1 matches n: 1.0).
  def controls_match?(want, have) when is_map(want) and is_map(have) do
    Enum.all?(want, fn {k, v} ->
      case have do
        %{^k => h} when is_number(v) and is_number(h) -> v == h
        %{^k => h} -> to_string(v) == to_string(h)
        _ -> false
      end
    end)
  end

  def controls_match?(_, _), do: false

  # -- sew, stitch (Tidal) --------------------------------------------------

  @doc """
  Plays `pat` where `bools` is true and `other` where it is false; the
  structure comes from `pat` and `other`. Tidal's `sew bools a b` is
  `a |> sew(bools, b)` here.
  """
  def sew(pat, bools, other) do
    bools = reify(bools)
    stack([mask(pat, bools), mask(reify(other), inv(bools))])
  end

  @doc "As `sew/3`, but the structure comes from `bools`."
  def stitch(pat, bools, other) do
    bools = reify(bools)
    stack([struct(pat, bools), struct(reify(other), inv(bools))])
  end

  # -- rot (Tidal) -----------------------------------------------------------

  @doc "Shifts each cycle's values `n` events to the left, keeping the rhythm: `\"a b c\" |> rot(1)` plays b c a."
  def rot(pat, n) do
    pat = reify(pat)

    patternify(pat, [n], fn p, [n] ->
      frags = defragment_haps(p)

      Ebb.Pattern.new(
        fn st ->
          cycle = TimeSpan.whole_cycle(st.span.begin)

          haps =
            frags
            |> query(State.set_span(st, cycle))
            |> Enum.sort_by(fn h ->
              {F.to_float(h.whole.begin), F.to_float(h.whole.end), F.to_float(h.part.begin)}
            end)

          values = rotate(Enum.map(haps, & &1.value), trunc(n))

          for {h, v} <- Enum.zip(haps, values),
              part = TimeSpan.intersection(h.part, st.span),
              part != nil,
              do: Hap.new(h.whole, part, v, h.context)
        end,
        p.steps
      )
      |> split_queries()
    end)
  end

  defp rotate([], _), do: []

  defp rotate(list, n) do
    {a, b} = Enum.split(list, Integer.mod(n, length(list)))
    b ++ a
  end

  # -- rolled (Tidal) ---------------------------------------------------------

  @doc """
  Strums chords: events that start together are spread over `t` of their
  length, lowest first (highest first when `t` is negative).
  """
  def rolled_by(pat, t) do
    patternify(pat, [t], fn p, [t] ->
      t = F.new(t)

      if F.eq?(t, 0) do
        p
      else
        with_haps(p, fn haps, _ ->
          haps
          |> Enum.chunk_by(& &1.whole)
          |> Enum.flat_map(&roll(&1, t))
        end)
      end
    end)
  end

  defp roll([%Hap{whole: nil} | _] = group, _t), do: group

  defp roll(group, t) do
    group = if F.lt?(t, 0), do: Enum.reverse(group), else: group
    size = length(group)

    group
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {h, 0} ->
        [h]

      {h, i} ->
        shift = h.whole |> TimeSpan.duration() |> F.mul(F.abs(t)) |> F.mul(F.new(i, size))
        whole = TimeSpan.new(F.add(h.whole.begin, shift), h.whole.end)

        case TimeSpan.intersection(h.part, whole) do
          nil -> []
          part -> [Hap.new(whole, part, h.value, h.context)]
        end
    end)
  end

  @doc "`rolled_by(1/4)`."
  def rolled(pat), do: rolled_by(pat, F.new(1, 4))

  # -- quantise (Tidal) ---------------------------------------------------------

  @doc """
  Rounds numbers to the nearest 1/`n` (`quantise(1)` rounds to integers).
  Halves round to even, as in Tidal (Haskell's `round`).
  """
  def quantise(pat, n), do: quant(pat, n, &round_half_even/1)
  @doc "Rounds numbers down to a multiple of 1/`n`."
  def qfloor(pat, n), do: quant(pat, n, &Kernel.floor/1)
  @doc "Rounds numbers up to a multiple of 1/`n`."
  def qceil(pat, n), do: quant(pat, n, &Kernel.ceil/1)

  defp quant(pat, n, how) do
    patternify(pat, [n], fn p, [n] ->
      n = num(n)
      fmap(p, fn x -> tidy(how.(num(x) * n) / n) end)
    end)
  end

  defp num(%F{} = f), do: F.to_float(f)
  defp num(x) when is_number(x), do: x

  defp tidy(x) when x == trunc(x), do: trunc(x)
  defp tidy(x), do: x

  defp round_half_even(x) do
    f = Kernel.floor(x)

    cond do
      x - f > 0.5 -> f + 1
      x - f < 0.5 -> f
      rem(f, 2) == 0 -> f
      true -> f + 1
    end
  end

  # -- euclid_off, euclid_full (Tidal) ----------------------------------------

  @doc """
  Tidal's `euclidOff`: the rhythm starts `rot` steps in, i.e. shifted left.
  (`euclid_rot/4`, after Strudel, shifts the other way.)
  """
  def euclid_off(pat, pulses, steps, rot) do
    patternify(reify(pat), [pulses, steps, rot], fn p, [k, n, r] ->
      n = trunc(n)
      if n == 0, do: silence(), else: p |> euclid(k, n) |> early(F.new(trunc(r), n))
    end)
  end

  @doc "Alias of `euclid_off/4`."
  def eoff(pat, pulses, steps, rot), do: euclid_off(pat, pulses, steps, rot)

  @doc "`euclid` on `pat`, and `other` on the steps in between."
  def euclid_full(pat, pulses, steps, other) do
    inverse = pulses |> reify() |> fmap(&(-trunc(&1)))
    stack([euclid(pat, pulses, steps), euclid(reify(other), inverse, steps)])
  end

  # -- external controls (Tidal's cF, cI, cS, cP) ------------------------------

  @doc """
  A number set from outside, by OSC `/ctrl name value` (see `Ebb.Listener`)
  or `Ebb.Clock.set_control/3`; `default` until one arrives. Tidal's
  `cF default "name"` is `cf("name", default)` here:

      d1 s("bd*4") |> lpf(cf("knob", 0.5) |> mul(4000))
  """
  def cf(name, default \\ 0.0), do: external(name, default, &float_or_nil/1)

  @doc "As `cf/2`, rounded down to an integer."
  def ci(name, default \\ 0), do: external(name, default, &int_or_nil/1)

  @doc "A string control (as Tidal's `cS`)."
  def cs(name, default \\ ""), do: external(name, default, &if(is_binary(&1), do: &1))

  @doc """
  A whole pattern sent as a mini-notation string, silent until one arrives
  (as Tidal's `cP`): `/ctrl beat "bd*2 [~ sd]"` with `d1 s(cp("beat"))`.
  """
  def cp(name), do: external(name, :none, & &1)

  defp external(name, default, conv) do
    key = to_string(name)

    Ebb.Pattern.new(fn st ->
      source =
        case Map.get(st.controls, key) do
          nil when default == :none -> silence()
          nil -> pure(default)
          %Ebb.Pattern{} = p -> p
          v -> pure(v)
        end

      source |> fmap(conv) |> remove_nils() |> query(st)
    end)
  end

  defp float_or_nil(v) when is_number(v), do: v / 1
  defp float_or_nil(%F{} = v), do: F.to_float(v)
  defp float_or_nil(_), do: nil

  defp int_or_nil(v) when is_number(v), do: Kernel.floor(v)
  defp int_or_nil(%F{} = v), do: v |> F.floor() |> F.to_number()
  defp int_or_nil(_), do: nil

  defp truthy?(v), do: v not in [false, nil, 0, 0.0, "0", "f", "false", "~"]
end

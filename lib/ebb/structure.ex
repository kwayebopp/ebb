# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Structure do
  @moduledoc """
  More of Tidal's and Strudel's time and structure functions: `chunk`,
  `inside`/`outside`, `linger`, `brak`, `press`, `within`, `swing`,
  `ply_with`, `ribbon`, `restart`/`reset`, `arp`, `inhabit`, step
  functions (`take`, `drop`, `stepalt`, `stack_left` ...) and the other
  arithmetic and comparison operators.

  `apply_`, `div_`, `and_` and `or_` end in `_` so they don't clash with
  Kernel; trees from other languages call them `apply`, `div`, `and`, `or`.
  """

  import Kernel, except: [struct: 2]
  import Ebb.Pattern
  alias Ebb.{Hap, Pattern, TimeSpan}
  alias Ebb.Fraction, as: F

  # -- applying functions -----------------------------------------------------------

  @doc "Applies `f` (as Tidal's `apply`)."
  def apply_(pat, f), do: to_fun(f).(reify(pat))

  @doc "Applies `f` `n` times."
  def apply_n(pat, n, f) do
    f = to_fun(f)

    patternify(pat, [n], fn p, [n] -> Enum.reduce(1..trunc(n)//1, p, fn _, acc -> f.(acc) end) end)
  end

  @doc "Applies `f` to `pat` slowed by `factor`, then speeds it back up."
  def inside(pat, factor, f) do
    f = to_fun(f)
    patternify(pat, [factor], fn p, [n] -> p |> slow(n) |> f.() |> fast(n) end)
  end

  @doc "Applies `f` to `pat` sped up by `factor`, then slows it back down."
  def outside(pat, factor, f) do
    f = to_fun(f)
    patternify(pat, [factor], fn p, [n] -> p |> fast(n) |> f.() |> slow(n) end)
  end

  @doc "Silences `pat` when `on` is true (for switching a layer off)."
  def bypass(pat, on),
    do: patternify(pat, [on], fn p, [on] -> if truthy?(on), do: silence(), else: p end)

  # -- time --------------------------------------------------------------------------

  @doc "Speeds up `pat` and raises the samples' `speed` to match."
  def hurry(pat, factor) do
    patternify(pat, [factor], fn p, [f] ->
      p
      |> fast(f)
      |> fmap(&if(is_map(&1), do: Map.put(&1, :speed, Map.get(&1, :speed, 1) * f), else: &1))
    end)
  end

  @doc "Alias of `slow/2`."
  def sparsity(pat, factor), do: slow(pat, factor)

  @doc "Repeats the first `t` of each cycle (`linger(0.25)`); a negative `t` takes the end."
  def linger(pat, t) do
    patternify(
      pat,
      [t],
      fn p, [t] ->
        t = F.new(t)

        cond do
          F.eq?(t, 0) -> silence()
          F.lt?(t, 0) -> p |> zoom(F.add(t, 1), 1) |> slow(F.neg(t))
          true -> p |> zoom(0, t) |> slow(t)
        end
      end,
      preserve_steps: true
    )
  end

  @doc "Squashes every other cycle into its first half, shifted a quarter (as Tidal's `brak`)."
  def brak(pat) do
    when_(pat, slowcat([false, true]), fn x -> late(fastcat([x, silence()]), F.new(1, 4)) end)
  end

  @doc "Plays each event in the last `1 - r` of its time (`press_by(0.5)` is `press`)."
  def press_by(pat, r) do
    patternify(pat, [r], fn p, [r] ->
      p |> fmap(&Pattern._compress(pure(&1), r, 1)) |> squeeze_join()
    end)
  end

  @doc "Plays each event in the second half of its time: syncopation."
  def press(pat), do: press_by(pat, F.new(1, 2))

  @doc "Plays `pat` in beat `t` of `div` beats per cycle."
  def beat(pat, t, div) do
    patternify(pat, [t, div], fn p, [t, d] ->
      t = F.new(t)
      d = F.new(d)
      t = F.sub(t, F.mul(d, F.floor(F.div(t, d))))

      p
      |> fmap(&Pattern._compress(pure(&1), F.div(t, d), F.div(F.add(t, 1), d)))
      |> inner_join()
    end)
  end

  @doc "Delays every other `n`-th of a cycle by `amount / 2` (swing feel)."
  def swing_by(pat, amount, n),
    do: inside(pat, n, fn p -> late(p, fastcat([0, F.div(F.new(amount), 2)])) end)

  @doc "`swing_by(1/3, n)`."
  def swing(pat, n), do: swing_by(pat, F.new(1, 3), n)

  @doc """
  Applies `f` to the part of each cycle from `a` up to (not including) `b`,
  as Tidal's `within`: `f` sees the whole pattern, and only its events that
  start inside the window are kept.
  """
  def within(pat, a, b, f) do
    pat = reify(pat)
    inside? = window(a, b, :exclusive)
    stack([filter_haps(to_fun(f).(pat), inside?), filter_haps(pat, &(not inside?.(&1)))])
  end

  @doc """
  Tidal's `within'`: zooms into the window, applies `f` there, and squeezes
  the result back into the window, so `within_(0, 0.5, &fast(&1, 2))` plays
  the first half twice and nothing spills outside it.
  """
  def within_(pat, a, b, f) do
    pat = reify(pat)
    inside? = window(a, b, :exclusive)

    stack([
      pat |> zoom(a, b) |> to_fun(f).() |> compress(a, b) |> filter_haps(inside?),
      filter_haps(pat, &(not inside?.(&1)))
    ])
  end

  @doc """
  Strudel's `within`: picks the events that start between `a` and `b`
  (both included), then applies `f` to just those.
  """
  def within_split(pat, a, b, f) do
    pat = reify(pat)
    inside? = window(a, b, :inclusive)
    stack([to_fun(f).(filter_haps(pat, inside?)), filter_haps(pat, &(not inside?.(&1)))])
  end

  defp window(a, b, ends) do
    a = F.new(a)
    b = F.new(b)

    fn h ->
      pos = h |> Hap.whole_or_part() |> Map.fetch!(:begin) |> F.cycle_pos()
      F.gte?(pos, a) and if(ends == :inclusive, do: F.lte?(pos, b), else: F.lt?(pos, b))
    end
  end

  # -- chunks --------------------------------------------------------------------------

  @doc "Applies `f` to one `n`-th of each cycle, a different one each cycle (as Tidal's `chunk`)."
  def chunk(pat, n, f), do: chunker(pat, n, f, false, false)
  @doc "Alias of `chunk/3`."
  def slow_chunk(pat, n, f), do: chunk(pat, n, f)
  @doc "As `chunk/3`, moving backwards."
  def chunk_back(pat, n, f), do: chunker(pat, n, f, true, false)
  @doc "As `chunk/3`, without repeating each cycle first."
  def fast_chunk(pat, n, f), do: chunker(pat, n, f, false, true)

  defp chunker(pat, n, f, back, fast?) do
    patternify(
      pat,
      [n],
      fn p, [n] ->
        n = trunc(n)
        binary = fastcat([true | List.duplicate(false, n - 1)])
        binary = if back, do: iter(binary, n), else: iter_back(binary, n)
        p = if fast?, do: p, else: repeat_cycles(p, n)
        when_(p, binary, f)
      end,
      preserve_steps: true
    )
  end

  @doc "As `ply/2`, applying `f` once more to each repeat."
  def ply_with(pat, factor, f) do
    f = to_fun(f)

    patternify(pat, [factor], fn p, [factor] ->
      factor = trunc(factor)

      p
      |> fmap(fn x ->
        for(i <- 0..(factor - 1)//1, do: Enum.reduce(1..i//1, pure(x), fn _, acc -> f.(acc) end))
        |> slowcat()
        |> fast(factor)
      end)
      |> squeeze_join()
      |> set_steps(p.steps && F.mul(p.steps, factor))
    end)
  end

  # -- restarting --------------------------------------------------------------------

  @doc "Plays `pat` from cycle 0 at each true event of `other`."
  def restart(pat, other), do: rejoin(pat, other, &restart_join/1, true)
  @doc "As `restart/2`, at every event of `other`."
  def restart_all(pat, other), do: rejoin(pat, other, &restart_join/1, false)
  @doc "Resets `pat`'s cycle position at each true event of `other`."
  def reset(pat, other), do: rejoin(pat, other, &reset_join/1, true)
  @doc "As `reset/2`, at every event of `other`."
  def reset_all(pat, other), do: rejoin(pat, other, &reset_join/1, false)

  defp rejoin(pat, other, join, only_true) do
    pat = reify(pat)

    other
    |> reify()
    |> fmap(fn b -> fmap(pat, fn a -> if only_true and not truthy?(b), do: nil, else: a end) end)
    |> join.()
    |> remove_nils()
  end

  @doc "Starts `pat` `offset` cycles in and loops `cycles` cycles of it."
  def ribbon(pat, offset, cycles),
    do: pat |> early(offset) |> restart(slow(pure(1), cycles))

  @doc "Alias of `ribbon/3`."
  def rib(pat, offset, cycles), do: ribbon(pat, offset, cycles)

  # -- chords and lookups -------------------------------------------------------------

  @arp_modes ~w(up down updown downup up&down down&up converge diverge disconverge
    pinkyup pinkyupdown thumbup thumbupdown)

  @doc """
  Plays the notes of each chord one after another. Give a Tidal mode
  (`"up"`, `"down"`, `"updown"`, `"downup"`, `"up&down"`, `"down&up"`,
  `"converge"`, `"diverge"`, `"disconverge"`, `"pinkyup"`, `"pinkyupdown"`,
  `"thumbup"`, `"thumbupdown"`, or a pattern of them), which spreads the
  notes over each chord's time, or Strudel-style indices into the chord:

      n("<c'maj e'min>") |> arp("<up down>")
      n("<c'maj e'min>") |> arp("0 1 2 1")
  """
  def arp(pat, modes_or_indices) do
    if modes?(modes_or_indices),
      do: patternify(pat, [modes_or_indices], fn p, [mode] -> arp_mode(p, mode) end),
      else: arp_indices(pat, modes_or_indices)
  end

  defp modes?(x) do
    values = x |> reify() |> first_cycle() |> Enum.map(& &1.value)
    values != [] and Enum.all?(values, &(&1 in @arp_modes))
  end

  # Tidal's arpWith: each group of events sharing a whole is reordered,
  # then spread evenly over that whole.
  defp arp_mode(pat, mode) do
    f = arp_fun(mode)

    with_haps(pat, fn haps, _ ->
      haps
      |> Enum.filter(& &1.whole)
      |> Enum.sort_by(&{F.to_float(&1.whole.begin), F.to_float(&1.whole.end)})
      |> Enum.chunk_by(& &1.whole)
      |> Enum.flat_map(fn group ->
        group = f.(group)
        d = length(group)

        group
        |> Enum.with_index()
        |> Enum.flat_map(fn {h, n} -> spread(h, n, d) end)
      end)
    end)
  end

  defp spread(h, n, d) do
    dur = F.div(TimeSpan.duration(h.whole), d)
    b = F.add(h.whole.begin, F.mul(dur, n))
    whole = TimeSpan.new(b, F.add(b, dur))

    case TimeSpan.intersection(whole, h.part) do
      nil -> []
      part -> [%{h | whole: whole, part: part}]
    end
  end

  defp arp_fun("up"), do: & &1
  defp arp_fun("down"), do: &Enum.reverse/1
  defp arp_fun("updown"), do: &(init(&1) ++ init(Enum.reverse(&1)))
  defp arp_fun("downup"), do: &(init(Enum.reverse(&1)) ++ init(&1))
  defp arp_fun("up&down"), do: &(&1 ++ Enum.reverse(&1))
  defp arp_fun("down&up"), do: &(Enum.reverse(&1) ++ &1)
  defp arp_fun("converge"), do: &converge/1
  defp arp_fun("diverge"), do: &Enum.reverse(converge(&1))
  defp arp_fun("disconverge"), do: &(converge(&1) ++ Enum.drop(Enum.reverse(converge(&1)), 1))
  defp arp_fun("pinkyup"), do: &pinkyup/1
  defp arp_fun("pinkyupdown"), do: &(init(pinkyup(&1)) ++ init(Enum.reverse(pinkyup(&1))))
  defp arp_fun("thumbup"), do: &thumbup/1
  defp arp_fun("thumbupdown"), do: &(init(thumbup(&1)) ++ init(Enum.reverse(thumbup(&1))))
  defp arp_fun(_), do: & &1

  defp init([]), do: []
  defp init(xs), do: Enum.drop(xs, -1)

  defp converge([]), do: []
  defp converge([x | xs]), do: [x | converge_back(xs)]
  defp converge_back([]), do: []
  defp converge_back(xs), do: [List.last(xs) | converge(init(xs))]

  defp pinkyup([]), do: []
  defp pinkyup(xs), do: Enum.flat_map(init(xs), &[&1, List.last(xs)])

  defp thumbup([]), do: []
  defp thumbup([thumb | rest]), do: Enum.flat_map(rest, &[thumb, &1])

  defp arp_indices(pat, indices) do
    indices = reify(indices)

    pat
    |> collect()
    |> fmap(fn values ->
      fmap(indices, &Enum.at(values, Integer.mod(trunc(&1), length(values))))
    end)
    |> inner_join()
  end

  # Groups events that share a time into one event holding their values.
  defp collect(pat) do
    with_haps(reify(pat), fn haps, _ ->
      haps
      |> Enum.group_by(&{&1.whole, &1.part})
      |> Enum.map(fn {{w, p}, hs} ->
        context = hs |> Enum.map(& &1.context) |> Enum.reduce(&Hap.combine_context(&2, &1))
        Hap.new(w, p, Enum.map(hs, & &1.value), context)
      end)
      |> Enum.sort_by(&{F.to_float(&1.part.begin), F.to_float(&1.part.end)})
    end)
  end

  @doc """
  Replaces names with patterns from `lookup`, squeezed into each event:
  `"a b" |> inhabit(%{"a" => s("bd*2"), "b" => s("sd")})`.
  """
  def inhabit(pat, lookup) when is_map(lookup) do
    pat
    |> reify()
    |> fmap(fn k -> Map.get(lookup, k) || Map.get(lookup, to_string(k)) || silence() end)
    |> fmap(&reify/1)
    |> squeeze_join()
  end

  # -- steps ---------------------------------------------------------------------------

  @doc "The first `i` steps of each cycle (from the end when `i` is negative)."
  def take(pat, i) do
    patternify(pat, [i], fn p, [i] ->
      i = F.new(i)

      cond do
        p.steps == nil -> p
        not F.gt?(p.steps, 0) or F.eq?(i, 0) -> nothing()
        true -> take_frac(p, i)
      end
    end)
  end

  defp take_frac(p, i) do
    frac = F.div(F.abs(i), p.steps)

    cond do
      F.gte?(frac, 1) -> p
      F.lt?(i, 0) -> zoom(p, F.sub(1, frac), 1)
      true -> zoom(p, 0, frac)
    end
  end

  @doc "Drops the first `i` steps of each cycle (the last, when `i` is negative)."
  def drop(pat, i) do
    patternify(pat, [i], fn p, [i] ->
      i = F.new(i)

      cond do
        p.steps == nil -> p
        F.lt?(i, 0) -> take(p, F.add(p.steps, i))
        true -> take(p, F.neg(F.sub(p.steps, i)))
      end
    end)
  end

  @doc "Repeats each cycle `n` times, squeezed into one cycle, with `n` times the steps."
  def replicate(pat, n), do: pat |> repeat_cycles(n) |> fast(n) |> expand(n)

  @doc "Shifts `pat` `t` steps earlier."
  def step_early(pat, t) do
    patternify(pat, [t], fn p, [t] ->
      if p.steps, do: early(p, F.div(F.new(t), p.steps)), else: p
    end)
  end

  @doc "Shifts `pat` `t` steps later."
  def step_late(pat, t), do: patternify(pat, [t], fn p, [t] -> step_early(p, F.neg(F.new(t))) end)

  @doc "Stacks `pats`, padding the shorter ones with silence at the end."
  def stack_left(pats), do: stack_aligned(pats, :left)
  @doc "Stacks `pats`, padding the shorter ones with silence at the start."
  def stack_right(pats), do: stack_aligned(pats, :right)
  @doc "Stacks `pats`, centring the shorter ones."
  def stack_center(pats), do: stack_aligned(pats, :center)
  @doc "Alias of `stack_center/1`."
  def stack_centre(pats), do: stack_center(pats)

  defp stack_aligned(pats, align) do
    case Enum.map(pats, &reify/1) do
      [] ->
        silence()

      [p] ->
        p

      pats ->
        steps =
          pats
          |> Enum.map(& &1.steps)
          |> Enum.reject(&is_nil/1)
          |> Enum.max_by(&F.to_float/1, fn -> nil end)

        pats
        |> Enum.map(fn p ->
          if steps == nil or p.steps == nil or F.eq?(p.steps, steps) do
            p
          else
            g = F.sub(steps, p.steps)

            case align do
              :left -> stepcat([p, gap(g)])
              :right -> stepcat([gap(g), p])
              :center -> stepcat([gap(F.div(g, 2)), p, gap(F.div(g, 2))])
            end
          end
        end)
        |> stack()
    end
  end

  @doc """
  Plays one item of each group per cycle, in turn, stepwise:
  `stepalt([["bd", "cp"], "hh"])` is `bd hh`, then `cp hh`.
  """
  def stepalt(groups) do
    groups =
      Enum.map(groups, fn g -> if is_list(g), do: Enum.map(g, &reify/1), else: [reify(g)] end)

    cycles = groups |> Enum.map(&length/1) |> Enum.reduce(1, &lcm/2)

    result =
      for c <- 0..(cycles - 1)//1, g <- groups do
        if g == [], do: silence(), else: Enum.at(g, rem(c, length(g)))
      end
      |> Enum.filter(&(&1.steps != nil and F.gt?(&1.steps, 0)))

    steps = Enum.reduce(result, F.new(0), &F.add(&1.steps, &2))
    result |> stepcat() |> set_steps(steps)
  end

  defp lcm(0, b), do: b
  defp lcm(a, 0), do: a
  defp lcm(a, b), do: div(a * b, Integer.gcd(a, b))

  @doc """
  Tidal's polymeter with a step count: each list is a sequence, sped up so
  each plays `steps` steps a cycle (0 takes the first list's length).
  """
  def polymeter_steps(steps, lists) do
    seqs =
      Enum.map(lists, fn l -> if is_list(l), do: {fastcat(l), length(l)}, else: {reify(l), 1} end)

    case seqs do
      [] ->
        silence()

      [{_, first} | _] ->
        steps = if steps == 0, do: first, else: steps

        seqs
        |> Enum.reject(fn {_, n} -> n == 0 end)
        |> Enum.map(fn {p, n} ->
          if n == steps, do: p, else: fast(p, F.new(steps) |> F.div(n))
        end)
        |> stack()
    end
  end

  @doc """
  Plays sections for so many cycles each, in turn:
  `arrange([[4, "bd*2"], [2, "hh*4"]])`.
  """
  def arrange(sections) do
    sections =
      Enum.map(sections, fn
        [c, p] -> {c, p}
        {c, p} -> {c, p}
      end)

    total = sections |> Enum.map(&elem(&1, 0)) |> Enum.sum()

    sections
    |> Enum.map(fn {c, p} -> {c, fast(p, c)} end)
    |> stepcat()
    |> slow(total)
  end

  # -- euclid --------------------------------------------------------------------------

  @doc "Euclidean rhythm where each pulse lasts until the next (as Tidal's `euclidLegato`)."
  def euclid_legato(pat, pulses, steps), do: euclid_legato_rot(pat, pulses, steps, 0)

  @doc "As `euclid_legato/3`, rotated by `rotation` steps."
  def euclid_legato_rot(pat, pulses, steps, rotation) do
    patternify(pat, [pulses, steps, rotation], fn p, [k, n, r] ->
      k = trunc(k)
      n = trunc(n)

      if k == 0 or n == 0 do
        silence()
      else
        bin = bjorklund(k, abs(n))
        first = Enum.find_index(bin, & &1) || 0
        {a, b} = Enum.split(bin, first)

        runs =
          (b ++ a)
          |> Enum.chunk_while(
            [],
            fn
              true, [] -> {:cont, [true]}
              true, acc -> {:cont, acc, [true]}
              false, acc -> {:cont, [false | acc]}
            end,
            &{:cont, &1, []}
          )
          |> Enum.map(&{length(&1), true})

        struct(p, late(timecat(runs), F.new(trunc(r) + first, abs(n))))
      end
    end)
  end

  @doc "Euclidean rhythm from `[pulses, steps]` or `[pulses, steps, rotation]`."
  def bjork(pat, [k, n]), do: euclid_rot(pat, k, n, 0)
  def bjork(pat, [k, n, r]), do: euclid_rot(pat, k, n, r)

  @doc "As `mask/2`, keeping every event of `pat` where `other` has any event."
  def mask_all(pat, other),
    do: pat |> reify() |> fmap(fn a -> fn _ -> a end end) |> app_left(other)

  @doc "As `struct/2`, taking structure from every event of `other`."
  def struct_all(pat, other),
    do: pat |> reify() |> fmap(fn a -> fn _ -> a end end) |> app_right(other)

  # -- operators (structure from the left, as `add/2`) ----------------------------------

  @doc "Divides numbers (exactly, when both are integers)."
  def div_(pat, other), do: op(pat, other, &divide/2)
  @doc "Modulo (floored, as Tidal's `mod`)."
  def mod(pat, other), do: op(pat, other, &modulo/2)
  @doc "Raises to a power."
  def pow(pat, other), do: op(pat, other, &power/2)
  @doc "Bitwise and."
  def band(pat, other), do: op(pat, other, &Bitwise.band(trunc(&1), trunc(&2)))
  @doc "Bitwise or."
  def bor(pat, other), do: op(pat, other, &Bitwise.bor(trunc(&1), trunc(&2)))
  @doc "Bitwise exclusive or."
  def bxor(pat, other), do: op(pat, other, &Bitwise.bxor(trunc(&1), trunc(&2)))
  @doc "Bitwise shift left."
  def blshift(pat, other), do: op(pat, other, &Bitwise.bsl(trunc(&1), trunc(&2)))
  @doc "Bitwise shift right."
  def brshift(pat, other), do: op(pat, other, &Bitwise.bsr(trunc(&1), trunc(&2)))
  @doc "`a < b`."
  def lt(pat, other), do: op(pat, other, &(&1 < &2))
  @doc "`a > b`."
  def gt(pat, other), do: op(pat, other, &(&1 > &2))
  @doc "`a <= b`."
  def lte(pat, other), do: op(pat, other, &(&1 <= &2))
  @doc "`a >= b`."
  def gte(pat, other), do: op(pat, other, &(&1 >= &2))
  @doc "`a == b`."
  def eq(pat, other), do: op(pat, other, &(&1 == &2))
  @doc "`a != b`."
  def ne(pat, other), do: op(pat, other, &(&1 != &2))
  @doc "`b` where `a` is true, else `a`."
  def and_(pat, other), do: op(pat, other, &if(truthy?(&1), do: &2, else: &1))
  @doc "`a` where `a` is true, else `b`."
  def or_(pat, other), do: op(pat, other, &if(truthy?(&1), do: &1, else: &2))
  @doc "Keeps `pat`'s values, with structure from `pat` (`other` only adds matches)."
  def keep(pat, other), do: op(pat, other, fn a, _ -> a end)
  @doc "Keeps `pat`'s values where `other` is true."
  def keepif(pat, other) do
    pat
    |> reify()
    |> fmap(fn a -> fn b -> if truthy?(b), do: a, else: nil end end)
    |> app_left(other)
    |> remove_nils()
  end

  defp op(pat, other, f) do
    pat |> reify() |> fmap(fn a -> fn b -> compose(a, b, f) end end) |> app_left(other)
  end

  defp compose(a, b, f) when is_map(a) and not is_struct(a) and is_map(b) and not is_struct(b),
    do: Map.merge(a, b, fn _k, x, y -> compose(x, y, f) end)

  defp compose(a, b, f) when is_map(a) and not is_struct(a),
    do: Map.new(a, fn {k, v} -> {k, if(is_number(v), do: f.(v, num(b)), else: v)} end)

  defp compose(a, b, f) when is_map(b) and not is_struct(b),
    do: Map.new(b, fn {k, v} -> {k, if(is_number(v), do: f.(num(a), v), else: v)} end)

  defp compose(a, b, f), do: f.(num(a), num(b))

  defp num(%F{} = x), do: F.to_number(x)
  defp num(x), do: x

  defp divide(a, b) when is_integer(a) and is_integer(b) and b != 0 and rem(a, b) == 0,
    do: div(a, b)

  defp divide(a, b), do: a / b

  defp modulo(a, b) when is_integer(a) and is_integer(b), do: Integer.mod(a, b)
  defp modulo(a, b), do: a - b * Float.floor(a / b)

  defp power(a, b) when is_integer(a) and is_integer(b) and b >= 0, do: Integer.pow(a, b)
  defp power(a, b), do: :math.pow(a, b)

  defp truthy?(v), do: v not in [false, nil, 0, 0.0, "0", "f", "false", "~"]
end

# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Pattern do
  @moduledoc """
  Patterns: functions from a query `Ebb.State` (a time span plus
  controls) to the list of `Ebb.Hap`s active in that span.

  The design follows Strudel's `packages/pattern`. Every function takes the
  pattern first, so transformations chain with `|>`:

      s("bd*2 [~ sd]") |> fast("<1 2>") |> every(3, :rev)

  Anywhere a pattern is expected you may also pass a plain value, a
  mini-notation string or a list (a sequence). Numeric arguments of
  transformations are patterns too, so `fast("<1 2>")` works.

  Functions that take a transformation (`every/3`, `off/3`, `jux/2`,
  `superimpose/2`, ...) accept any of:

    * a function: `&rev/1`, `&fast(&1, 2)`, `fn p -> add(p, 12) end`
    * an atom naming a one-argument function: `:rev`, `:degrade`
    * a `{name, arg}` or `{name, [args]}` tuple: `{:fast, 2}`
    * a keyword list, applied left to right: `[fast: 2, add: 12]`

  Names are looked up in `Ebb.Pattern` and then `Ebb.Controls`.
  """

  import Kernel, except: [struct: 2]

  alias Ebb.Fraction, as: F
  alias Ebb.{Hap, State, TimeSpan}

  defstruct [:query, steps: nil, pure: nil, locations: []]

  @typedoc """
  `steps` is the number of steps per cycle, used by stepwise functions such
  as `pace/2` and `polymeter/1` (`nil` when unknown). `pure` is
  `{:ok, value}` for patterns made by `pure/1`, so patterned arguments
  can skip joins when they are plain values; `locations` are such a
  pattern's mini-notation words, which that shortcut would otherwise lose.
  """
  @type t :: %__MODULE__{
          query: (State.t() -> [Hap.t()]),
          steps: F.t() | nil,
          pure: {:ok, any()} | nil,
          locations: list()
        }

  @type patternable :: t() | String.t() | number() | list() | any()

  # ---------------------------------------------------------------------
  # Construction and querying

  @doc "Builds a pattern from a query function."
  def new(query, steps \\ nil) when is_function(query, 1),
    do: %__MODULE__{query: query, steps: steps && F.new(steps)}

  @doc "Queries the pattern with a `State`."
  def query(%__MODULE__{query: q}, %State{} = st), do: q.(st)

  @doc "Queries the haps between `b` and `e` (in cycles)."
  def query_arc(pat, b, e, controls \\ %{}),
    do: query(reify(pat), State.new(TimeSpan.new(b, e), controls))

  @doc "The haps of cycle 0, sorted by start time."
  def first_cycle(pat), do: pat |> query_arc(0, 1) |> sort_haps()

  @doc "Sorts haps by part begin, then part end."
  def sort_haps(haps) do
    Enum.sort_by(haps, fn h -> {F.to_float(h.part.begin), F.to_float(h.part.end)} end)
  end

  @doc """
  Turns anything into a pattern. Patterns pass through, strings are
  parsed as mini-notation, lists become sequences, anything else is `pure/1`.
  """
  @spec reify(patternable()) :: t()
  def reify(%__MODULE__{} = p), do: p
  def reify(s) when is_binary(s), do: Ebb.Mini.parse!(s)
  def reify(l) when is_list(l), do: fastcat(l)
  def reify(v), do: pure(v)

  def set_steps(%__MODULE__{} = p, steps), do: %{p | steps: steps && F.new(steps)}
  def with_steps(%__MODULE__{steps: nil} = p, _f), do: p
  def with_steps(%__MODULE__{steps: s} = p, f), do: %{p | steps: F.new(f.(s))}
  def has_steps?(%__MODULE__{steps: s}), do: s != nil

  # ---------------------------------------------------------------------
  # Internal plumbing (public, as in Strudel, for writing new functions)

  @doc "Splits queries at cycle boundaries, so the query sees one cycle at a time."
  def split_queries(%__MODULE__{} = pat) do
    new(
      fn st ->
        st.span
        |> TimeSpan.span_cycles()
        |> Enum.flat_map(&query(pat, State.set_span(st, &1)))
      end,
      pat.steps
    )
  end

  def with_query_span(%__MODULE__{} = pat, f),
    do: new(fn st -> query(pat, State.with_span(st, f)) end, pat.steps)

  @doc "Like `with_query_span/2`, but `f` may return nil to drop the query."
  def with_query_span_maybe(%__MODULE__{} = pat, f) do
    new(
      fn st ->
        case f.(st.span) do
          nil -> []
          span -> query(pat, State.set_span(st, span))
        end
      end,
      pat.steps
    )
  end

  def with_query_time(pat, f), do: with_query_span(pat, &TimeSpan.with_time(&1, f))

  def with_haps(%__MODULE__{} = pat, f),
    do: %{new(fn st -> f.(query(pat, st), st) end, pat.steps) | pure: nil}

  def with_hap(pat, f), do: with_haps(pat, fn haps, _ -> Enum.map(haps, f) end)
  def with_hap_span(pat, f), do: with_hap(pat, &Hap.with_span(&1, f))
  def with_hap_time(pat, f), do: with_hap_span(pat, &TimeSpan.with_time(&1, f))

  @doc "Maps a function over every value."
  def fmap(pat, f) do
    pat = reify(pat)
    with_hap(pat, &Hap.with_value(&1, f))
  end

  def with_value(pat, f), do: fmap(pat, f)

  def with_context(%__MODULE__{} = pat, f) do
    %{with_hap(pat, fn h -> %{h | context: f.(h.context)} end) | pure: pat.pure}
  end

  @doc false
  # Adds mini-notation words to the ones that made each event.
  def with_locations(pat, []), do: pat

  def with_locations(pat, locs) do
    located = with_context(pat, &Hap.combine_context(&1, %{locations: locs}))
    if pat.pure, do: %{located | locations: pat.locations ++ locs}, else: located
  end

  def filter_haps(pat, test), do: with_haps(reify(pat), fn haps, _ -> Enum.filter(haps, test) end)
  def filter_values(pat, test), do: filter_haps(pat, &test.(&1.value))
  def remove_nils(pat), do: filter_values(pat, &(&1 != nil))
  def onsets_only(pat), do: filter_haps(pat, &Hap.has_onset?/1)
  def discrete_only(pat), do: filter_haps(pat, &(&1.whole != nil))

  # ---------------------------------------------------------------------
  # Applicative

  @doc """
  Applies a pattern of functions to a pattern of values, where parts
  intersect. `whole_fun` picks the resulting whole from the two wholes.
  """
  def app_whole(pat_func, whole_fun, pat_val) do
    pat_func = reify(pat_func)
    pat_val = reify(pat_val)

    new(fn st ->
      hap_vals = query(pat_val, st)

      for hf <- query(pat_func, st),
          hv <- hap_vals,
          part <- [TimeSpan.intersection(hf.part, hv.part)],
          part != nil do
        Hap.new(
          whole_fun.(hf.whole, hv.whole),
          part,
          hf.value.(hv.value),
          Hap.combine_context(hf.context, hv.context)
        )
      end
    end)
  end

  @doc "Structure from both sides: wholes are the intersections (Tidal's `<*>`)."
  def app_both(pat_func, pat_val) do
    pat_func = reify(pat_func)
    pat_val = reify(pat_val)

    whole_fun = fn
      nil, _ -> nil
      _, nil -> nil
      a, b -> TimeSpan.intersection(a, b)
    end

    pat_func |> app_whole(whole_fun, pat_val) |> set_steps(lcm_steps([pat_func, pat_val]))
  end

  @doc "Structure from the left (the functions): Tidal's `<*`."
  def app_left(pat_func, pat_val) do
    pat_func = reify(pat_func)
    pat_val = reify(pat_val)

    new(
      fn st ->
        for hf <- query(pat_func, st),
            hv <- query(pat_val, State.set_span(st, Hap.whole_or_part(hf))),
            part <- [TimeSpan.intersection(hf.part, hv.part)],
            part != nil do
          Hap.new(
            hf.whole,
            part,
            hf.value.(hv.value),
            Hap.combine_context(hf.context, hv.context)
          )
        end
      end,
      pat_func.steps
    )
  end

  @doc "Structure from the right (the values): Tidal's `*>`."
  def app_right(pat_func, pat_val) do
    pat_func = reify(pat_func)
    pat_val = reify(pat_val)

    new(
      fn st ->
        for hv <- query(pat_val, st),
            hf <- query(pat_func, State.set_span(st, Hap.whole_or_part(hv))),
            part <- [TimeSpan.intersection(hf.part, hv.part)],
            part != nil do
          Hap.new(
            hv.whole,
            part,
            hf.value.(hv.value),
            Hap.combine_context(hf.context, hv.context)
          )
        end
      end,
      pat_val.steps
    )
  end

  # ---------------------------------------------------------------------
  # Monadic

  @doc "Binds `f` (value -> pattern) over the pattern, picking wholes with `choose_whole`."
  def bind_whole(pat, choose_whole, f) do
    pat = reify(pat)

    new(fn st ->
      Enum.flat_map(query(pat, st), fn a ->
        a.value
        |> f.()
        |> reify()
        |> query(State.set_span(st, a.part))
        |> Enum.map(fn b ->
          Hap.new(
            choose_whole.(a.whole, b.whole),
            b.part,
            b.value,
            Hap.combine_context(a.context, b.context)
          )
        end)
      end)
    end)
  end

  @doc "Wholes are the intersection of outer and inner wholes."
  def bind(pat, f) do
    bind_whole(
      pat,
      fn
        nil, _ -> nil
        _, nil -> nil
        a, b -> TimeSpan.intersection(a, b)
      end,
      f
    )
  end

  def join(pat), do: bind(pat, & &1)

  @doc "Wholes (structure) come from the outer pattern."
  def outer_bind(pat, f) do
    pat = reify(pat)
    pat |> bind_whole(fn a, _ -> a end, f) |> set_steps(pat.steps)
  end

  def outer_join(pat), do: outer_bind(pat, & &1)

  @doc "Wholes (structure) come from the inner patterns."
  def inner_bind(pat, f), do: bind_whole(pat, fn _, b -> b end, f)
  def inner_join(pat), do: inner_bind(pat, & &1)

  @doc """
  Fits a whole cycle of each inner pattern into the hap of the outer
  pattern that holds it.
  """
  def squeeze_join(pat) do
    pat = reify(pat)

    new(fn st ->
      pat
      |> discrete_only()
      |> query(st)
      |> Enum.flat_map(fn outer ->
        outer.value
        |> reify()
        |> focus_span(Hap.whole_or_part(outer))
        |> query(State.set_span(st, outer.part))
        |> Enum.flat_map(fn inner ->
          whole =
            if inner.whole && outer.whole,
              do: TimeSpan.intersection(inner.whole, outer.whole),
              else: :none

          part = TimeSpan.intersection(inner.part, outer.part)

          cond do
            whole == nil or part == nil ->
              []

            true ->
              [
                Hap.new(
                  if(whole == :none, do: nil, else: whole),
                  part,
                  inner.value,
                  Hap.combine_context(inner.context, outer.context)
                )
              ]
          end
        end)
      end)
    end)
  end

  def squeeze_bind(pat, f), do: pat |> fmap(f) |> squeeze_join()

  @doc "Restarts each inner pattern's cycle at the onset of each outer hap (`restart: true` restarts from cycle 0)."
  def reset_join(pat, restart \\ false) do
    pat = reify(pat)

    new(fn st ->
      pat
      |> discrete_only()
      |> query(st)
      |> Enum.flat_map(fn outer ->
        shift = if restart, do: outer.whole.begin, else: F.cycle_pos(outer.whole.begin)

        outer.value
        |> reify()
        |> late(shift)
        |> query(st)
        |> Enum.flat_map(fn inner ->
          part = TimeSpan.intersection(inner.part, outer.part)
          whole = inner.whole && TimeSpan.intersection(inner.whole, outer.whole)

          if part,
            do: [
              Hap.new(whole, part, inner.value, Hap.combine_context(outer.context, inner.context))
            ],
            else: []
        end)
      end)
    end)
  end

  def restart_join(pat), do: reset_join(pat, true)

  # ---------------------------------------------------------------------
  # Patterned arguments (Strudel's `register`)

  @doc """
  Calls `fun.(pat, values)` with the values of patterned `args`.

  When every argument is a plain value (or a mini-notation atom) `fun` is
  called once. Otherwise the arguments are combined with structure from
  the first one and the resulting pattern of patterns is flattened with
  `join` (default `inner_join/1`). With `preserve_steps: true` the result
  keeps the step count of `pat`.
  """
  def patternify(pat, args, fun, opts \\ []) do
    pat = reify(pat)
    join = Keyword.get(opts, :join, &inner_join/1)
    pats = Enum.map(args, &reify/1)

    result =
      if Enum.all?(pats, &match?(%{pure: {:ok, _}}, &1)) do
        pat
        |> fun.(Enum.map(pats, fn %{pure: {:ok, v}} -> v end))
        |> with_locations(Enum.flat_map(pats, & &1.locations))
      else
        [first | rest] = pats

        rest
        |> Enum.reduce(fmap(first, &[&1]), fn p, acc ->
          acc |> fmap(fn list -> fn v -> list ++ [v] end end) |> app_left(p)
        end)
        |> fmap(&fun.(pat, &1))
        |> join.()
      end

    if Keyword.get(opts, :preserve_steps, false), do: set_steps(result, pat.steps), else: result
  end

  @doc false
  def to_fun(f) when is_function(f, 1), do: f
  def to_fun(name) when is_atom(name), do: fn p -> call(name, p, []) end
  def to_fun({name, args}) when is_atom(name), do: fn p -> call(name, p, List.wrap(args)) end

  def to_fun(list) when is_list(list) do
    funs = Enum.map(list, &to_fun/1)
    fn p -> Enum.reduce(funs, p, fn f, acc -> f.(acc) end) end
  end

  defp call(name, pat, args) do
    arity = length(args) + 1

    mod =
      Enum.find(
        [
          __MODULE__,
          Ebb.Extras,
          Ebb.Signals,
          Ebb.Structure,
          Ebb.Tonal,
          Ebb.Sampling,
          Ebb.Controls
        ],
        &(Code.ensure_loaded?(&1) and function_exported?(&1, name, arity))
      )

    mod || raise ArgumentError, "unknown pattern function #{name}/#{arity}"
    apply(mod, name, [pat | args])
  end

  defp lcm_steps(pats) do
    case pats |> Enum.map(& &1.steps) |> Enum.reject(&is_nil/1) do
      [] -> nil
      steps -> Enum.reduce(steps, &frac_lcm/2)
    end
  end

  defp frac_lcm(a, b) do
    if a.n == 0 or b.n == 0,
      do: F.zero(),
      else: F.new(div(abs(a.n * b.n), Integer.gcd(a.n, b.n)), Integer.gcd(a.d, b.d))
  end

  # ---------------------------------------------------------------------
  # Elementary patterns

  @doc "Nothing, with `steps` steps."
  def gap(steps), do: new(fn _ -> [] end, steps)

  @doc "Nothing happens. One step."
  def silence, do: gap(1)

  @doc "Nothing, with zero steps."
  def nothing, do: gap(0)

  @doc "One hap per cycle holding `value`."
  def pure(value) do
    query = fn st ->
      st.span
      |> TimeSpan.span_cycles()
      |> Enum.map(&Hap.new(TimeSpan.whole_cycle(&1.begin), &1, value))
    end

    %{new(query, 1) | pure: {:ok, value}}
  end

  @doc "A continuous constant value with no structure."
  def steady(value), do: new(fn st -> [Hap.new(nil, st.span, value)] end)

  @doc "A continuous signal: `f` gets the query begin (a float, in cycles)."
  def signal(f) do
    new(fn st -> [Hap.new(nil, st.span, f.(F.to_float(st.span.begin)))] end)
  end

  # ---------------------------------------------------------------------
  # Combining patterns

  @doc """
  Plays patterns at the same time. Takes a list, or (for pipes) a pattern
  and another pattern or list: `s("bd") |> stack(s("hh*4"))`.
  """
  def stack(pats) when is_list(pats) do
    pats = Enum.map(pats, &reify/1)
    new(fn st -> Enum.flat_map(pats, &query(&1, st)) end, lcm_steps(pats))
  end

  def stack(pat, others), do: stack([pat | List.wrap(others)])

  @doc "One pattern per cycle, in turn. Inner patterns don't skip cycles."
  def slowcat([]), do: silence()
  def slowcat([pat]), do: reify(pat)

  def slowcat(pats) when is_list(pats) do
    pats = Enum.map(pats, &reify/1)
    n = length(pats)
    tuple = List.to_tuple(pats)

    query = fn st ->
      b = st.span.begin
      pat = elem(tuple, Integer.mod(F.sam(b).n, n))
      offset = F.sub(F.floor(b), F.floor(F.div(b, n)))

      pat
      |> with_hap_time(&F.add(&1, offset))
      |> query(State.set_span(st, TimeSpan.with_time(st.span, &F.sub(&1, offset))))
    end

    query |> new() |> split_queries() |> set_steps(lcm_steps(pats))
  end

  @doc "Alias of `slowcat/1`."
  def cat(pats), do: slowcat(pats)

  @doc "Like `slowcat/1`, but each pattern sees the real cycle number."
  def slowcat_prime([]), do: silence()

  def slowcat_prime(pats) do
    tuple = pats |> Enum.map(&reify/1) |> List.to_tuple()
    n = tuple_size(tuple)

    new(fn st -> query(elem(tuple, Integer.mod(F.sam(st.span.begin).n, n)), st) end)
    |> split_queries()
  end

  @doc "Squeezes the patterns into one cycle, one step each."
  def fastcat([]), do: silence()
  def fastcat([pat]), do: reify(pat)

  def fastcat(pats) when is_list(pats) do
    pats |> slowcat() |> _fast(length(pats)) |> set_steps(length(pats))
  end

  @doc "Alias of `fastcat/1`."
  def sequence(pats), do: fastcat(pats)
  @doc "Alias of `fastcat/1`."
  def seq(pats), do: fastcat(pats)

  @doc """
  Concatenates patterns in one cycle, each taking time in proportion to its
  step count. Items are `{steps, pattern}` or a pattern (which uses its
  own step count, or 1).

      stepcat([{1, "bd"}, {2, "sd hh"}])
  """
  def stepcat([]), do: nothing()

  def stepcat(items) do
    items =
      Enum.map(items, fn
        {w, p} -> {F.new(w), reify(p)}
        p -> p |> reify() |> then(&{&1.steps || F.one(), &1})
      end)

    case items do
      [{w, p}] ->
        set_steps(p, w)

      _ ->
        total = Enum.reduce(items, F.zero(), fn {w, _}, acc -> F.add(acc, w) end)

        {pats, _} =
          Enum.reduce(items, {[], F.zero()}, fn {w, p}, {acc, b} ->
            e = F.add(b, w)

            if F.eq?(w, 0),
              do: {acc, b},
              else: {[_compress(p, F.div(b, total), F.div(e, total)) | acc], e}
          end)

        pats |> Enum.reverse() |> stack() |> set_steps(total)
    end
  end

  @doc "Alias of `stepcat/1`."
  def timecat(items), do: stepcat(items)

  @doc """
  Plays patterns at the same step rate. Lists are sequences:
  `polymeter([["a", "b", "c"], ["d", "e"]])`. Patterns need a step count.
  The step count is the lcm of the inputs' steps, unless `steps` is given.
  """
  def polymeter(pats, steps \\ nil) do
    pats = pats |> Enum.map(&reify/1) |> Enum.filter(&has_steps?/1)

    case pats do
      [] ->
        silence()

      _ ->
        steps = if steps, do: F.new(steps), else: lcm_steps(pats)

        if F.eq?(steps, 0),
          do: nothing(),
          else: pats |> Enum.map(&pace(&1, steps)) |> stack() |> set_steps(steps)
    end
  end

  @doc "Speeds the pattern up or down so it plays `target` steps per cycle."
  def pace(pat, target) do
    patternify(pat, [target], fn pat, [t] ->
      cond do
        pat.steps == nil -> pat
        F.eq?(pat.steps, 0) -> nothing()
        true -> pat |> _fast(F.div(t, pat.steps)) |> set_steps(t)
      end
    end)
  end

  @doc "Multiplies the step count (no change in sound on its own)."
  def expand(pat, factor),
    do: patternify(pat, [factor], fn p, [f] -> with_steps(p, &F.mul(&1, f)) end)

  @doc "Divides the step count."
  def contract(pat, factor),
    do: patternify(pat, [factor], fn p, [f] -> with_steps(p, &F.div(&1, f)) end)

  @doc "Plays the pattern `factor` times as fast, taking `factor` times as many steps."
  def extend(pat, factor), do: pat |> fast(factor) |> expand(factor)

  # ---------------------------------------------------------------------
  # Time

  @doc "Speeds a pattern up. `fast(pat, \"<1 2>\")` alternates speeds."
  def fast(pat, factor),
    do: patternify(pat, [factor], fn p, [f] -> _fast(p, f) end, preserve_steps: true)

  @doc false
  def _fast(pat, factor) do
    pat = reify(pat)
    factor = F.new(factor)

    cond do
      F.eq?(factor, 0) ->
        silence()

      F.lt?(factor, 0) ->
        pat |> _fast(F.neg(factor)) |> rev()

      true ->
        pat
        |> with_query_time(&F.mul(&1, factor))
        |> with_hap_time(&F.div(&1, factor))
        |> set_steps(pat.steps)
    end
  end

  @doc "Slows a pattern down."
  def slow(pat, factor) do
    patternify(
      pat,
      [factor],
      fn p, [f] ->
        if F.eq?(f, 0), do: silence(), else: _fast(p, F.div(1, f))
      end,
      preserve_steps: true
    )
  end

  @doc "Shifts a pattern earlier by `t` cycles (Tidal's `<~`)."
  def early(pat, t), do: patternify(pat, [t], fn p, [t] -> _early(p, t) end, preserve_steps: true)

  @doc false
  def _early(pat, t) do
    t = F.new(t)
    pat |> reify() |> with_query_time(&F.add(&1, t)) |> with_hap_time(&F.sub(&1, t))
  end

  @doc "Shifts a pattern later by `t` cycles (Tidal's `~>`)."
  def late(pat, t),
    do: patternify(pat, [t], fn p, [t] -> _early(p, F.neg(t)) end, preserve_steps: true)

  @doc "`0.25 <~ pat` shifts `pat` a quarter cycle earlier."
  def t <~ pat, do: early(pat, t)
  @doc "`0.25 ~> pat` shifts `pat` a quarter cycle later."
  def t ~> pat, do: late(pat, t)

  @doc "Reverses each cycle."
  def rev(pat) do
    pat = reify(pat)

    query = fn st ->
      cycle = F.sam(st.span.begin)
      next = F.next_sam(st.span.begin)

      reflect = fn span ->
        r = TimeSpan.with_time(span, &F.add(cycle, F.sub(next, &1)))
        TimeSpan.new(r.end, r.begin)
      end

      pat
      |> query(State.set_span(st, reflect.(st.span)))
      |> Enum.map(&Hap.with_span(&1, reflect))
    end

    query |> new() |> split_queries() |> set_steps(pat.steps)
  end

  @doc "Reverses the whole pattern across cycles, not each cycle."
  def revv(pat) do
    neg = fn s -> TimeSpan.new(F.neg(s.end), F.neg(s.begin)) end
    pat |> reify() |> with_query_span(neg) |> with_hap_span(neg)
  end

  @doc "Squeezes each cycle into the span `[b, e)` of the cycle, leaving a gap."
  def compress(pat, b, e), do: patternify(pat, [b, e], fn p, [b, e] -> _compress(p, b, e) end)

  @doc false
  def _compress(pat, b, e) do
    b = F.new(b)
    e = F.new(e)

    if F.gt?(b, e) or F.gt?(b, 1) or F.gt?(e, 1) or F.lt?(b, 0) or F.lt?(e, 0),
      do: silence(),
      else: pat |> _fast_gap(F.div(1, F.sub(e, b))) |> _early(F.neg(b))
  end

  @doc "Speeds up like `fast/2`, but plays each cycle once and leaves a gap."
  def fast_gap(pat, factor), do: patternify(pat, [factor], fn p, [f] -> _fast_gap(p, f) end)

  @doc false
  def _fast_gap(pat, factor) do
    factor = F.new(factor)

    qf = fn span ->
      cycle = F.sam(span.begin)
      bpos = span.begin |> F.sub(cycle) |> F.mul(factor) |> F.min(1)
      epos = span.end |> F.sub(cycle) |> F.mul(factor) |> F.min(1)
      if F.gte?(bpos, 1), do: nil, else: TimeSpan.new(F.add(cycle, bpos), F.add(cycle, epos))
    end

    ef = fn hap ->
      %{begin: b, end: e} = hap.part
      cycle = F.sam(b)
      bpos = b |> F.sub(cycle) |> F.div(factor) |> F.min(1)
      epos = e |> F.sub(cycle) |> F.div(factor) |> F.min(1)
      part = TimeSpan.new(F.add(cycle, bpos), F.add(cycle, epos))

      whole =
        hap.whole &&
          TimeSpan.new(
            F.sub(part.begin, F.div(F.sub(b, hap.whole.begin), factor)),
            F.add(part.end, F.div(F.sub(hap.whole.end, e), factor))
          )

      %{hap | whole: whole, part: part}
    end

    pat |> reify() |> with_query_span_maybe(qf) |> with_hap(ef) |> split_queries()
  end

  @doc "Plays the cycle starting at `sam(b)` across `[b, e)`, repeating (no gap)."
  def focus(pat, b, e) do
    b = F.new(b)
    e = F.new(e)
    pat |> reify() |> _early(F.sam(b)) |> _fast(F.div(1, F.sub(e, b))) |> _early(F.neg(b))
  end

  @doc false
  def focus_span(pat, %TimeSpan{begin: b, end: e}), do: focus(pat, b, e)

  @doc "Plays only `[s, e)` of each cycle, stretched to fill the cycle."
  def zoom(pat, s, e) do
    s = F.new(s)
    e = F.new(e)
    d = F.sub(e, s)

    pat
    |> reify()
    |> with_query_span(&TimeSpan.with_cycle(&1, fn t -> F.add(F.mul(t, d), s) end))
    |> with_hap_span(&TimeSpan.with_cycle(&1, fn t -> F.div(F.sub(t, s), d) end))
    |> split_queries()
  end

  @doc "Repeats each hap `n` times within its own span."
  def ply(pat, n) do
    patternify(pat, [n], fn p, [n] ->
      p |> fmap(&_fast(pure(&1), n)) |> squeeze_join() |> set_steps(p.steps && F.mul(p.steps, n))
    end)
  end

  @doc "Samples the pattern `n` times per cycle (gives structure to signals)."
  def segment(pat, n), do: patternify(pat, [n], fn p, [n] -> struct(p, _fast(pure(true), n)) end)
  @doc "Alias of `segment/2`."
  def seg(pat, n), do: segment(pat, n)

  @doc "Repeats each cycle `n` times."
  def repeat_cycles(pat, n) do
    patternify(
      pat,
      [n],
      fn p, [n] ->
        new(fn st ->
          cycle = F.sam(st.span.begin)
          delta = F.sub(cycle, F.sam(F.div(cycle, n)))

          p
          |> query(State.with_span(st, &TimeSpan.with_time(&1, fn t -> F.sub(t, delta) end)))
          |> Enum.map(
            &Hap.with_span(&1, fn s -> TimeSpan.with_time(s, fn t -> F.add(t, delta) end) end)
          )
        end)
        |> split_queries()
      end,
      preserve_steps: true
    )
  end

  @doc "Shifts the pattern a further 1/n cycle earlier each cycle."
  def iter(pat, n) do
    patternify(
      pat,
      [n],
      fn p, [n] ->
        slowcat(for i <- 0..(trunc(n) - 1)//1, do: _early(p, F.new(i, trunc(n))))
      end,
      preserve_steps: true
    )
  end

  @doc "Like `iter/2`, but shifts later."
  def iter_back(pat, n) do
    patternify(
      pat,
      [n],
      fn p, [n] ->
        slowcat(for i <- 0..(trunc(n) - 1)//1, do: _early(p, F.neg(F.new(i, trunc(n)))))
      end,
      preserve_steps: true
    )
  end

  @doc "Plays forwards then backwards on alternate cycles."
  def palindrome(pat), do: last_of(pat, 2, &rev/1)

  # ---------------------------------------------------------------------
  # Conditional and layering

  @doc "Applies `f` on the first of every `n` cycles. `every(3, :rev)`."
  def every(pat, n, f) do
    f = to_fun(f)

    patternify(pat, [n], fn p, [n] ->
      n = trunc(n)
      if n < 1, do: p, else: slowcat_prime([f.(p) | List.duplicate(p, n - 1)])
    end)
  end

  @doc "Alias of `every/3`."
  def first_of(pat, n, f), do: every(pat, n, f)

  @doc "Applies `f` on the last of every `n` cycles."
  def last_of(pat, n, f) do
    f = to_fun(f)

    patternify(pat, [n], fn p, [n] ->
      n = trunc(n)
      if n < 1, do: p, else: slowcat_prime(List.duplicate(p, n - 1) ++ [f.(p)])
    end)
  end

  @doc "Applies `f` where the boolean pattern is true."
  def when_(pat, bool_pat, f) do
    pat = reify(pat)
    f = to_fun(f)
    bools = reify(bool_pat)
    stack([mask(pat, fmap(bools, &(not truthy?(&1)))), mask(f.(pat), bools)])
  end

  @doc "Layers `f` applied to the pattern on top of the pattern."
  def superimpose(pat, f), do: stack([reify(pat), to_fun(f).(reify(pat))])

  @doc "Stacks the results of each function, without the original."
  def layer(pat, fs), do: fs |> List.wrap() |> Enum.map(&to_fun(&1).(reify(pat))) |> stack()

  @doc "Layers `f` applied to the pattern shifted `t` cycles later. `off(0.125, add: 12)`."
  def off(pat, t, f), do: stack([reify(pat), to_fun(f).(late(pat, t))])

  @doc "Plays the original hard left and `f` applied hard right."
  def jux(pat, f), do: jux_by(pat, 1, f)

  @doc "Like `jux/2`, with `by` (0..1) setting the stereo width."
  def jux_by(pat, by, f) do
    by = by / 2
    pan = fn v, d -> if is_map(v), do: Map.put(v, :pan, Map.get(v, :pan, 0.5) + d), else: v end
    pat = reify(pat)
    stack([fmap(pat, &pan.(&1, -by)), to_fun(f).(fmap(pat, &pan.(&1, by)))])
  end

  # ---------------------------------------------------------------------
  # Structure

  @doc "Keeps the values of `pat`, with structure from the truthy haps of `bool_pat`."
  def struct(pat, bool_pat) do
    pat
    |> reify()
    |> fmap(fn v -> fn b -> if truthy?(b), do: {:keep, v}, else: :drop end end)
    |> app_right(bool_pat)
    |> keep()
  end

  @doc "Keeps the structure of `pat`, silencing where `bool_pat` is falsy."
  def mask(pat, bool_pat) do
    pat
    |> reify()
    |> fmap(fn v -> fn b -> if truthy?(b), do: {:keep, v}, else: :drop end end)
    |> app_left(bool_pat)
    |> keep()
  end

  defp keep(pat) do
    pat |> filter_values(&(&1 != :drop)) |> fmap(fn {:keep, v} -> v end)
  end

  defp truthy?(v), do: v not in [false, nil, 0, 0.0, "0", "f", "false", "~"]

  @doc """
  Euclidean rhythm: `pulses` onsets spread over `steps`. Negative pulses
  invert the rhythm.
  """
  def euclid(pat, pulses, steps), do: euclid_rot(pat, pulses, steps, 0)

  @doc "Like `euclid/3`, rotated right by `rotation` steps (as Strudel's `euclidRot`)."
  def euclid_rot(pat, pulses, steps, rotation) do
    pat = reify(pat)
    steps_pat = reify(steps)

    result =
      patternify(pat, [pulses, steps_pat, rotation], fn p, [k, n, r] -> _euclid(p, k, n, r) end)

    case steps_pat.pure do
      {:ok, n} -> set_steps(result, abs(n))
      _ -> result
    end
  end

  defp _euclid(_pat, pulses, steps, _rot) when pulses == 0 or steps == 0, do: silence()

  defp _euclid(pat, pulses, steps, rot) do
    {pulses, rot} = {trunc(pulses), trunc(rot)}
    steps = abs(trunc(steps))
    cycles = ceil(abs(pulses) / steps)
    bools = bjorklund(pulses, cycles * steps, rot)
    pat |> _fast(cycles) |> struct(fastcat(bools)) |> _fast(F.new(1, cycles))
  end

  @doc "The Bjorklund algorithm, as a list of booleans."
  def bjorklund(ons, steps, rotation \\ 0) do
    abs_ons = abs(ons)
    offs = steps - abs_ons

    {_, {xs, ys}} =
      bjork({abs_ons, offs}, {List.duplicate([true], abs_ons), List.duplicate([false], offs)})

    pattern = List.flatten(xs) ++ List.flatten(ys)
    pattern = if ons < 0, do: Enum.map(pattern, &(not &1)), else: pattern
    rotate(pattern, -rotation)
  end

  defp bjork({ons, offs} = n, x) when min(ons, offs) <= 1, do: {n, x}

  defp bjork({ons, offs}, {xs, ys}) when ons > offs do
    {a, b} = Enum.split(xs, offs)
    bjork({offs, ons - offs}, {Enum.zip_with(a, ys, &(&1 ++ &2)), b})
  end

  defp bjork({ons, offs}, {xs, ys}) do
    {a, b} = Enum.split(ys, ons)
    bjork({ons, offs - ons}, {Enum.zip_with(xs, a, &(&1 ++ &2)), b})
  end

  # rotate(list, n) = list[n..] ++ list[..n], with negative n counting from the end
  defp rotate([], _), do: []

  defp rotate(list, n) do
    {a, b} = Enum.split(list, Integer.mod(n, length(list)))
    b ++ a
  end

  # ---------------------------------------------------------------------
  # Randomness

  @doc """
  Removes haps where `with_pat` (a signal) is not above `x`.
  """
  def degrade_by_with(pat, with_pat, x) do
    pat
    |> reify()
    |> fmap(fn a -> fn _ -> a end end)
    |> app_left(filter_values(reify(with_pat), &(&1 > x)))
  end

  @doc "Randomly drops haps with probability `x` (0..1)."
  def degrade_by(pat, x),
    do: patternify(pat, [x], fn p, [x] -> degrade_by_with(p, rand(), x) end, preserve_steps: true)

  @doc "Randomly drops half of the haps."
  def degrade(pat), do: degrade_by(pat, 0.5)

  @doc "The haps that `degrade_by/2` with the same `x` would keep... inverted."
  def undegrade_by(pat, x) do
    patternify(
      pat,
      [x],
      fn p, [x] ->
        p |> fmap(fn a -> fn _ -> a end end) |> app_left(filter_values(rand(), &(&1 <= x)))
      end,
      preserve_steps: true
    )
  end

  @doc "Applies `f` to a random `x` share of the haps."
  def sometimes_by(pat, x, f) do
    f = to_fun(f)
    pat = reify(pat)

    x
    |> reify()
    |> fmap(fn x -> stack([degrade_by(pat, x), f.(undegrade_by(pat, x))]) end)
    |> inner_join()
  end

  def sometimes(pat, f), do: sometimes_by(pat, 0.5, f)
  def often(pat, f), do: sometimes_by(pat, 0.75, f)
  def rarely(pat, f), do: sometimes_by(pat, 0.25, f)
  def almost_always(pat, f), do: sometimes_by(pat, 0.9, f)
  def almost_never(pat, f), do: sometimes_by(pat, 0.1, f)

  @doc "Chooses among `xs` with the 0..1 values of `pat`; structure comes from the chosen values."
  def choose_in_with(pat, xs) do
    xs = Enum.map(xs, &reify/1) |> List.to_tuple()
    n = tuple_size(xs)

    if n == 0 do
      silence()
    else
      pat
      |> fmap(fn r -> elem(xs, r |> Kernel.*(n) |> floor() |> max(0) |> min(n - 1)) end)
      |> inner_join()
    end
  end

  @doc "Picks one of the patterns at random each cycle."
  def rand_cat(pats), do: choose_in_with(segment(rand(), 1), pats)

  # Strudel's legacy (default) random number generator, emulating JS
  # 32-bit integer arithmetic.
  @doc false
  def time_to_rand(t) do
    t |> time_to_int_seed() |> int_seed_to_rand() |> abs()
  end

  defp time_to_int_seed(x) do
    frac = x / 300 - trunc(x / 300)
    xorwise(trunc(frac * 536_870_912))
  end

  defp int_seed_to_rand(x), do: rem(x, 536_870_912) / 536_870_912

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

  # ---------------------------------------------------------------------
  # Signals

  @doc "Continuous random numbers in [0, 1)."
  def rand do
    new(fn st ->
      seed = Map.get(st.controls, :rand_seed, 0)
      [Hap.new(nil, st.span, time_to_rand(F.to_float(st.span.begin) + seed))]
    end)
  end

  @doc "Continuous random integers in [0, n)."
  def irand(n), do: patternify(rand(), [n], fn r, [n] -> fmap(r, &trunc(&1 * n)) end)

  @doc "Rises from 0 to 1 each cycle."
  def saw, do: signal(&(&1 - Float.floor(&1)))
  @doc "Falls from 1 to 0 each cycle."
  def isaw, do: signal(&(1 - (&1 - Float.floor(&1))))
  @doc "Sine wave between 0 and 1."
  def sine, do: signal(&((:math.sin(2 * :math.pi() * &1) + 1) / 2))
  @doc "Cosine wave between 0 and 1."
  def cosine, do: _early(sine(), F.new(1, 4))
  @doc "Square wave: 0 for the first half of each cycle, 1 for the second."
  def square, do: signal(&Float.floor(2 * (&1 - Float.floor(&1))))
  @doc "Triangle wave between 0 and 1."
  def tri, do: fastcat([isaw(), saw()])
  @doc "Continuous cycle position (the time itself)."
  def time, do: signal(& &1)

  @doc "Scales 0..1 values to `lo..hi`."
  def range(pat, lo, hi) do
    patternify(pat, [lo, hi], fn p, [lo, hi] -> fmap(p, &(&1 * (hi - lo) + lo)) end)
  end

  @doc "Sequence `0 1 .. n-1` in one cycle."
  def run(n),
    do: patternify(pure(nil), [n], fn _, [n] -> fastcat(Enum.to_list(0..(trunc(n) - 1)//1)) end)

  # ---------------------------------------------------------------------
  # Arithmetic on values (structure from the left pattern)

  @doc "Adds to numbers, or to the matching keys of control maps. `n(\"0 2\") |> add(\"<0 12>\")`."
  def add(pat, other), do: op(pat, other, &Kernel.+/2)
  def sub(pat, other), do: op(pat, other, &Kernel.-/2)
  def mul(pat, other), do: op(pat, other, &Kernel.*/2)

  @doc "Merges control maps into `pat`'s values (structure from `pat`)."
  def set(pat, other), do: op(pat, other, fn _, b -> b end)

  defp op(pat, other, f) do
    pat
    |> reify()
    |> fmap(fn a -> fn b -> num_op(a, b, f) end end)
    |> app_left(other)
  end

  defp num_op(a, b, f) when is_map(a) and is_map(b),
    do: Map.merge(a, b, fn _k, x, y -> num_op(x, y, f) end)

  defp num_op(a, b, f) when is_map(a) and is_number(b),
    do: Map.new(a, fn {k, v} -> {k, if(is_number(v), do: f.(v, b), else: v)} end)

  defp num_op(a, b, f) when is_number(a) and is_map(b),
    do: Map.new(b, fn {k, v} -> {k, if(is_number(v), do: f.(a, v), else: v)} end)

  defp num_op(a, b, f) when is_number(a) and is_number(b), do: f.(a, b)
  defp num_op(_a, b, _f), do: b

  defimpl Inspect do
    def inspect(pat, _opts) do
      try do
        haps = pat |> Ebb.Pattern.first_cycle() |> Enum.filter(&Ebb.Hap.has_onset?/1)

        shown =
          haps
          |> Enum.take(16)
          |> Enum.map_join(" ", &"#{inspect(&1.part.begin)}:#{inspect(&1.value)}")

        more = if length(haps) > 16, do: " …", else: ""
        "#Pattern<#{shown}#{more}>"
      rescue
        _ -> "#Pattern<?>"
      end
    end
  end
end

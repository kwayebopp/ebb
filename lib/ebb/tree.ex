# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Tree.Error do
  @moduledoc false
  defexception [:message]
end

defmodule Ebb.Tree do
  @moduledoc """
  Builds a pattern from a tree of function calls, the format other
  languages send to `Ebb.Server`. A tree is plain JSON data:

  | Tree | Means |
  |---|---|
  | `"bd*2 [~ sd]"` | mini-notation |
  | `0.5`, `true` | a constant |
  | `null` | silence |
  | `{"s": "bd", "n": 3}` | a constant control map |
  | `{"str": "x"}` | a literal string, not parsed: `["pure", {"str": "a b"}]` |
  | `{"list": [a, b]}` | a list, for `stack`, `cat`, `layer` ... |
  | `{"frac": [1, 8]}` | an exact fraction |
  | `["fast", 2, PAT]` | `fast(PAT, 2)`: the last element is the pattern |
  | `["s", "bd sd"]` | a constructor, when the function takes no pattern |
  | `["#", A, B]` | Tidal's `A # B`; also `"+"`, `"-"`, `"*"` |

  Where a function expects a function (`every`, `sometimes`, `off`, `jux`,
  `fix` ...), give a call without its pattern, or just a name:

      ["every", 4, ["fast", 2], ["s", "bd*2 [~ sd]"]]
      ["every", 3, "rev", PAT]

  Only the pattern functions of `Ebb.Pattern`, `Ebb.Extras` and
  `Ebb.Controls` can be called, from a fixed list; nothing else in the VM
  is reachable, strings never become atoms, and no code is evaluated.
  """

  alias Ebb.{Controls, Extras, Fraction, Pattern, Sampling, Signals, Structure, Tonal}

  @max_depth 64
  @max_nodes 10_000

  # Arguments (0-based, not counting the pattern) that are functions.
  @fun_args %{
    "every" => [1],
    "first_of" => [1],
    "last_of" => [1],
    "when_" => [1],
    "sometimes_by" => [1],
    "sometimes" => [0],
    "often" => [0],
    "rarely" => [0],
    "almost_always" => [0],
    "almost_never" => [0],
    "some_cycles" => [0],
    "somecycles" => [0],
    "some_cycles_by" => [1],
    "somecycles_by" => [1],
    "superimpose" => [0],
    "layer" => [0],
    "off" => [1],
    "jux" => [0],
    "jux_by" => [1],
    "fix" => [1],
    "unfix" => [1],
    "contrast" => [1, 2],
    "ghost_with" => [1],
    "apply_" => [0],
    "apply_n" => [1],
    "inside" => [1],
    "outside" => [1],
    "chunk" => [1],
    "slow_chunk" => [1],
    "chunk_back" => [1],
    "fast_chunk" => [1],
    "ply_with" => [1],
    "within" => [2],
    "within_" => [2],
    "within_split" => [2],
    "always" => [0],
    "never" => [0]
  }

  # Other names for Ebb's functions: Kernel clashes (round_) and Tidal's
  # run-together spellings.
  @aliases %{
    "round" => "round_",
    "floor" => "floor_",
    "ceil" => "ceil_",
    "div" => "div_",
    "and" => "and_",
    "or" => "or_",
    "apply" => "apply_",
    "when" => "when_",
    "chunkback" => "chunk_back",
    "fastchunk" => "fast_chunk",
    "slowchunk" => "slow_chunk",
    "fastgap" => "fast_gap",
    "iterback" => "iter_back",
    "juxby" => "jux_by",
    "euclidrot" => "euclid_rot",
    "stepearly" => "step_early",
    "steplate" => "step_late",
    "pm" => "polymeter",
    "pr" => "stack",
    "polyrhythm" => "stack"
  }

  # Arguments that are maps of names to patterns.
  @map_args %{"inhabit" => [0]}

  # Arguments that stay plain strings instead of mini-notation.
  @literal_args %{"cf" => [0], "ci" => [0], "cs" => [0, 1], "cp" => [0]}

  # Tidal's operators, read left to right: ["#", A, B] is `A # B`.
  @infix %{"#" => :set, "+" => :add, "-" => :sub, "*" => :mul}

  # Public functions that are plumbing, take raw Elixir functions, or
  # return something other than a pattern.
  @deny ~w(new query query_arc first_cycle patternify reify to_fun with_query_span
    with_query_span_maybe with_query_time with_haps with_hap with_hap_span
    with_hap_time with_value with_context with_steps fmap filter_haps filter_values
    app_both app_left app_right app_whole bind bind_whole inner_bind outer_bind
    squeeze_bind join inner_join outer_join squeeze_join reset_join restart_join
    set_steps sort_haps split_queries has_steps? bjorklund time_to_rand
    choose_in_with echo_with stut_with control controls_match? signal steady
    sound_value note_value did_you_mean onsets_only discrete_only defragment_haps
    remove_nils __info__ module_info chord chord_names scale_names to_notes)

  @doc "Builds the pattern for `tree`, or `{:error, message}`."
  def build(tree) do
    check_size!(tree)
    {:ok, pattern(tree)}
  rescue
    e in [Ebb.Tree.Error, Ebb.Mini.ParseError] -> {:error, Exception.message(e)}
    e -> {:error, "tree: " <> Exception.message(e)}
  end

  @doc "Every name a tree may call, aliases included, sorted."
  def names, do: (Map.keys(functions()) ++ Map.keys(@aliases)) |> Enum.uniq() |> Enum.sort()

  @doc "The names a tree may call, with the arities each accepts (pattern included)."
  def functions do
    case :persistent_term.get({__MODULE__, :functions}, nil) do
      nil ->
        table =
          for mod <- [Pattern, Extras, Signals, Structure, Tonal, Sampling, Controls],
              {fun, arity} <- mod.__info__(:functions),
              name = Atom.to_string(fun),
              name =~ ~r/^[a-z][a-zA-Z0-9_]*\??$/,
              name not in @deny,
              reduce: %{} do
            acc -> Map.update(acc, name, [{mod, fun, arity}], &(&1 ++ [{mod, fun, arity}]))
          end

        :persistent_term.put({__MODULE__, :functions}, table)
        table

      table ->
        table
    end
  end

  # -- patterns ---------------------------------------------------------------

  defp pattern(s) when is_binary(s), do: Pattern.reify(s)
  defp pattern(nil), do: Pattern.silence()
  defp pattern(x) when is_number(x) or is_boolean(x), do: Pattern.pure(x)
  defp pattern(%{} = obj), do: obj |> value() |> Pattern.reify()

  defp pattern([op, a, b]) when is_map_key(@infix, op),
    do: apply(Pattern, @infix[op], [pattern(a), value(b)])

  defp pattern([name | args]) when is_binary(name), do: call(name, args)

  defp pattern(other),
    do: raise(Ebb.Tree.Error, "tree: can't make a pattern from #{short(other)}")

  # A full call. Constructors (s, n, stack, cat, rand ...) take every
  # element as an argument; any other function takes the last element as
  # its pattern, in Tidal's order.
  defp call(name, args) do
    name = Map.get(@aliases, name, name)
    k = length(args)
    choices = Map.get(functions(), name) || unknown!(name)
    fun_args = {name, Map.get(@fun_args, name, [])}
    by_arity = fn a -> Enum.find(choices, fn {_, _, n} -> n == a end) end

    cond do
      constructor?(name, k) and by_arity.(k) ->
        apply_call(by_arity.(k), Enum.map(Enum.with_index(args), &arg(&1, fun_args)))

      k >= 1 and by_arity.(k) ->
        {rest, [pat]} = Enum.split(args, -1)

        apply_call(by_arity.(k), [
          pattern(pat) | Enum.map(Enum.with_index(rest), &arg(&1, fun_args))
        ])

      true ->
        arities =
          choices |> Enum.map(fn {_, _, a} -> a - 1 end) |> Enum.uniq() |> Enum.join(" or ")

        raise Ebb.Tree.Error,
              "tree: #{name} takes #{arities} argument(s) before its pattern, got #{max(k - 1, 0)}"
    end
  end

  # A control (s, n, lpf ...) builds a pattern from one argument and sets
  # itself on a pattern given two: ["lpf", 800, PAT].
  defp constructor?(name, k) do
    if Map.has_key?(controls(), name), do: k == 1, else: name in constructors()
  end

  defp controls do
    for {f, 1} <- Controls.__info__(:functions), into: %{}, do: {Atom.to_string(f), true}
  end

  # Functions whose first argument is a value rather than a pattern.
  defp constructors do
    ~w(pure silence gap nothing stack cat slowcat fastcat seq sequence stepcat timecat
        polymeter rand_cat choose_cycles cycle_choose run irand rand saw isaw sine cosine
        square tri time cf ci cs cp sine2 cosine2 saw2 isaw2 isquare square2 isquare2 tri2
        itri itri2 rand2 brand brand_by perlin randrun choose wchoose wchoose_cycles wrandcat
        randcat stack_left stack_right stack_center stack_centre stepalt polymeter_steps
        arrange)
  end

  defp apply_call({mod, fun, _}, args) do
    apply(mod, fun, args)
  rescue
    e in [Ebb.Tree.Error, Ebb.Mini.ParseError] -> reraise e, __STACKTRACE__
    e -> raise Ebb.Tree.Error, "tree: #{fun}: #{e |> Exception.message() |> one_line()}"
  end

  defp one_line(msg),
    do: msg |> String.replace(~r/\s*\n\s*(\*\s*)?/, " ") |> String.trim()

  # -- arguments --------------------------------------------------------------

  defp arg({tree, i}, {name, fun_args}) do
    cond do
      i in fun_args ->
        function(tree)

      is_map(tree) and i in Map.get(@map_args, name, []) ->
        Map.new(tree, fn {k, v} -> {k, pattern(v)} end)

      is_binary(tree) and i in Map.get(@literal_args, name, []) ->
        tree

      true ->
        value(tree)
    end
  end

  # Plain values: numbers stay numbers (most functions take patterns of
  # them anyway), strings are mini-notation, calls are patterns.
  defp value(x) when is_number(x) or is_boolean(x) or is_nil(x), do: x
  defp value(s) when is_binary(s), do: Pattern.reify(s)
  defp value(%{"str" => s}) when is_binary(s), do: s

  defp value(%{"frac" => [n, d]}) when is_integer(n) and is_integer(d) and d != 0,
    do: Fraction.new(n, d)

  defp value(%{"list" => items}) when is_list(items), do: Enum.map(items, &value/1)

  defp value(%{} = obj) when map_size(obj) > 0,
    do: Map.new(obj, fn {k, v} -> {control!(k), scalar!(v)} end)

  defp value([name | _] = call) when is_binary(name), do: pattern(call)
  defp value(other), do: raise(Ebb.Tree.Error, "tree: unexpected #{short(other)}")

  # A function argument: a name, a call without its pattern, or a list
  # of those (for `layer`).
  defp function(name) when is_binary(name), do: function([name])
  defp function(%{"list" => items}) when is_list(items), do: Enum.map(items, &function/1)

  defp function([name | args]) when is_binary(name) do
    name = Map.get(@aliases, name, name)
    k = length(args)
    choices = Map.get(functions(), name) || unknown!(name)

    case Enum.find(choices, fn {_, _, a} -> a == k + 1 end) do
      nil ->
        raise Ebb.Tree.Error, "tree: #{name} with #{k} arguments can't be used as a function"

      fun ->
        fun_args = {name, Map.get(@fun_args, name, [])}
        args = Enum.map(Enum.with_index(args), &arg(&1, fun_args))
        fn p -> apply_call(fun, [p | args]) end
    end
  end

  defp function(other),
    do: raise(Ebb.Tree.Error, "tree: expected a function, got #{short(other)}")

  defp control!(key) do
    atom = String.to_existing_atom(key)

    if Controls.did_you_mean(atom) == nil and known_control?(atom),
      do: atom,
      else: bad_control!(key)
  rescue
    _ in ArgumentError -> bad_control!(key)
  end

  defp known_control?(atom), do: function_exported?(Controls, atom, 1) or atom in [:end]

  defp bad_control!(key),
    do: raise(Ebb.Tree.Error, "tree: unknown control #{inspect(key)}")

  defp scalar!(v) when is_number(v) or is_binary(v) or is_boolean(v), do: v

  defp scalar!(v),
    do: raise(Ebb.Tree.Error, "tree: control values must be numbers or strings, got #{short(v)}")

  defp unknown!(name) do
    guess =
      functions()
      |> Map.keys()
      |> Enum.max_by(&String.jaro_distance(&1, name), fn -> nil end)

    hint =
      if guess && String.jaro_distance(guess, name) >= 0.8,
        do: " (did you mean #{guess}?)",
        else: ""

    raise Ebb.Tree.Error, "tree: unknown function #{inspect(name)}#{hint}"
  end

  # -- limits -------------------------------------------------------------------

  defp check_size!(tree) do
    if count(tree, 0) > @max_nodes,
      do: raise(Ebb.Tree.Error, "tree: more than #{@max_nodes} nodes")
  end

  defp count(_tree, depth) when depth > @max_depth,
    do: raise(Ebb.Tree.Error, "tree: nested more than #{@max_depth} deep")

  defp count(list, depth) when is_list(list),
    do: Enum.reduce(list, 1, &(&2 + count(&1, depth + 1)))

  defp count(%{} = map, depth),
    do: Enum.reduce(map, 1, fn {_, v}, n -> n + count(v, depth + 1) end)

  defp count(_, _), do: 1

  defp short(x), do: x |> JSON.encode!() |> String.slice(0, 60)
end

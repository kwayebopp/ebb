# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Mini do
  @moduledoc """
  Mini-notation parser, following Strudel's `krill.pegjs` grammar and
  `mini.mjs` semantics.

  | syntax         | meaning                                              |
  |----------------|------------------------------------------------------|
  | `a b c`        | sequence: steps share the cycle                      |
  | `[a b]`        | sub-sequence in one step                             |
  | `<a b>`        | one step per cycle, in turn                          |
  | `a, b`         | stack (also inside `[]`, `<>` and `{}`)              |
  | `a \\| b`       | random choice, per cycle                             |
  | `a b . c d`    | grouping: `[a b] [c d]`                              |
  | `{a b c, d e}` | polymeter, `{...}%4` sets steps per cycle            |
  | `~` or `-`     | rest                                                 |
  | `a*2`, `a/2`   | faster, slower (factor may be a pattern: `a*<2 3>`)  |
  | `a!3`, `a !`   | replicate                                            |
  | `a@3`, `a _ _` | weight (elongate)                                    |
  | `a?`, `a?0.3`  | degrade (randomly drop)                              |
  | `a(3,8,2)`     | euclidean rhythm: pulses, steps, rotation            |
  | `a:3`          | tail: makes the list `["a", 3]` (`bd:3` for `s`)     |
  | `0..3`         | range: `0 1 2 3`                                     |
  | `^a b`         | marks the sequence as the source of the step count   |

  Words become strings, numbers become integers or floats.
  """

  alias Ebb.Fraction, as: F
  alias Ebb.Pattern, as: P

  defmodule ParseError do
    defexception [:message, :position]
  end

  @rand_offset 0.0003

  @doc "Parses mini-notation into a pattern. Raises `Ebb.Mini.ParseError`."
  @spec parse!(String.t()) :: P.t()
  def parse!(code) when is_binary(code) do
    ast = ast!(code)

    ast =
      case Ebb.Source.position(code) do
        nil -> ast
        position -> relocate(ast, &Ebb.Source.location(code, position, &1))
      end

    compile(ast).pat
  end

  # Turns each word's byte range into its place in the source.
  defp relocate({:atom, value, loc}, f), do: {:atom, value, f.(loc)}
  defp relocate(node, f) when is_list(node), do: Enum.map(node, &relocate(&1, f))

  defp relocate(node, f) when is_map(node),
    do: Map.new(node, fn {k, v} -> {k, relocate(v, f)} end)

  defp relocate(node, f) when is_tuple(node),
    do: node |> Tuple.to_list() |> relocate(f) |> List.to_tuple()

  defp relocate(node, _f), do: node

  @doc "Parses mini-notation, returning `{:ok, pattern}` or `{:error, message}`."
  def parse(code) do
    {:ok, parse!(code)}
  rescue
    e in ParseError -> {:error, e.message}
  end

  @doc "Parses mini-notation into its syntax tree."
  def ast!(code) do
    do_ast!(code)
  rescue
    e in ParseError ->
      pos = min(e.position || 0, byte_size(code))
      <<before::binary-size(^pos), after_::binary>> = code

      reraise ParseError,
              [
                message: "mini: #{e.message} at column #{pos + 1}: #{before}‸#{after_}",
                position: e.position
              ],
              __STACKTRACE__
  end

  defp do_ast!(code) do
    tokens = tokenize(code)
    st = %{tokens: tokens, seed: 0, code: code}
    {node, st} = stack_or_choose(st)

    case st.tokens do
      [] -> node
      [tok | _] -> error(st, tok, "unexpected #{describe(tok)}")
    end
  end

  # ---------------------------------------------------------------------
  # Tokenizer: {type, value, {start, end}, ws_before?}

  @step_chars ~c"~-#.^_'"

  defp tokenize(code), do: tokenize(code, 0, false, [])

  defp tokenize(<<>>, _pos, _ws, acc), do: Enum.reverse(acc)

  defp tokenize(<<c::utf8, rest::binary>>, pos, _ws, acc) when c in [?\s, ?\t, ?\n, ?\r, 0xA0],
    do: tokenize(rest, pos + byte_size(<<c::utf8>>), true, acc)

  defp tokenize(<<"..", rest::binary>>, pos, ws, acc),
    do: tokenize(rest, pos + 2, false, [{:range, "..", {pos, pos + 2}, ws} | acc])

  defp tokenize(<<c, rest::binary>>, pos, ws, acc) when c in ~c"[]<>{}(),|*/!@?:%" do
    type =
      %{
        ?[ => :lbrack,
        ?] => :rbrack,
        ?< => :lt,
        ?> => :gt,
        ?{ => :lbrace,
        ?} => :rbrace,
        ?( => :lparen,
        ?) => :rparen,
        ?, => :comma,
        ?| => :pipe,
        ?* => :star,
        ?/ => :slash,
        ?! => :bang,
        ?@ => :at,
        ?? => :question,
        ?: => :colon,
        ?% => :percent
      }[c]

    tokenize(rest, pos + 1, false, [{type, <<c>>, {pos, pos + 1}, ws} | acc])
  end

  defp tokenize(<<"^", rest::binary>>, pos, ws, acc),
    do: tokenize(rest, pos + 1, false, [{:caret, "^", {pos, pos + 1}, ws} | acc])

  defp tokenize(bin, pos, ws, acc) do
    {word, rest} = take_word(bin, "")

    if word == "" do
      <<c::utf8, _::binary>> = bin

      raise ParseError,
        message: "unexpected character #{inspect(<<c::utf8>>)}",
        position: pos
    end

    len = byte_size(word)

    tok =
      cond do
        word == "." -> {:dot, word, {pos, pos + len}, ws}
        word =~ ~r/^_+$/ -> {:under, word, {pos, pos + len}, ws}
        true -> {:word, word, {pos, pos + len}, ws}
      end

    tokenize(rest, pos + len, false, [tok | acc])
  end

  defp take_word(<<"..", _::binary>> = rest, word), do: {word, rest}

  defp take_word(<<c::utf8, rest::binary>> = bin, word) do
    if step_char?(c), do: take_word(rest, word <> <<c::utf8>>), else: {word, bin}
  end

  defp take_word(<<>>, word), do: {word, ""}

  defp step_char?(c), do: c in @step_chars or (c >= ?0 and c <= ?9) or letter?(c)

  defp letter?(c),
    do:
      (c >= ?a and c <= ?z) or (c >= ?A and c <= ?Z) or
        (c > 127 and String.match?(<<c::utf8>>, ~r/^\p{L}$/u))

  # ---------------------------------------------------------------------
  # Parser

  defp peek(%{tokens: [tok | _]}), do: tok
  defp peek(_), do: nil
  defp type(nil), do: nil
  defp type({t, _, _, _}), do: t
  defp advance(%{tokens: [_ | rest]} = st), do: %{st | tokens: rest}

  @closers %{rbrack: "]", gt: ">", rbrace: "}", rparen: ")"}

  defp expect(st, t) do
    case peek(st) do
      {^t, _, _, _} ->
        advance(st)

      nil ->
        raise ParseError,
          message: "expected #{inspect(@closers[t])} but the pattern ended",
          position: byte_size(st.code)

      tok ->
        error(st, tok, "expected #{inspect(@closers[t])} but found #{describe(tok)}")
    end
  end

  defp error(_st, {_, _, {pos, _}, _}, msg),
    do: raise(ParseError, message: msg, position: pos)

  defp describe({_, v, _, _}), do: inspect(v)

  defp stack_or_choose(st) do
    {head, st} = sequence(st)

    case type(peek(st)) do
      :comma ->
        {tail, st} = tail(st, :comma)
        {{:stack, [head | tail]}, st}

      :pipe ->
        {tail, st} = tail(st, :pipe)
        {{:rand, [head | tail], st.seed}, %{st | seed: st.seed + 1}}

      :dot ->
        {tail, st} = tail(st, :dot)
        {{:feet, [head | tail]}, %{st | seed: st.seed + 1}}

      _ ->
        {head, st}
    end
  end

  defp polymeter_stack(st) do
    {head, st} = sequence(st)
    {tail, st} = if type(peek(st)) == :comma, do: tail(st, :comma), else: {[], st}
    {[head | tail], st}
  end

  defp tail(st, sep) do
    if type(peek(st)) == sep do
      {seq, st} = st |> advance() |> sequence()
      {more, st} = tail(st, sep)
      {[seq | more], st}
    else
      {[], st}
    end
  end

  @seq_end [nil, :rbrack, :gt, :rbrace, :rparen, :comma, :pipe, :dot]

  defp sequence(st) do
    {marked, st} = if type(peek(st)) == :caret, do: {true, advance(st)}, else: {false, st}

    if type(peek(st)) in @seq_end do
      tok = peek(st)

      if tok,
        do: error(st, tok, "expected a step but found #{describe(tok)}"),
        else: raise(ParseError, message: "empty pattern", position: 0)
    end

    {elements, st} = elements(st, [])
    {{:seq, elements, marked}, st}
  end

  defp elements(st, acc) do
    if type(peek(st)) in @seq_end do
      {Enum.reverse(acc), st}
    else
      {el, st} = element(st)
      elements(st, [el | acc])
    end
  end

  defp element(st) do
    {node, st} = slice(st)
    ops(st, %{node: node, ops: [], weight: 1, reps: 1})
  end

  defp slice(st) do
    case peek(st) do
      {:word, w, loc, _} ->
        {atom(w, loc), advance(st)}

      {:lbrack, _, _, _} ->
        {node, st} = st |> advance() |> stack_or_choose()
        {node, expect(st, :rbrack)}

      {:lt, _, _, _} ->
        {seqs, st} = st |> advance() |> polymeter_stack()
        {{:slowseq, seqs}, expect(st, :gt)}

      {:lbrace, _, _, _} ->
        {seqs, st} = st |> advance() |> polymeter_stack()
        st = expect(st, :rbrace)

        case peek(st) do
          {:percent, _, _, _} ->
            {steps, st} = st |> advance() |> slice()
            {{:polymeter, seqs, steps}, st}

          _ ->
            {{:polymeter, seqs, nil}, st}
        end

      nil ->
        raise ParseError,
          message: "the pattern ended where a step was expected",
          position: byte_size(st.code)

      tok ->
        error(st, tok, "expected a step but found #{describe(tok)}")
    end
  end

  defp atom(w, loc) when w in ["~", "-"], do: {:rest, loc}
  defp atom(w, loc), do: {:atom, to_value(w), loc}

  defp to_value(w) do
    if w =~ ~r/^-?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?$/ do
      if w =~ ~r/^-?\d+$/, do: String.to_integer(w), else: parse_float(w)
    else
      w
    end
  end

  defp parse_float(w) do
    w = if String.starts_with?(w, "."), do: "0" <> w, else: w
    w = String.replace(w, "-.", "-0.")
    w = String.replace(w, ~r/\.(?=$|[eE])/, ".0")
    {f, ""} = Float.parse(w)
    f
  end

  defp adjacent_number(st) do
    case peek(st) do
      {:word, w, _, false} ->
        case to_value(w) do
          n when is_number(n) -> {n, advance(st)}
          _ -> {nil, st}
        end

      _ ->
        {nil, st}
    end
  end

  defp ops(st, el) do
    case type(peek(st)) do
      t when t in [:at, :under] ->
        {count, st} =
          case peek(st) do
            {:under, u, _, _} -> {String.length(u) + 1, advance(st)}
            _ -> st |> advance() |> adjacent_number() |> then(fn {n, st} -> {n || 2, st} end)
          end

        ops(st, %{el | weight: el.weight + count - 1})

      :bang ->
        {n, st} = st |> advance() |> adjacent_number()
        reps = el.reps + (n || 2) - 1
        ops = Enum.reject(el.ops, &match?({:replicate, _}, &1)) ++ [{:replicate, reps}]
        ops(st, %{el | reps: reps, weight: reps, ops: ops})

      :lparen ->
        st = advance(st)
        {pulse, st} = sequence(st)
        {step, st} = optional_arg(st)
        {rot, st} = optional_arg(st)
        st = expect(st, :rparen)
        ops(st, %{el | ops: el.ops ++ [{:euclid, pulse, step, rot}]})

      :star ->
        {amount, st} = st |> advance() |> slice()
        ops(st, %{el | ops: el.ops ++ [{:fast, amount}]})

      :slash ->
        {amount, st} = st |> advance() |> slice()
        ops(st, %{el | ops: el.ops ++ [{:slow, amount}]})

      :question ->
        {amount, st} = st |> advance() |> adjacent_number()
        ops(%{st | seed: st.seed + 1}, %{el | ops: el.ops ++ [{:degrade, amount, st.seed}]})

      :colon ->
        {other, st} = st |> advance() |> slice()
        ops(st, %{el | ops: el.ops ++ [{:tail, other}]})

      :range ->
        {other, st} = st |> advance() |> slice()
        ops(st, %{el | ops: el.ops ++ [{:range, other}]})

      _ ->
        {el, st}
    end
  end

  defp optional_arg(st) do
    case type(peek(st)) do
      :comma -> st |> advance() |> sequence()
      _ -> {nil, st}
    end
  end

  # ---------------------------------------------------------------------
  # Compiler: AST -> %{pat, weight, steps_source}

  defp compile({:rest, _loc}), do: info(P.silence())

  defp compile({:atom, value, loc}), do: value |> P.pure() |> P.with_locations([loc]) |> info()

  defp compile({:seq, elements, marked}) do
    children = Enum.map(elements, &compile_element/1)
    sourced = Enum.filter(children, & &1.steps_source)
    weight = Enum.reduce(children, F.zero(), &F.add(F.new(&1.weight), &2))

    pat = P.stepcat(Enum.map(children, &{&1.weight, &1.pat}))

    steps =
      case sourced do
        [] -> weight
        _ -> F.mul(weight, lcm(Enum.map(sourced, & &1.pat.steps)))
      end

    %{pat: P.set_steps(pat, steps), weight: weight, steps_source: marked or sourced != []}
  end

  defp compile({:stack, seqs}) do
    children = Enum.map(seqs, &compile/1)
    children |> Enum.map(& &1.pat) |> P.stack() |> with_sourced_steps(children)
  end

  defp compile({:slowseq, seqs}) do
    children = Enum.map(seqs, &compile/1)

    children
    |> Enum.map(&P._fast(&1.pat, F.div(1, &1.weight)))
    |> P.stack()
    |> with_sourced_steps(children)
  end

  defp compile({:polymeter, seqs, steps_node}) do
    children = Enum.map(seqs, &compile/1)

    spc =
      if steps_node,
        do: compile(steps_node).pat,
        else: P.pure(hd(children).weight)

    pat =
      children
      |> Enum.map(fn c -> P.fast(c.pat, P.fmap(spc, &F.div(&1, c.weight))) end)
      |> P.stack()

    %{info(pat) | steps_source: Enum.any?(children, & &1.steps_source)}
  end

  defp compile({:rand, seqs, seed}) do
    children = Enum.map(seqs, &compile/1)

    P.rand()
    |> P._early(@rand_offset * seed)
    |> P.segment(1)
    |> P.choose_in_with(Enum.map(children, & &1.pat))
    |> with_sourced_steps(children)
  end

  defp compile({:feet, seqs}) do
    children = Enum.map(seqs, &compile/1)

    %{
      info(P.fastcat(Enum.map(children, & &1.pat)))
      | steps_source: Enum.any?(children, & &1.steps_source)
    }
  end

  defp compile_element(%{node: node, ops: ops, weight: weight}) do
    child = compile(node)
    pat = Enum.reduce(ops, child.pat, &apply_op/2)
    %{child | pat: pat, weight: weight}
  end

  defp with_sourced_steps(pat, children) do
    sourced = Enum.filter(children, & &1.steps_source)

    case sourced do
      [] -> info(pat)
      _ -> %{info(P.set_steps(pat, lcm(Enum.map(sourced, & &1.pat.steps)))) | steps_source: true}
    end
  end

  defp info(pat), do: %{pat: pat, weight: 1, steps_source: false}

  defp apply_op({:fast, amount}, pat), do: P.fast(pat, compile(amount).pat)
  defp apply_op({:slow, amount}, pat), do: P.slow(pat, compile(amount).pat)
  defp apply_op({:replicate, n}, pat), do: pat |> P.repeat_cycles(n) |> P._fast(n)

  defp apply_op({:euclid, pulse, nil, _}, pat), do: P.segment(pat, compile(pulse).pat)

  defp apply_op({:euclid, pulse, step, rot}, pat) do
    rot = if rot, do: compile(rot).pat, else: 0
    P.euclid_rot(pat, compile(pulse).pat, compile(step).pat, rot)
  end

  defp apply_op({:degrade, amount, seed}, pat) do
    P.degrade_by_with(pat, P._early(P.rand(), @rand_offset * seed), amount || 0.5)
  end

  defp apply_op({:tail, other}, pat) do
    pat
    |> P.fmap(fn a -> fn b -> if is_list(a), do: a ++ [b], else: [a, b] end end)
    |> P.app_left(compile(other).pat)
  end

  defp apply_op({:range, other}, pat) do
    friend = compile(other).pat

    P.squeeze_bind(pat, fn a ->
      P.bind(friend, fn b -> P.fastcat(arange(a, b)) end)
    end)
  end

  defp arange(a, b) when a <= b, do: Enum.to_list(a..b//1)
  defp arange(a, b), do: Enum.to_list(a..b//-1)

  defp lcm(steps) do
    steps
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(fn a, b ->
      if a.n == 0 or b.n == 0,
        do: F.zero(),
        else: F.new(div(abs(a.n * b.n), Integer.gcd(a.n, b.n)), Integer.gcd(a.d, b.d))
    end)
  end
end

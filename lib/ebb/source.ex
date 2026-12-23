# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Source do
  @moduledoc """
  Knows where the strings in evaluated code are, so an editor can highlight
  the mini-notation words that are sounding.

  A string is plain text by the time `Ebb.Mini` parses it. So for code from
  an editor, `Ebb.Eval` wraps each string literal in `str/2`, which returns
  the string unchanged and remembers its position in the process dictionary.
  `Ebb.Mini.parse!/1` looks the text up there and gives every word a
  `{source, gen, line, from, to}` location: `line` and the columns are
  0-based, columns count code points, and `to` is exclusive.

  When the same text was seen more than once, the latest one not yet parsed
  wins: arguments are evaluated just before the call that parses them.
  """

  @str :__ebb_str__

  @doc "Options for `Code.string_to_quoted/2`, for use with `unwrap/1`."
  def parser_options do
    wrap = fn literal, meta -> {:ok, {:__block__, meta, [literal]}} end
    [columns: true, token_metadata: true, literal_encoder: wrap]
  end

  @doc "Undoes the wrapping of literals, keeping string positions for `track/2` or `plain/1`."
  def unwrap({:__block__, meta, [literal]}) when is_binary(literal), do: {@str, meta, [literal]}

  def unwrap({:__block__, _, [literal]})
      when not (is_tuple(literal) and tuple_size(literal) == 3),
      do: unwrap(literal)

  def unwrap(node), do: descend(node, &unwrap/1)

  @doc "The syntax tree with ordinary strings, without positions."
  def plain({@str, _, [string]}), do: string
  def plain(node), do: descend(node, &plain/1)

  # Forms whose arguments are not all values, so their strings stay as they are.
  @opaque_forms [
    :<<>>,
    :<>,
    :"::",
    :^,
    :@,
    :when,
    :quote,
    :match?,
    :destructure,
    :import,
    :alias,
    :require,
    :use,
    :defmodule,
    :defprotocol,
    :defimpl,
    :defstruct,
    :defexception,
    :def,
    :defp,
    :defmacro,
    :defmacrop
  ]

  @doc """
  The syntax tree with each string value wrapped in `str/2`. `text` is what
  `source` holds from 1-based `line` on.
  """
  def track(ast, text, source, line, gen) do
    lines = text |> String.split("\n") |> List.to_tuple()
    values(ast, %{lines: lines, first: line, source: source, gen: gen})
  end

  defp values({@str, meta, [string]}, ctx) do
    case locate(string, meta, 1, ctx) do
      nil -> string
      position -> remote(:str, [string, Macro.escape(position)])
    end
  end

  defp values({:sigil_m, meta, [{:<<>>, inner, [string]}, _]} = sigil, ctx)
       when is_binary(string) do
    case locate(string, inner ++ meta, 3, ctx) do
      nil -> sigil
      position -> remote(:then, [remote(:str, [string, Macro.escape(position)]), sigil])
    end
  end

  # Patterns on the left, values on the right.
  defp values({op, meta, [left, right]}, ctx) when op in [:=, :<-, :->],
    do: {op, meta, [plain(left), values(right, ctx)]}

  defp values({form, _, args} = node, _ctx) when form in @opaque_forms and is_list(args),
    do: plain(node)

  defp values(node, ctx), do: descend(node, &values(&1, ctx))

  defp remote(name, args), do: {{:., [], [__MODULE__, name]}, [], args}

  defp descend({form, meta, args}, f) when is_list(meta), do: {f.(form), meta, f.(args)}
  defp descend({a, b}, f), do: {f.(a), f.(b)}
  defp descend([head | tail], f), do: [f.(head) | f.(tail)]
  defp descend(other, _f), do: other

  # `{source, gen, [{byte offset, line, column}]}`, with an entry for each line
  # of the string. nil unless the source text is the string itself, so strings
  # with escapes are left out.
  defp locate(string, meta, opening, ctx) do
    row = meta[:line] - ctx.first
    column = meta[:column] - 1

    {row, first_column, column} =
      if meta[:delimiter] in [~s("""), "'''"],
        do: {row + 1, meta[:indentation] || 0, meta[:indentation] || 0},
        else: {row, column + opening, 0}

    parts = String.split(string, "\n")
    last = length(parts) - 1

    {starts, _} =
      parts
      |> Enum.with_index()
      |> Enum.map_reduce(0, fn {part, i}, offset ->
        column = if i == 0, do: first_column, else: column
        found = ctx.lines |> line_at(row + i) |> drop(column)
        same? = if i == last, do: String.starts_with?(found, part), else: found == part

        {same? && {offset, row + i + ctx.first - 1, column}, offset + byte_size(part) + 1}
      end)

    if Enum.all?(starts), do: {ctx.source, ctx.gen, starts}
  end

  defp line_at(lines, row) when row >= 0 and row < tuple_size(lines), do: elem(lines, row)
  defp line_at(_, _), do: ""

  defp drop(text, 0), do: text
  defp drop(<<_::utf8, rest::binary>>, n), do: drop(rest, n - 1)
  defp drop(_, _), do: ""

  # ---------------------------------------------------------------------

  @doc false
  # `{the last one parsed, those not parsed yet}` for each text
  def str(string, position) do
    known = Process.get(__MODULE__, %{})
    {_, waiting} = Map.get(known, string, {nil, []})
    Process.put(__MODULE__, Map.put(known, string, {nil, [position | waiting]}))
    string
  end

  @doc false
  def then(_string, value), do: value

  @doc false
  # The position of the string about to be parsed, or nil.
  def position(string) do
    known = Process.get(__MODULE__, %{})

    case known do
      %{^string => {_, [position | waiting]}} ->
        Process.put(__MODULE__, Map.put(known, string, {position, waiting}))
        position

      %{^string => {position, []}} ->
        position

      _ ->
        nil
    end
  end

  @doc false
  # Runs `fun` in another process as if in this one.
  def carry(fun) do
    known = Process.get(__MODULE__)

    fn ->
      if known, do: Process.put(__MODULE__, known)
      fun.()
    end
  end

  @doc false
  # A word's byte range in `string` as a location in the source.
  def location(string, {source, gen, starts}, {from, to}) do
    {offset, line, column} = starts |> Enum.reverse() |> Enum.find(&(elem(&1, 0) <= from))
    from_column = column + code_points(binary_part(string, offset, from - offset))

    {source, gen, line, from_column,
     from_column + code_points(binary_part(string, from, to - from))}
  end

  defp code_points(text), do: text |> String.codepoints() |> length()
end

# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Eval do
  @moduledoc """
  Evaluates Elixir code sent by an editor, as `iex` would.

  Use it through `Ebb.Live.eval_source/4`, or from outside the node with
  `bin/ebb-eval`. Variables, imports and aliases last from one evaluation to
  the next, and `use Ebb` is already done.

  This runs any code it is given, so it is not reachable from the pattern
  server. Callers come through Erlang distribution, which needs the node's
  cookie.
  """

  use GenServer

  @timeout 10_000
  @max_value 2_000
  @max_output 10_000

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "See `Ebb.Live.eval_source/4`."
  def eval(code, source, line, gen) do
    GenServer.call(__MODULE__, {:eval, code, source, line, gen}, :infinity)
  catch
    :exit, {:noproc, _} ->
      reply(%{errors: [error("Ebb.Eval is not running")], source: source, gen: gen})
  end

  @doc false
  # Entry point for bin/ebb-eval: base64 in, one line of JSON on stdout.
  def request(code, source, line, gen) do
    Base.decode64!(code)
    |> eval(Base.decode64!(source), line, gen)
    |> JSON.encode!()
    |> IO.puts()
  end

  @doc false
  # Ebb.Live reports what it played, `{:slot, slot}`, or could not play,
  # `{:rejected, slot, message}`. `where` is the caller's `{file, line}`, or
  # nil when only the top-level statement's line is known. Notes go to the
  # server as messages, so they survive if the evaluation is killed.
  def note(result, where \\ nil) do
    with {server, ref, source, line} <- Process.get(__MODULE__) do
      line =
        case where do
          {^source, line} -> line
          _ -> line
        end

      send(server, {ref, result, line})
    end

    :ok
  end

  @doc false
  # Runs before each top-level statement (see `mark_lines/1`).
  def at(line) do
    with {server, ref, source, _} <- Process.get(__MODULE__),
         do: Process.put(__MODULE__, {server, ref, source, line})

    :ok
  end

  @impl true
  def init(opts) do
    env = Code.env_for_eval([])
    {_, binding, env} = Code.eval_quoted_with_env(quote(do: use(Ebb)), [], env)
    {:ok, %{binding: binding, env: env, timeout: Keyword.get(opts, :timeout, @timeout)}}
  end

  @impl true
  def handle_call({:eval, code, source, line, gen}, _from, st) do
    server = self()
    ref = make_ref()
    {:ok, io} = StringIO.open("", encoding: :unicode)

    {pid, monitor} =
      spawn_monitor(fn ->
        Process.group_leader(self(), io)
        Process.put(__MODULE__, {server, ref, source, nil})
        exit({ref, run(code, source, line, st)})
      end)

    result =
      receive do
        {:DOWN, ^monitor, _, _, {^ref, result}} -> result
        {:DOWN, ^monitor, _, _, reason} -> {:error, error("exited: #{inspect(reason)}")}
      after
        st.timeout ->
          Process.exit(pid, :kill)
          receive do: ({:DOWN, ^monitor, _, _, _} -> :ok)
          {:error, error("still running after #{st.timeout} ms; stopped")}
      end

    {_, output} = StringIO.contents(io)
    StringIO.close(io)
    notes = notes(ref)

    slots = for {{:slot, slot}, _} <- notes, uniq: true, do: slot_name(slot)

    rejected =
      for {{:rejected, slot, message}, line} <- notes,
          do: error(message, line, slot && slot_name(slot))

    base = %{slots: slots, output: output, source: source, gen: gen, errors: rejected}

    case result do
      {:ok, value, binding, env} ->
        {:reply, reply(Map.put(base, :value, value)), %{st | binding: binding, env: env}}

      {:error, errors} ->
        {:reply, reply(%{base | errors: rejected ++ List.wrap(errors)}), st}
    end
  end

  @impl true
  def handle_info(_msg, st), do: {:noreply, st}

  defp notes(ref) do
    receive do
      {^ref, result, line} -> [{result, line} | notes(ref)]
    after
      0 -> []
    end
  end

  defp run(code, source, line, st) do
    {result, diagnostics} =
      Code.with_diagnostics(fn ->
        try do
          opts = [file: source, line: line + 1, columns: true]
          quoted = code |> Code.string_to_quoted!(opts) |> mark_lines(code, opts)
          env = %{st.env | file: source, line: line + 1}
          {value, binding, env} = Code.eval_quoted_with_env(quoted, st.binding, env)
          {:ok, inspect(value), binding, env}
        catch
          kind, reason -> {:error, kind, reason, __STACKTRACE__}
        end
      end)

    case result do
      {:error, kind, reason, stack} ->
        {:error, describe(kind, reason, stack, diagnostics, source)}

      ok ->
        ok
    end
  end

  # Records the line each top-level statement starts on before running it.
  # Literals carry no line, so the lines come from a second parse that wraps
  # each literal with its position; macros could not take the wrapped form.
  defp mark_lines(quoted, code, opts) do
    wrap = fn literal, meta -> {:ok, {:__block__, meta, [literal]}} end
    located = Code.string_to_quoted!(code, [literal_encoder: wrap] ++ opts)

    {exprs, located} =
      case {quoted, located} do
        {{:__block__, _, exprs}, {:__block__, _, located}} -> {exprs, located}
        _ -> {[quoted], [located]}
      end

    marked =
      for {expr, at} <- Enum.zip(exprs, located),
          do: [quote(do: Ebb.Eval.at(unquote(first_line(at)))), expr]

    {:__block__, [], Enum.concat(marked)}
  end

  # A pipeline's own line is its last `|>`, so look for the smallest.
  defp first_line(expr) do
    {_, line} =
      Macro.prewalk(expr, nil, fn
        {_, meta, _} = node, first when is_list(meta) -> {node, min(first, meta[:line] || first)}
        node, first -> {node, first}
      end)

    line
  end

  # The one shape of reply, shared with Plink's `--listen` (its docs/listen.md).
  # Lines are 1-based up to here, and 0-based in `errors`.
  defp reply(result) do
    errors = result.errors

    %{
      ok: errors == [],
      slots: result[:slots] || [],
      value: if(errors == [], do: cut(result.value, @max_value)),
      output: cut(result[:output] || "", @max_output),
      gen: result.gen,
      error: if(errors != [], do: Enum.map_join(errors, "\n", &with_position(&1, result.source))),
      errors: Enum.map(errors, &%{&1 | line: &1.line && &1.line - 1})
    }
  end

  defp with_position(%{line: nil, message: message}, _source), do: message
  defp with_position(%{line: line, message: message}, source), do: "#{source}:#{line}: #{message}"

  # Counts code points, as Plink does.
  defp cut(text, max) do
    case text |> String.codepoints() |> Enum.split(max) do
      {_, []} -> text
      {kept, _} -> Enum.join(kept) <> "…"
    end
  end

  defp error(message, line \\ nil, slot \\ nil), do: %{slot: slot, line: line, message: message}

  # The compiler puts the real messages in its diagnostics and raises a vague one.
  defp describe(:error, %CompileError{} = e, _stack, diagnostics, _source) do
    case for(%{severity: :error} = d <- diagnostics, do: d) do
      [] -> error(e.description, e.line)
      errors -> Enum.map(errors, &error(&1.message, line_of(&1.position)))
    end
  end

  defp describe(:error, %mod{} = e, _stack, _diagnostics, _source)
       when mod in [SyntaxError, TokenMissingError, MismatchedDelimiterError],
       do: error(e.description, e.line)

  defp describe(kind, reason, stack, _diagnostics, source) do
    line =
      Enum.find_value(stack, fn {_, _, _, info} ->
        if to_string(info[:file]) == source, do: info[:line]
      end)

    message =
      if kind == :error,
        do: Exception.message(Exception.normalize(:error, reason, stack)),
        else: "#{kind}: #{inspect(reason)}"

    error(message, line)
  end

  defp line_of({line, _column}), do: line_of(line)
  defp line_of(line) when is_integer(line) and line > 0, do: line
  defp line_of(_), do: nil

  defp slot_name(slot) when is_atom(slot), do: Atom.to_string(slot)
  defp slot_name(slot), do: inspect(slot)
end

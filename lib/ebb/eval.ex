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

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "See `Ebb.Live.eval_source/4`."
  def eval(code, source, line, gen) do
    GenServer.call(__MODULE__, {:eval, code, source, line, gen}, :infinity)
  catch
    :exit, {:noproc, _} -> failure("Ebb.Eval is not running", [], gen)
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
  # Called by Ebb.Live for each pattern played, in the process that plays it.
  def note(result) do
    if notes = Process.get(__MODULE__), do: Process.put(__MODULE__, [result | notes])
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
    {pid, ref} = spawn_monitor(fn -> exit({:ebb_eval, run(code, source, line, gen, st)}) end)

    receive do
      {:DOWN, ^ref, _, _, {:ebb_eval, {reply, binding, env}}} ->
        {:reply, reply, %{st | binding: binding, env: env}}

      {:DOWN, ^ref, _, _, reason} ->
        {:reply, failure("#{source}: exited: #{inspect(reason)}", [], gen), st}
    after
      st.timeout ->
        Process.exit(pid, :kill)
        Process.demonitor(ref, [:flush])
        {:reply, failure("#{source}: still running after #{st.timeout} ms; stopped", [], gen), st}
    end
  end

  @impl true
  def handle_info(_msg, st), do: {:noreply, st}

  defp run(code, source, line, gen, st) do
    Process.put(__MODULE__, [])

    {result, diagnostics} =
      Code.with_diagnostics(fn ->
        try do
          quoted = Code.string_to_quoted!(code, file: source, line: line + 1, columns: true)
          env = %{st.env | file: source, line: line + 1}
          {value, binding, env} = Code.eval_quoted_with_env(quoted, st.binding, env)
          {:ok, inspect(value), binding, env}
        catch
          kind, reason -> {:error, kind, reason, __STACKTRACE__}
        end
      end)

    {bad, good} = Process.get(__MODULE__) |> Enum.reverse() |> Enum.split_with(&is_binary/1)
    slots = for({:slot, slot} <- good, do: slot_name(slot)) |> Enum.uniq()

    case result do
      {:ok, value, binding, env} when bad == [] ->
        {%{ok: true, slots: slots, value: value, gen: gen}, binding, env}

      {:ok, _value, binding, env} ->
        {failure(Enum.join(bad, "\n"), slots, gen), binding, env}

      {:error, kind, reason, stack} ->
        message = Enum.join(bad ++ [describe(kind, reason, stack, diagnostics, source)], "\n")
        {failure(message, slots, gen), st.binding, st.env}
    end
  end

  defp failure(message, slots, gen), do: %{ok: false, error: message, slots: slots, gen: gen}

  # The compiler puts the real message in its diagnostics and raises a vague one.
  defp describe(:error, %CompileError{} = e, _stack, diagnostics, source) do
    case for(%{severity: :error} = d <- diagnostics, do: d) do
      [] -> Exception.message(e)
      errors -> Enum.map_join(errors, "\n", &"#{source}:#{line_of(&1.position)}: #{&1.message}")
    end
  end

  # These messages already name the file and line.
  defp describe(:error, %mod{} = e, _stack, _diagnostics, _source)
       when mod in [SyntaxError, TokenMissingError, MismatchedDelimiterError],
       do: Exception.message(e)

  defp describe(kind, reason, stack, _diagnostics, source) do
    line =
      Enum.find_value(stack, fn {_, _, _, info} ->
        if to_string(info[:file]) == source, do: info[:line]
      end)

    message =
      if kind == :error,
        do: Exception.message(Exception.normalize(:error, reason, stack)),
        else: "#{kind}: #{inspect(reason)}"

    "#{source}:#{if line, do: "#{line}:"} #{message}"
  end

  defp line_of({line, _column}), do: line
  defp line_of(line), do: line

  defp slot_name(slot) when is_atom(slot), do: Atom.to_string(slot)
  defp slot_name(slot), do: inspect(slot)
end

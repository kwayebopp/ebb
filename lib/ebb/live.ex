# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Live do
  @moduledoc """
  The live-coding commands, made for typing in `iex -S mix`.

      d1 s("bd*2 [~ sd]")                  # play in slot d1
      d2 "hh*8"                            # bare strings play as sounds
      d1 |> play(s("bd sd"))               # pipe style
      d3 do                                # one layer per line, stacked
        s("bd*4")
        s("~ cp") |> every(4, :rev)
      end
      d2 silence()                         # or: stop :d2
      hush()                               # stop everything
      setcps 0.6                           # cycles per second (or: cps 0.6)
      once s("cp*4")                       # play one cycle, right now
      setbpm 120                           # 120 bpm at 4 beats per cycle
      solo :d1                             # only d1; `solo []` to clear

  `d1` .. `d16` are macros (imported by `use Ebb`). Any atom works as
  a slot name with `p/2`: `p :drums, s("bd sd")`.
  """

  alias Ebb.Clock

  for i <- 1..16 do
    name = :"d#{i}"

    @doc "Slot `#{name}`: `#{name} pattern`, `#{name} do ... end`, or bare `#{name}` for the slot name."
    defmacro unquote(name)(), do: unquote(name)

    defmacro unquote(name)(arg), do: Ebb.Live.__slot__(unquote(name), arg, __CALLER__)
  end

  @doc false
  def __slot__(slot, [do: block], caller) do
    layers =
      case block do
        {:__block__, _, exprs} -> exprs
        expr -> [expr]
      end

    __slot__(slot, quote(do: Ebb.Pattern.stack(unquote(layers))), caller)
  end

  def __slot__(slot, arg, caller) do
    where = {caller.file, caller.line}
    quote do: Ebb.Live.__play__(unquote(slot), unquote(arg), unquote(where))
  end

  @doc """
  Plays `pat` in `slot`. On a parse or query error it prints one line to
  stderr and returns `:error`; the old pattern keeps playing.
  """
  def play(slot, pat), do: __play__(slot, pat, nil)

  @doc false
  # `where` is the `{file, line}` of the call, for Ebb.Eval's errors.
  def __play__(slot, pat, where) do
    case Clock.play(slot, pat) do
      :ok ->
        Ebb.Eval.note({:slot, slot}, where)

      {:error, msg} ->
        Ebb.Eval.note({:rejected, slot, "#{inspect(slot)} not changed: #{msg}"}, where)
        IO.puts(:stderr, "ebb: #{inspect(slot)} not changed: #{msg}")
        :error
    end
  catch
    :exit, {:noproc, _} -> no_clock()
  end

  @doc "Plays `pat` in a slot with any name."
  def p(slot, pat), do: play(slot, pat)

  @doc "Silences one slot."
  def stop(slot), do: Clock.stop(slot)
  @doc "Silences everything."
  def hush, do: Clock.hush()
  @doc "Brings back what the last `hush` stopped."
  def unhush, do: Clock.unhush()
  @doc "Sets cycles per second."
  def setcps(cps), do: Clock.setcps(cps)
  @doc "Short for `setcps/1`."
  def cps(cps), do: Clock.setcps(cps)
  @doc "The current cycles per second."
  def cps, do: Clock.cps()

  @doc "Plays the first cycle of `pat` once, starting now. `once s(\"bd*4\")`."
  def once(pat) do
    case Clock.once(pat) do
      :ok ->
        :ok

      {:error, msg} ->
        Ebb.Eval.note({:rejected, nil, "once: #{msg}"})
        IO.puts(:stderr, "ebb: once: #{msg}")
        :error
    end
  catch
    :exit, {:noproc, _} -> no_clock()
  end

  @doc "Sets the tempo in beats per minute, with `bpc` beats per cycle (default 4)."
  def setbpm(bpm, bpc \\ 4), do: Clock.setcps(bpm / 60 / bpc)
  @doc "Plays only the given slot(s); `solo []` plays all again."
  def solo(slots), do: Clock.solo(slots)
  def unsolo, do: Clock.solo([])
  @doc "Mutes a slot (`mute :d1`), or every playing slot (`mute :all`); it keeps its pattern."
  def mute(slot), do: Clock.mute(slot)
  @doc "Unmutes a slot, or `:all`."
  def unmute(slot), do: Clock.unmute(slot)

  @doc """
  Changes a slot's mixer strip, and returns it. Only the keys given change.

      mix :d1, level: 0.8, filter: -0.4
      mix :d1, reverb: 0.3, delay: 0.2
      mix :d1                 # just returns it
      mix :d1, reset: true    # back to the defaults

  The strip belongs to the slot, not to its pattern: it can be set before the
  slot plays, and stays through new patterns, `mute`, `solo` and `hush`. Numbers
  out of range are clamped. `Ebb.Strip` lists the keys and what they do.
  """
  def mix(slot, changes \\ []) do
    case Clock.mix(slot, changes) do
      {:ok, strip} -> strip
      {:error, msg} -> raise ArgumentError, "mix: " <> msg
    end
  end

  @doc "The current cycle position."
  def now, do: Clock.cycle()

  @doc """
  Evaluates `code` for an editor, as if typed at the prompt. Never raises.

  `source` names the code in error messages, `line` is the 0-based line of
  that source the code starts on, and `gen` is the editor's own number for
  this evaluation, returned as given. With a `gen`, the words of the code's
  strings can be highlighted as they sound (see docs/protocol.md).

      eval_source(~S|d1 s("bd sn")|, "dilla.exs", 6, 3)
      #=> %{ok: true, slots: ["d1"], value: ":ok", output: "", gen: 3,
      #=>   error: nil, errors: []}
      eval_source(~S|d1 "bd ["|, "dilla.exs", 6, 4)
      #=> %{ok: false, slots: [], value: nil, output: "", gen: 4,
      #=>   error: "dilla.exs:7: :d1 not changed: ...",
      #=>   errors: [%{slot: "d1", line: 6, message: ":d1 not changed: ..."}]}

  `slots` lists the slots the code played, also when a later line failed,
  and `output` is what it printed. `line` in `errors` is 0-based, or nil when
  unknown; for `p` and `once` it is where the statement starts.
  Code still running after 10 s is stopped. Patterns that fail on a later
  cycle are reported as pattern server events (see docs/protocol.md).
  """
  def eval_source(code, source \\ "editor", line \\ 0, gen \\ nil),
    do: Ebb.Eval.eval(code, source, line, gen)

  defp no_clock do
    Ebb.Eval.note({:rejected, nil, "the clock is not running"})

    IO.puts(
      :stderr,
      "ebb: the clock is not running (start it with Ebb.Clock.start_link/1)"
    )

    {:error, :no_clock}
  end
end

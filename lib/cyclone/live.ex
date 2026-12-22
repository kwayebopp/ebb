defmodule Cyclone.Live do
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

  `d1` .. `d16` are macros (imported by `use Cyclone`). Any atom works as
  a slot name with `p/2`: `p :drums, s("bd sd")`.
  """

  alias Cyclone.Clock

  for i <- 1..16 do
    name = :"d#{i}"

    @doc "Slot `#{name}`: `#{name} pattern`, `#{name} do ... end`, or bare `#{name}` for the slot name."
    defmacro unquote(name)(), do: unquote(name)

    defmacro unquote(name)(arg), do: Cyclone.Live.__slot__(unquote(name), arg)
  end

  @doc false
  def __slot__(slot, do: block) do
    layers =
      case block do
        {:__block__, _, exprs} -> exprs
        expr -> [expr]
      end

    quote do: Cyclone.Live.play(unquote(slot), Cyclone.Pattern.stack(unquote(layers)))
  end

  def __slot__(slot, arg), do: quote(do: Cyclone.Live.play(unquote(slot), unquote(arg)))

  @doc """
  Plays `pat` in `slot`. On a parse or query error it prints one line to
  stderr and returns `:error`; the old pattern keeps playing.
  """
  def play(slot, pat) do
    case Clock.play(slot, pat) do
      :ok ->
        :ok

      {:error, msg} ->
        IO.puts(:stderr, "cyclone: #{inspect(slot)} not changed: #{msg}")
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
        IO.puts(:stderr, "cyclone: once: #{msg}")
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
  @doc "The current cycle position."
  def now, do: Clock.cycle()

  defp no_clock do
    IO.puts(
      :stderr,
      "cyclone: the clock is not running (start it with Cyclone.Clock.start_link/1)"
    )

    {:error, :no_clock}
  end
end

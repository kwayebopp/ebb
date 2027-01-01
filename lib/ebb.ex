# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb do
  @moduledoc """
  Ebb: TidalCycles-style patterns for Elixir, after Strudel.

  `use Ebb` imports the whole live-coding vocabulary: pattern
  functions (`Ebb.Pattern`), controls (`Ebb.Controls`), the
  slots and tempo commands (`Ebb.Live`) and the `~m` sigil
  (`Ebb.Sigils`). The project's `.iex.exs` does this for you.

      use Ebb
      d1 s("bd*2 [~ sd]") |> every(3, fast: 2)
  """

  defmacro __using__(_opts) do
    quote do
      import Kernel, except: [struct: 2]
      import Ebb.Pattern
      import Ebb.Extras
      import Ebb.Signals
      import Ebb.Structure
      import Ebb.Tonal
      import Ebb.Sampling
      import Ebb.Controls
      import Ebb.Live
      import Ebb.Sigils
      alias Ebb.{Pattern, Mini, Clock, Fraction, TimeSpan, Hap, OSC}
      :ok
    end
  end

  @doc """
  Sends an event of your own to every client of the pattern server, such as
  an editor. Use it in code that extends Ebb.

      Ebb.emit(%{event: "scene", name: "verse", bars: 8})

  `event` is a map that JSON can hold, with the event's name under `event`.
  Clients that are signed in get it as one line of JSON, as it is. Pick a name
  that Ebb doesn't use itself (see docs/protocol.md), and leave out `id`, which
  marks a reply. Returns `:ok`, whether or not anyone is connected; raises if
  the map can't be sent.
  """
  def emit(event) when is_map(event) do
    # as plain data, so that what can't be sent fails here and not in the server
    event = event |> JSON.encode!() |> JSON.decode!()

    unless is_binary(event["event"]),
      do: raise(ArgumentError, "an event needs a name, such as %{event: \"scene\"}")

    Ebb.Server.publish(event)
  end
end

# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Slots do
  @moduledoc """
  Keeps what the clock is playing outside the clock process, so a clock
  restart picks up where it left off: the slots, their history, solo, the
  mixer strips, the hushed slots `unhush` can bring back, and the tempo and
  phase.

  `Ebb.Clock` writes here after every change and reads it back when it
  starts. It is a plain `Agent`; nothing else should write to it.
  """

  use Agent

  def start_link(opts \\ []) do
    Agent.start_link(fn -> nil end, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "The last saved clock state, or `nil` (also when the store isn't running)."
  def load(store \\ __MODULE__) do
    if GenServer.whereis(store), do: Agent.get(store, & &1)
  catch
    :exit, _ -> nil
  end

  @doc "Saves the clock state. Never blocks and never fails."
  def save(store \\ __MODULE__, saved), do: Agent.cast(store, fn _ -> saved end)
end

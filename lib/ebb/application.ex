# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    core =
      if Application.get_env(:ebb, :start_clock, true) do
        # rest_for_one: if the store dies the clock restarts with it, and if
        # the clock dies alone it restarts and reads its slots back from the
        # store. SuperDirt is :temporary, so it never takes the others down.
        [
          %{
            id: Ebb.Core,
            type: :supervisor,
            start:
              {Supervisor, :start_link,
               [
                 [Ebb.SuperDirt, Ebb.Slots, Ebb.Clock] ++ listener(),
                 [strategy: :rest_for_one, name: Ebb.Core]
               ]}
          }
        ] ++ server() ++ [Ebb.Eval]
      else
        []
      end

    # The event registry and the pattern server sit beside the core, so a
    # clock restart never drops a connected client.
    children = [{Registry, keys: :duplicate, name: Ebb.Events} | core]
    Supervisor.start_link(children, strategy: :one_for_one, name: Ebb.Supervisor)
  end

  defp server,
    do: if(Application.get_env(:ebb, :server_listen, true), do: [Ebb.Server], else: [])

  defp listener,
    do: if(Application.get_env(:ebb, :ctrl_listen, true), do: [Ebb.Listener], else: [])
end

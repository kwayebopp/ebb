defmodule Cyclone.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      if Application.get_env(:cyclone, :start_clock, true),
        do: [Cyclone.SuperDirt, Cyclone.Clock],
        else: []

    Supervisor.start_link(children, strategy: :one_for_one, name: Cyclone.Supervisor)
  end
end

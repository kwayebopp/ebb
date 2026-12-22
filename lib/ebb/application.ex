defmodule Ebb.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      if Application.get_env(:ebb, :start_clock, true),
        do: [Ebb.SuperDirt, Ebb.Clock],
        else: []

    Supervisor.start_link(children, strategy: :one_for_one, name: Ebb.Supervisor)
  end
end

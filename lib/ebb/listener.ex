# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal> (Sound.Tidal.Stream.Listen), (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Listener do
  @moduledoc """
  Listens for Tidal's OSC control messages (`Sound.Tidal.Stream.Listen`)
  on UDP, by default `127.0.0.1:6010`, Tidal's own port. Anything that
  drives Tidal this way (TouchOSC, Open Stage Control, Max, Pd) can drive
  Ebb.

  | Message | Does |
  |---|---|
  | `/ctrl key value` | sets an external control; read it with `cf("key")`, `ci`, `cs`, `cp` |
  | `/mute id`, `/unmute id` | mutes or unmutes a slot (it keeps its pattern) |
  | `/solo id`, `/unsolo id` | adds or removes a soloed slot |
  | `/muteAll`, `/unmuteAll`, `/unsoloAll` | for every slot |
  | `/silence id` | stops a slot |
  | `/hush` | stops everything |
  | `/setcps x`, `/setbpm x` | sets the tempo (bpm counts 4 beats per cycle) |
  | `/setCycle x`, `/resetCycles`, `/forceResetCycles` | jumps the cycle count |
  | `/nudgeAll seconds` | shifts every event in time |

  Slot ids follow Tidal: `1` or `"1"` is `d1`; `"d3"` is `d3`; another name
  matches a slot played with `p(name, ...)`. A string `/ctrl` value is read
  as mini-notation, so `/ctrl beat "bd*2 sd"` with `s(cp("beat"))` swaps a
  rhythm from a controller.

  These messages control playback only; they never run code. Keep
  `ctrl_host` on `127.0.0.1` unless you trust your network.
  """

  use GenServer
  require Logger
  alias Ebb.{Clock, Mini, OSC, Pattern}

  # Literal atoms, so they exist whenever this module is loaded.
  @dslots Map.new(1..16, &{"d#{&1}", :"d#{&1}"})

  def start_link(opts \\ []),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  @doc "The UDP port the listener is bound to."
  def port(server \\ __MODULE__), do: GenServer.call(server, :port)

  @impl true
  def init(opts) do
    get = fn key, default -> Keyword.get(opts, key, Application.get_env(:ebb, key, default)) end
    {:ok, ip} = get.(:ctrl_host, "127.0.0.1") |> to_charlist() |> :inet.parse_address()
    port = get.(:ctrl_port, 6010)

    case :gen_udp.open(port, [:binary, active: true, ip: ip]) do
      {:ok, socket} ->
        {:ok, %{socket: socket, clock: get.(:clock, Clock)}}

      {:error, reason} ->
        Logger.warning(
          "ebb: OSC control port #{port} unavailable (#{inspect(reason)}); is Tidal running? Not listening."
        )

        :ignore
    end
  end

  @impl true
  def handle_call(:port, _from, st), do: {:reply, :inet.port(st.socket) |> elem(1), st}

  @impl true
  def handle_info({:udp, _sock, _ip, _port, packet}, st) do
    case decode(packet) do
      {:ok, msgs} -> Enum.each(msgs, &act(&1, st.clock))
      :error -> Logger.warning("ebb: ignored a malformed OSC packet (#{byte_size(packet)} bytes)")
    end

    {:noreply, st}
  end

  def handle_info(_msg, st), do: {:noreply, st}

  defp decode(packet) do
    {:ok, packet |> OSC.decode() |> messages()}
  rescue
    _ -> :error
  catch
    _, _ -> :error
  end

  defp messages({:message, _, _} = m), do: [m]
  defp messages({:bundle, _, els}), do: Enum.flat_map(els, &messages/1)

  @doc false
  # One message; public so tests can drive it without UDP.
  def act({:message, "/ctrl", [k, v]}, clock) when is_binary(k) or is_integer(k),
    do: Clock.set_control(clock, to_string(k), control_value(v))

  def act({:message, "/mute", [k]}, clock), do: with_slot(k, clock, &Clock.mute(clock, &1))
  def act({:message, "/unmute", [k]}, clock), do: with_slot(k, clock, &Clock.unmute(clock, &1))
  def act({:message, "/solo", [k]}, clock), do: with_slot(k, clock, &Clock.solo_add(clock, &1))
  def act({:message, "/unsolo", [k]}, clock), do: with_slot(k, clock, &Clock.unsolo(clock, &1))
  def act({:message, "/silence", [k]}, clock), do: with_slot(k, clock, &Clock.stop(clock, &1))
  def act({:message, "/muteAll", []}, clock), do: Clock.mute(clock, :all)
  def act({:message, "/unmuteAll", []}, clock), do: Clock.unmute(clock, :all)
  def act({:message, "/unsoloAll", []}, clock), do: Clock.solo(clock, [])
  def act({:message, "/hush", []}, clock), do: Clock.hush(clock)

  def act({:message, "/setcps", [x]}, clock) when is_number(x) and x > 0,
    do: Clock.setcps(clock, x)

  def act({:message, "/setbpm", [x]}, clock) when is_number(x) and x > 0,
    do: Clock.setcps(clock, x / 60 / 4)

  def act({:message, "/setCycle", [x]}, clock) when is_number(x), do: Clock.set_cycle(clock, x)
  def act({:message, "/resetCycles", _}, clock), do: Clock.set_cycle(clock, 0)
  def act({:message, "/forceResetCycles", _}, clock), do: Clock.set_cycle(clock, 0)
  def act({:message, "/nudgeAll", [x]}, clock) when is_number(x), do: Clock.nudge(clock, x)

  def act({:message, address, args}, _clock),
    do: Logger.warning("ebb: unhandled OSC #{address} #{inspect(args, limit: 5)}")

  # A string is mini-notation, so a controller can send whole rhythms.
  defp control_value(v) when is_binary(v) do
    case Mini.parse(v) do
      {:ok, pat} -> pat
      {:error, _} -> Pattern.pure(v)
    end
  end

  defp control_value(v), do: v

  defp with_slot(k, clock, fun) do
    case slot_for(k, clock) do
      nil -> Logger.warning("ebb: OSC names no known slot: #{inspect(k)}")
      slot -> fun.(slot)
    end
  end

  # Never makes atoms from the network: d1..d16 exist already, and any
  # other name must match a slot that is playing.
  @doc false
  def slot_for(k, clock) do
    name = to_string(k)
    name = if name =~ ~r/^\d+$/, do: "d" <> name, else: name

    if Map.has_key?(@dslots, name) do
      @dslots[name]
    else
      clock |> Clock.slots() |> Map.keys() |> Enum.find(&(to_string(&1) == name))
    end
  end
end

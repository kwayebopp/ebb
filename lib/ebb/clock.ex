# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Clock do
  @moduledoc """
  The scheduler. A GenServer that ticks every `tick` seconds, queries the
  playing patterns for the haps that start in the next stretch of cycles,
  and sends each one to SuperDirt as a timestamped OSC bundle
  (`/dirt/play`, UDP port 57120 by default).

  Timestamps are the hap's onset in wall-clock time plus `latency`, so
  SuperDirt plays them on time despite jitter in the ticks.

  Options for `start_link/1` (defaults come from the `:ebb` app env):

    * `:name` - registered name, default `Ebb.Clock`
    * `:cps` - cycles per second, default 0.5
    * `:host`, `:port` - OSC target, default `"127.0.0.1"` and 57120
    * `:latency` - seconds added to every timestamp, default 0.2
    * `:tick` - seconds between ticks, default 0.05

  Each slot remembers the patterns it played before (up to 8). If a
  pattern raises while playing, say on a later cycle, the clock logs the
  error and goes back to that slot's previous pattern, for the same span,
  so only the broken slot changes and it keeps sounding. With no earlier
  pattern left, the slot stops.
  """

  use GenServer
  require Logger

  alias Ebb.Fraction, as: F
  alias Ebb.{Hap, OSC, Pattern, State, TimeSpan}

  @history 8

  # ---------------------------------------------------------------------
  # API

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Plays `pat` in `slot`, replacing what was there. The pattern is checked
  first: on error the old pattern keeps playing and `{:error, message}`
  is returned.
  """
  def play(server \\ __MODULE__, slot, pat) do
    checked =
      guarded(fn ->
        pat = Pattern.reify(pat)
        Pattern.query_arc(pat, 0, 1)
        pat
      end)

    with {:ok, pat} <- checked, do: GenServer.call(server, {:play, slot, pat})
  end

  @doc "Plays cycle 0 of `pat` once, starting now (plus latency)."
  def once(server \\ __MODULE__, pat) do
    checked =
      guarded(fn ->
        haps = pat |> Pattern.reify() |> Pattern.query_arc(0, 1) |> Enum.filter(&Hap.has_onset?/1)
        # encode here too, so a value OSC can't carry is reported to the caller
        Enum.each(haps, &OSC.message("/dirt/play", dirt_args(&1.value, 1.0, 0.0, 1.0)))
        haps
      end)

    with {:ok, haps} <- checked, do: GenServer.cast(server, {:once, haps})
  end

  # Runs `fun`, turning any raise, throw or exit into `{:error, message}`.
  # Only pattern code runs inside: calls to the clock itself stay outside,
  # so a missing clock still exits with `:noproc` for `Ebb.Live`.
  @doc false
  def guarded(fun) do
    {:ok, fun.()}
  rescue
    e -> {:error, Exception.message(e)}
  catch
    kind, reason -> {:error, Exception.format_banner(kind, reason)}
  end

  @doc "Stops one slot."
  def stop(server \\ __MODULE__, slot), do: GenServer.call(server, {:stop, slot})
  @doc "Stops all slots."
  def hush(server \\ __MODULE__), do: GenServer.call(server, :hush)
  @doc "Sets cycles per second."
  def setcps(server \\ __MODULE__, cps) when is_number(cps) and cps > 0,
    do: GenServer.call(server, {:setcps, cps / 1})

  def cps(server \\ __MODULE__), do: GenServer.call(server, :cps)
  @doc "The current cycle position (a float)."
  def cycle(server \\ __MODULE__), do: GenServer.call(server, :cycle)
  @doc "Plays only the given slots (pass `[]` to clear)."
  def solo(server \\ __MODULE__, slots), do: GenServer.call(server, {:solo, List.wrap(slots)})
  def slots(server \\ __MODULE__), do: GenServer.call(server, :slots)

  # ---------------------------------------------------------------------
  # Server

  @impl true
  def init(opts) do
    env = Application.get_all_env(:ebb)
    get = fn key, default -> Keyword.get(opts, key, Keyword.get(env, key, default)) end

    host = get.(:host, "127.0.0.1")
    {:ok, addr} = host |> to_charlist() |> :inet.getaddr(:inet)
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])

    tick_us = round(get.(:tick, 0.05) * 1_000_000)
    now = now_us()

    state = %{
      socket: socket,
      addr: addr,
      port: get.(:port, 57120),
      cps: get.(:cps, 0.5) / 1,
      latency_us: round(get.(:latency, 0.2) * 1_000_000),
      tick_us: tick_us,
      slots: %{},
      history: %{},
      warned: MapSet.new(),
      solo: [],
      ref_cycle: 0.0,
      ref_time: now,
      cursor: F.zero(),
      start_mono: System.monotonic_time(:microsecond),
      ticks: 0
    }

    send(self(), :tick)
    {:ok, state}
  end

  @impl true
  def handle_call({:play, slot, pat}, _from, st) do
    history =
      case st.slots do
        %{^slot => old} -> Enum.take([old | Map.get(st.history, slot, [])], @history)
        _ -> Map.get(st.history, slot, [])
      end

    {:reply, :ok,
     %{
       st
       | slots: Map.put(st.slots, slot, pat),
         history: Map.put(st.history, slot, history),
         warned: forget_warnings(st.warned, slot)
     }}
  end

  def handle_call({:stop, slot}, _from, st) do
    {:reply, :ok,
     %{
       st
       | slots: Map.delete(st.slots, slot),
         history: Map.delete(st.history, slot),
         warned: forget_warnings(st.warned, slot)
     }}
  end

  def handle_call(:hush, _from, st),
    do: {:reply, :ok, %{st | slots: %{}, history: %{}, warned: MapSet.new(), solo: []}}

  def handle_call(:cps, _from, st), do: {:reply, st.cps, st}
  def handle_call(:cycle, _from, st), do: {:reply, cycle_at(st, now_us()), st}
  def handle_call({:solo, slots}, _from, st), do: {:reply, :ok, %{st | solo: slots}}
  def handle_call(:slots, _from, st), do: {:reply, st.slots, st}

  def handle_call({:setcps, cps}, _from, st) do
    now = now_us()
    {:reply, :ok, %{st | ref_cycle: cycle_at(st, now), ref_time: now, cps: cps}}
  end

  @impl true
  def handle_cast({:once, haps}, st) do
    start = now_us()

    packets =
      guarded(fn ->
        Enum.map(haps, fn hap ->
          onset = F.to_float(hap.whole.begin)
          packet_at(hap, onset, start + round(onset / st.cps * 1_000_000) + st.latency_us, st)
        end)
      end)

    case packets do
      {:ok, packets} -> Enum.each(packets, &:gen_udp.send(st.socket, st.addr, st.port, &1))
      {:error, msg} -> Logger.error("ebb: once failed: #{msg}")
    end

    {:noreply, st}
  end

  @impl true
  def handle_info(:tick, st) do
    st = tick(st)
    ticks = st.ticks + 1
    mono = System.monotonic_time(:microsecond)
    next = st.start_mono + ticks * st.tick_us

    # More than a tick late (after a stall): treat this tick as the first
    # of a new schedule instead of firing the missed ones back to back.
    st =
      if next < mono - st.tick_us,
        do: %{st | start_mono: mono, ticks: 1},
        else: %{st | ticks: ticks}

    delay_ms = max(0, div(st.start_mono + st.ticks * st.tick_us - mono, 1000))
    Process.send_after(self(), :tick, delay_ms)
    {:noreply, st}
  end

  # Anything else (a stray send, a late reply) is logged, never fatal.
  def handle_info(msg, st) do
    Logger.warning("ebb: clock ignored an unexpected message: #{inspect(msg, limit: 5)}")
    {:noreply, st}
  end

  defp tick(st) do
    now = now_us()
    st = skip_missed(st, now)
    to = to_frac(cycle_at(st, now + st.tick_us))

    if F.gt?(to, st.cursor) do
      span = TimeSpan.new(st.cursor, to)
      st = Enum.reduce(active(st), st, fn {slot, pat}, st -> play_slot(slot, pat, span, st) end)
      %{st | cursor: to}
    else
      st
    end
  end

  # After a stall (laptop sleep, a heavy pattern, a long GC pause) the
  # cursor lags behind now. Events in the gap could only arrive late, all
  # at once, so jump the cursor to now and drop them.
  defp skip_missed(st, now) do
    lag_us = now - round(time_at(st, F.to_float(st.cursor)))

    if lag_us > max(st.latency_us, 2 * st.tick_us) do
      Logger.warning(
        "ebb: clock fell behind by #{:erlang.float_to_binary(lag_us / 1_000_000, decimals: 1)} s; skipped the missed events"
      )

      %{st | cursor: to_frac(cycle_at(st, now))}
    else
      st
    end
  end

  defp active(%{solo: [], slots: slots}), do: Map.to_list(slots)
  defp active(%{solo: solo, slots: slots}), do: Enum.filter(slots, fn {k, _} -> k in solo end)

  # Builds every packet before sending any, so a failure part-way through
  # a span sends nothing and the fallback pattern can take the whole span.
  defp play_slot(slot, pat, span, st) do
    case packets(pat, span, st) do
      {:ok, packets, keys} ->
        Enum.each(packets, &:gen_udp.send(st.socket, st.addr, st.port, &1))
        warn_unknown(slot, keys, st)

      {:error, msg} ->
        case Map.get(st.history, slot, []) do
          [prev | older] ->
            Logger.error("ebb: #{inspect(slot)} failed: #{msg}; back to its previous pattern")

            st = %{
              st
              | slots: Map.put(st.slots, slot, prev),
                history: Map.put(st.history, slot, older)
            }

            play_slot(slot, prev, span, st)

          [] ->
            Logger.error("ebb: #{inspect(slot)} stopped: #{msg}")
            %{st | slots: Map.delete(st.slots, slot), history: Map.delete(st.history, slot)}
        end
    end
  end

  defp packets(pat, span, st) do
    haps =
      pat
      |> Pattern.query(State.new(span, %{cps: st.cps}))
      |> Enum.filter(&Hap.has_onset?/1)

    keys = for %Hap{value: %{} = v} <- haps, k <- Map.keys(v), uniq: true, do: k
    {:ok, Enum.map(haps, &hap_packet(&1, st)), keys}
  rescue
    e -> {:error, Exception.message(e)}
  catch
    kind, reason -> {:error, Exception.format_banner(kind, reason)}
  end

  # A typo such as `gian` would otherwise be ignored by SuperDirt without a
  # word. Warn once per slot and name, only when a known control is close.
  defp warn_unknown(slot, keys, st) do
    Enum.reduce(keys, st, fn key, st ->
      if MapSet.member?(st.warned, {slot, key}) do
        st
      else
        if guess = Ebb.Controls.did_you_mean(key) do
          Logger.warning(
            "ebb: #{inspect(slot)} warning: unknown control #{inspect(key)} (did you mean #{inspect(guess)}?)"
          )
        end

        %{st | warned: MapSet.put(st.warned, {slot, key})}
      end
    end)
  end

  defp forget_warnings(warned, slot),
    do: MapSet.reject(warned, fn {s, _} -> s == slot end)

  defp hap_packet(hap, st) do
    onset = F.to_float(hap.whole.begin)
    packet_at(hap, onset, round(time_at(st, onset)) + st.latency_us, st)
  end

  defp packet_at(hap, onset, time, st) do
    delta = F.to_float(Hap.duration(hap)) / st.cps
    msg = OSC.message("/dirt/play", dirt_args(hap.value, st.cps, onset, delta))
    OSC.bundle(time, [msg])
  end

  @doc false
  def dirt_args(value, cps, cycle, delta) do
    params = Ebb.Controls.sound_value(value)

    base = [{"cps", cps}, {"cycle", cycle / 1}, {"delta", delta / 1}]

    extra =
      params
      |> Enum.reject(fn {_, v} -> is_nil(v) end)
      |> Enum.map(fn {k, v} -> {to_string(k), osc_value(v)} end)
      |> Enum.sort()

    Enum.flat_map(base ++ extra, fn {k, v} -> [k, v] end)
  end

  defp osc_value(v) when is_integer(v) or is_float(v) or is_binary(v), do: v
  defp osc_value(%F{} = f), do: F.to_float(f)
  defp osc_value(v) when is_atom(v), do: Atom.to_string(v)
  defp osc_value(v), do: inspect(v)

  defp now_us, do: System.monotonic_time(:microsecond) + System.time_offset(:microsecond)

  defp cycle_at(st, t_us), do: st.ref_cycle + (t_us - st.ref_time) / 1_000_000 * st.cps
  defp time_at(st, cycle), do: st.ref_time + (cycle - st.ref_cycle) / st.cps * 1_000_000

  defp to_frac(x), do: F.new(round(x * 1_000_000), 1_000_000)
end

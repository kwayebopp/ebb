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
    * `:query_timeout` - seconds a slot may take to compute one tick,
      default 0.04; a slower slot is treated as failing
    * `:query_max_heap` - words of memory a slot's query may use, default
      25_000_000 (about 200 MB); a bigger one is killed and treated as failing
    * `:store` - name of the `Ebb.Slots` process that keeps the slots
      across a clock restart, default `Ebb.Slots`; `false` for none

  Each slot remembers the patterns it played before (up to 8). If a
  pattern raises while playing, say on a later cycle, the clock logs the
  error and goes back to that slot's previous pattern, for the same span,
  so only the broken slot changes and it keeps sounding. With no earlier
  pattern left, the slot stops.

  Each tick queries every slot in its own short-lived process, all in
  parallel, with a time and memory limit. A pattern that hangs or explodes
  (`"bd*100000000"`, an endless loop in a custom function) only costs its
  own slot: it is killed and handled like any other failure, and the other
  slots keep their timing. Pattern code never runs in the clock process.
  """

  use GenServer
  require Logger

  alias Ebb.Fraction, as: F
  alias Ebb.{Hap, OSC, Pattern, State, Strip, TimeSpan}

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
      limited(fn ->
        pat = Pattern.reify(pat)
        Pattern.query_arc(pat, 0, 1)
        pat
      end)

    with {:ok, pat} <- checked, do: GenServer.call(server, {:play, slot, pat})
  end

  @doc "Plays cycle 0 of `pat` once, starting now (plus latency)."
  def once(server \\ __MODULE__, pat) do
    checked =
      limited(fn ->
        haps = pat |> Pattern.reify() |> Pattern.query_arc(0, 1) |> Enum.filter(&Hap.has_onset?/1)
        # encode here too, so a value OSC can't carry is reported to the caller
        Enum.each(haps, &OSC.message("/dirt/play", dirt_args(&1.value, 1.0, 0.0, 1.0)))
        haps
      end)

    with {:ok, haps} <- checked, do: GenServer.cast(server, {:once, haps})
  end

  @check_ms 1000

  # Runs the d1/once check in its own process, so a pattern that hangs or
  # eats memory can't freeze the shell either.
  defp limited(fun) do
    max_heap = Application.get_env(:ebb, :query_max_heap, 25_000_000)

    case run_limited(%{check: Ebb.Source.carry(fun)}, @check_ms, max_heap) do
      %{check: {:error, {:timeout, _}}} ->
        {:error, "took longer than #{@check_ms} ms to compute cycle 0; is the pattern too heavy?"}

      %{check: {:error, {:memory, msg}}} ->
        {:error, msg}

      %{check: result} ->
        result
    end
  end

  @doc false
  # Runs each fun in its own unlinked process, in parallel, with a memory
  # limit and a shared deadline. Returns `%{key => {:ok, value} | {:error,
  # reason}}`, where reason is a message, `{:timeout, ms}` or `{:memory,
  # message}`. A fun still running at the deadline is killed.
  def run_limited(funs, timeout_ms, max_heap) do
    jobs =
      Map.new(funs, fn {key, fun} ->
        {pid, ref} =
          spawn_monitor(fn ->
            Process.flag(:max_heap_size, %{size: max_heap, kill: true, error_logger: false})
            exit({:ebb_result, guarded(fun)})
          end)

        {ref, {key, pid}}
      end)

    collect(jobs, %{}, System.monotonic_time(:millisecond) + timeout_ms, timeout_ms)
  end

  defp collect(jobs, done, _deadline, _ms) when map_size(jobs) == 0, do: done

  defp collect(jobs, done, deadline, ms) do
    wait = max(0, deadline - System.monotonic_time(:millisecond))

    receive do
      {:DOWN, ref, :process, _, reason} when is_map_key(jobs, ref) ->
        {key, _pid} = jobs[ref]

        result =
          case reason do
            {:ebb_result, result} -> result
            :killed -> {:error, {:memory, "used too much memory; is the pattern too heavy?"}}
            other -> {:error, "crashed: #{inspect(other, limit: 5)}"}
          end

        collect(Map.delete(jobs, ref), Map.put(done, key, result), deadline, ms)
    after
      wait ->
        Enum.reduce(jobs, done, fn {ref, {key, pid}}, done ->
          Process.demonitor(ref, [:flush])
          Process.exit(pid, :kill)
          Map.put(done, key, {:error, {:timeout, ms}})
        end)
    end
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
  @doc "Stops all slots. `unhush/1` brings them back."
  def hush(server \\ __MODULE__), do: GenServer.call(server, :hush)

  @doc """
  Brings back the slots the last `hush` stopped, with their history. Slots
  played since the hush keep their new pattern. Returns `:ok`, or
  `:nothing` when there is nothing to bring back.
  """
  def unhush(server \\ __MODULE__), do: GenServer.call(server, :unhush)
  @doc "Sets cycles per second."
  def setcps(server \\ __MODULE__, cps) when is_number(cps) and cps > 0,
    do: GenServer.call(server, {:setcps, cps / 1})

  def cps(server \\ __MODULE__), do: GenServer.call(server, :cps)
  @doc "The current cycle position (a float)."
  def cycle(server \\ __MODULE__), do: GenServer.call(server, :cycle)
  @doc "Plays only the given slots (pass `[]` to clear)."
  def solo(server \\ __MODULE__, slots), do: GenServer.call(server, {:solo, List.wrap(slots)})
  def slots(server \\ __MODULE__), do: GenServer.call(server, :slots)

  @doc "Adds a slot to the soloed ones (Tidal's `/solo`)."
  def solo_add(server \\ __MODULE__, slot), do: GenServer.call(server, {:solo_add, slot})
  @doc "Removes a slot from the soloed ones."
  def unsolo(server \\ __MODULE__, slot), do: GenServer.call(server, {:unsolo, slot})

  @doc "Mutes a slot (or `:all` playing slots); it keeps its pattern."
  def mute(server \\ __MODULE__, slot), do: GenServer.call(server, {:mute, slot})
  @doc "Unmutes a slot, or `:all`."
  def unmute(server \\ __MODULE__, slot), do: GenServer.call(server, {:unmute, slot})

  @doc """
  Changes a slot's mixer strip (see `Ebb.Strip`), whether or not it plays, and
  returns `{:ok, strip}`. `[]` only reads it. A change that makes no sense
  returns `{:error, message}` and changes nothing.
  """
  def mix(server \\ __MODULE__, slot, changes) do
    with {:ok, change} <- Strip.check(changes),
         do: {:ok, GenServer.call(server, {:mix, to_string(slot), change})}
  end

  @doc "The strips that differ from the default, by slot name (a string)."
  def strips(server \\ __MODULE__), do: GenServer.call(server, :strips)

  @doc """
  What a mixer shows: for every slot that has a pattern, its strip with `slot`,
  `muted` and `solo`, in order. Connections registered under `:mix` in
  `Ebb.Events` get the message `:ebb_mix` when it may have changed.
  """
  def mixer(server \\ __MODULE__), do: GenServer.call(server, :mixer)

  @doc """
  Sets an external control value that `Ebb.Extras.cf/2` and friends read
  (Tidal's `/ctrl`). `value` is a number or a pattern.
  """
  def set_control(server \\ __MODULE__, key, value),
    do: GenServer.call(server, {:set_control, to_string(key), value})

  @doc "The external control values."
  def controls(server \\ __MODULE__), do: GenServer.call(server, :controls)

  @doc "Jumps the clock to cycle `cycle` now (Tidal's `setCycle`)."
  def set_cycle(server \\ __MODULE__, cycle) when is_number(cycle),
    do: GenServer.call(server, {:set_cycle, cycle / 1})

  @doc "Shifts every event by `seconds` (Tidal's `nudgeAll`); 0 resets."
  def nudge(server \\ __MODULE__, seconds) when is_number(seconds),
    do: GenServer.call(server, {:nudge, round(seconds * 1_000_000)})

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
      query_ms: round(get.(:query_timeout, 0.04) * 1000),
      query_max_heap: get.(:query_max_heap, 25_000_000),
      slots: %{},
      history: %{},
      warned: MapSet.new(),
      solo: [],
      hushed: nil,
      muted: MapSet.new(),
      strips: %{},
      controls: %{},
      nudge_us: 0,
      ref_cycle: 0.0,
      ref_time: now,
      cursor: F.zero(),
      start_mono: System.monotonic_time(:microsecond),
      ticks: 0,
      store: get.(:store, Ebb.Slots)
    }

    send(self(), :tick)
    state = restore(state, now)
    tell_mixers()
    {:ok, state}
  end

  @saved [
    :slots,
    :history,
    :solo,
    :hushed,
    :muted,
    :strips,
    :controls,
    :nudge_us,
    :cps,
    :ref_cycle,
    :ref_time
  ]

  # After a restart, carry on with the same patterns, tempo and phase. The
  # cycle comes from the wall clock, so the music stays on the beat.
  defp restore(%{store: false} = st, _now), do: st

  defp restore(st, now) do
    case Ebb.Slots.load(st.store) do
      %{} = saved ->
        st = Map.merge(st, Map.take(saved, @saved))

        if map_size(st.slots) > 0 do
          slots = st.slots |> Map.keys() |> Enum.sort()
          Logger.warning("ebb: clock restarted; still playing #{inspect(slots)}")
        end

        %{st | cursor: to_frac(cycle_at(st, now))}

      nil ->
        st
    end
  end

  # Runs after every change.
  defp save(st) do
    if st.store, do: Ebb.Slots.save(st.store, Map.take(st, @saved))
    tell_mixers()
    st
  end

  # Only says that something changed: a connection asks for the state when it
  # is ready to send it, so a slow one skips to the latest (see Ebb.Server).
  defp tell_mixers do
    if Process.whereis(Ebb.Events) do
      Registry.dispatch(Ebb.Events, :mix, fn subs ->
        for {pid, _} <- subs, do: send(pid, :ebb_mix)
      end)
    end
  end

  # By name, so that :bass and "bass" (from the pattern server) share one.
  defp strip(st, slot), do: Map.get(st.strips, to_string(slot), Strip.default())

  @impl true
  def handle_call({:play, slot, pat}, _from, st) do
    history =
      case st.slots do
        %{^slot => old} -> Enum.take([old | Map.get(st.history, slot, [])], @history)
        _ -> Map.get(st.history, slot, [])
      end

    {:reply, :ok,
     save(%{
       st
       | slots: Map.put(st.slots, slot, pat),
         history: Map.put(st.history, slot, history),
         warned: forget_warnings(st.warned, slot)
     })}
  end

  def handle_call({:stop, slot}, _from, st) do
    {:reply, :ok,
     save(%{
       st
       | slots: Map.delete(st.slots, slot),
         history: Map.delete(st.history, slot),
         warned: forget_warnings(st.warned, slot)
     })}
  end

  def handle_call(:hush, _from, st) do
    # hushing silence again must not forget what the first hush stopped
    hushed =
      if map_size(st.slots) > 0,
        do: %{slots: st.slots, history: st.history, solo: st.solo},
        else: st.hushed

    {:reply, :ok,
     save(%{st | slots: %{}, history: %{}, warned: MapSet.new(), solo: [], hushed: hushed})}
  end

  def handle_call(:unhush, _from, %{hushed: nil} = st), do: {:reply, :nothing, st}

  def handle_call(:unhush, _from, %{hushed: h} = st) do
    solo = if st.solo == [], do: h.solo, else: st.solo

    {:reply, :ok,
     save(%{
       st
       | slots: Map.merge(h.slots, st.slots),
         history: Map.merge(h.history, st.history),
         solo: solo,
         hushed: nil
     })}
  end

  def handle_call(:cps, _from, st), do: {:reply, st.cps, st}
  def handle_call(:cycle, _from, st), do: {:reply, cycle_at(st, now_us()), st}
  def handle_call({:solo, slots}, _from, st), do: {:reply, :ok, save(%{st | solo: slots})}
  def handle_call(:slots, _from, st), do: {:reply, st.slots, st}
  def handle_call(:controls, _from, st), do: {:reply, st.controls, st}

  def handle_call({:solo_add, slot}, _from, st),
    do: {:reply, :ok, save(%{st | solo: Enum.uniq(st.solo ++ [slot])})}

  def handle_call({:unsolo, slot}, _from, st),
    do: {:reply, :ok, save(%{st | solo: List.delete(st.solo, slot)})}

  def handle_call({:mute, :all}, _from, st),
    do: {:reply, :ok, save(%{st | muted: MapSet.union(st.muted, MapSet.new(Map.keys(st.slots)))})}

  def handle_call({:mute, slot}, _from, st),
    do: {:reply, :ok, save(%{st | muted: MapSet.put(st.muted, slot)})}

  def handle_call({:unmute, :all}, _from, st),
    do: {:reply, :ok, save(%{st | muted: MapSet.new()})}

  def handle_call({:unmute, slot}, _from, st),
    do: {:reply, :ok, save(%{st | muted: MapSet.delete(st.muted, slot)})}

  def handle_call({:mix, slot, change}, _from, st) do
    strip = st |> strip(slot) |> Strip.change(change)

    strips =
      if strip == Strip.default(),
        do: Map.delete(st.strips, slot),
        else: Map.put(st.strips, slot, strip)

    {:reply, strip, if(strips == st.strips, do: st, else: save(%{st | strips: strips}))}
  end

  def handle_call(:strips, _from, st), do: {:reply, st.strips, st}

  def handle_call(:mixer, _from, st) do
    slots =
      for slot <- st.slots |> Map.keys() |> Enum.sort_by(&slot_order/1) do
        Map.merge(strip(st, slot), %{
          slot: to_string(slot),
          muted: MapSet.member?(st.muted, slot),
          solo: slot in st.solo
        })
      end

    {:reply, slots, st}
  end

  def handle_call({:set_control, key, value}, _from, st),
    do: {:reply, :ok, save(%{st | controls: Map.put(st.controls, key, value)})}

  def handle_call({:set_cycle, cycle}, _from, st) do
    {:reply, :ok, save(%{st | ref_cycle: cycle, ref_time: now_us(), cursor: to_frac(cycle)})}
  end

  def handle_call({:nudge, us}, _from, st), do: {:reply, :ok, save(%{st | nudge_us: us})}

  def handle_call({:setcps, cps}, _from, st) do
    now = now_us()
    {:reply, :ok, save(%{st | ref_cycle: cycle_at(st, now), ref_time: now, cps: cps})}
  end

  # d1, d2 ... d10, then the named slots
  defp slot_order(slot) do
    name = to_string(slot)

    case Regex.run(~r/^d(\d+)$/, name) do
      [_, n] -> {0, String.to_integer(n), name}
      nil -> {1, 0, name}
    end
  end

  @impl true
  def handle_cast({:once, haps}, st) do
    start = now_us()
    st = Map.put(st, :feeds, feeds())

    packets =
      guarded(fn ->
        Enum.map(haps, fn hap ->
          onset = F.to_float(hap.whole.begin)
          packet_at(hap, onset, start + round(onset / st.cps * 1_000_000) + st.latency_us, st)
        end)
      end)

    case packets do
      {:ok, packets} ->
        send_packets(packets, nil, st)

      {:error, msg} ->
        Logger.error("ebb: once failed: #{msg}")
        publish(%{event: "failed", slot: nil, message: msg})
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
      active = Map.new(active(st))
      results = query_slots(active, span, st)

      before = {st.slots, st.history}

      st =
        Enum.reduce(active, st, fn {slot, _}, st -> play_result(slot, results[slot], span, st) end)

      # a fallback changed a slot: keep the store in step
      st = if {st.slots, st.history} == before, do: st, else: save(st)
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

  defp active(%{solo: solo, slots: slots, muted: muted}) do
    Enum.filter(slots, fn {k, _} -> (solo == [] or k in solo) and not MapSet.member?(muted, k) end)
  end

  # Queries every slot for `span`, each in its own process, in parallel and
  # within the time and memory limits. Every packet is built before any is
  # sent, so a failure part-way through sends nothing and the fallback
  # pattern can take the whole span.
  defp query_slots(pats, span, st) do
    ctx =
      st
      |> Map.take([:cps, :latency_us, :nudge_us, :controls, :ref_cycle, :ref_time])
      |> Map.put(:feeds, feeds())

    funs =
      Map.new(pats, fn {slot, pat} ->
        ctx = Map.merge(ctx, %{orbit: default_orbit(slot), strip: strip(st, slot)})
        {slot, fn -> packets(pat, span, ctx) end}
      end)

    funs
    |> run_limited(st.query_ms, st.query_max_heap)
    |> Map.new(fn
      {slot, {:ok, result}} -> {slot, result}
      {slot, {:error, reason}} -> {slot, {:error, reason_message(reason)}}
    end)
  end

  defp reason_message({:timeout, ms}),
    do: "took longer than #{ms} ms to compute; is the pattern too heavy?"

  defp reason_message({:memory, msg}), do: msg
  defp reason_message(msg), do: msg

  defp play_result(slot, {:ok, packets, keys}, _span, st) do
    send_packets(packets, slot, st)
    warn_unknown(slot, keys, st)
  end

  defp play_result(slot, {:error, msg}, span, st) do
    case Map.get(st.history, slot, []) do
      [prev | older] ->
        Logger.error("ebb: #{inspect(slot)} failed: #{msg}; back to its previous pattern")
        publish(%{event: "failed", slot: slot, message: msg <> "; back to its previous pattern"})

        st = %{
          st
          | slots: Map.put(st.slots, slot, prev),
            history: Map.put(st.history, slot, older)
        }

        play_result(slot, query_slots(%{slot => prev}, span, st)[slot], span, st)

      [] ->
        Logger.error("ebb: #{inspect(slot)} stopped: #{msg}")
        publish(%{event: "stopped", slot: slot, message: msg})
        %{st | slots: Map.delete(st.slots, slot), history: Map.delete(st.history, slot)}
    end
  end

  # As Tidal: d1 to d12 each have an orbit of their own, so a slot's room, delay
  # and other global effects leave the others alone. SuperDirt is started with
  # 12, so other slots send none and play on 0.
  @orbits Map.new(1..12, &{:"d#{&1}", &1 - 1})

  defp default_orbit(slot), do: @orbits[slot]

  defp put_orbit(hap, nil), do: hap

  defp put_orbit(hap, orbit) do
    controls = Ebb.Controls.sound_value(hap.value)
    if controls[:orbit] == nil, do: %{hap | value: Map.put(controls, :orbit, orbit)}, else: hap
  end

  @flat Strip.default()

  defp mixed(hap, @flat), do: [hap]

  defp mixed(hap, strip) do
    case Strip.apply(strip, Ebb.Controls.sound_value(hap.value)) do
      nil -> []
      controls -> [%{hap | value: controls}]
    end
  end

  defp packets(pat, span, st) do
    haps =
      pat
      |> Pattern.query(State.new(span, Map.put(st.controls, :cps, st.cps)))
      |> Enum.filter(&Hap.has_onset?/1)
      |> Enum.map(&put_orbit(&1, st.orbit))

    keys = for %Hap{value: %{} = v} <- haps, k <- Map.keys(v), uniq: true, do: k
    {:ok, haps |> Enum.flat_map(&mixed(&1, st.strip)) |> Enum.map(&hap_packet(&1, st)), keys}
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
          msg = "unknown control #{inspect(key)} (did you mean #{inspect(guess)}?)"
          Logger.warning("ebb: #{inspect(slot)} warning: #{msg}")
          publish(%{event: "warning", slot: slot, message: msg})
        end

        %{st | warned: MapSet.put(st.warned, {slot, key})}
      end
    end)
  end

  # Each packet comes with what to tell the connections that asked, as
  # `{feed, event}` pairs.
  defp send_packets(packets, slot, st) do
    Enum.each(packets, fn {packet, _} ->
      :gen_udp.send(st.socket, st.addr, st.port, packet)
    end)

    packets
    |> Enum.flat_map(&elem(&1, 1))
    |> Enum.group_by(&elem(&1, 0), &Map.put(elem(&1, 1), :slot, slot))
    |> Enum.each(fn {feed, events} ->
      Registry.dispatch(Ebb.Events, feed, fn subs ->
        for {pid, _} <- subs, do: send(pid, {:ebb_feed, events})
      end)
    end)
  end

  # The feeds someone listens to. Nothing is computed for the others.
  defp feeds do
    if Process.whereis(Ebb.Events),
      do: Enum.filter([:highlights, :notes], &(Registry.lookup(Ebb.Events, &1) != [])),
      else: []
  end

  defp feed_events(_hap, _time, %{feeds: []}), do: []

  # `time` is the packet's own, moved by `nudge` as SuperDirt moves the sound.
  defp feed_events(hap, time, st) do
    controls = Ebb.Controls.sound_value(hap.value)

    common = %{
      time: time / 1_000_000 + number(controls[:nudge], 0),
      dur: seconds(hap, controls, st),
      color: text(controls[:color])
    }

    for feed <- st.feeds,
        event = feed_event(feed, hap, controls),
        do: {feed, Map.merge(common, event)}
  end

  # The words of evaluated code that made this event (see Ebb.Source).
  defp feed_event(:highlights, hap, _controls) do
    ranges =
      for {source, gen, line, from, to} <- Map.get(hap.context, :locations, []),
          uniq: true,
          do: [source, gen, line, from, to]

    if ranges != [], do: %{event: "highlight", ranges: ranges}
  end

  # What sounds, as SuperDirt gets it.
  defp feed_event(:notes, _hap, controls) do
    %{
      event: "note",
      s: text(controls[:s]),
      n: number(controls[:n], nil),
      note: number(controls[:note], nil),
      orbit: controls[:orbit] |> number(0) |> floor()
    }
  end

  defp text(nil), do: nil
  defp text(value), do: value |> osc_value() |> to_string()

  # How long the event sounds: `duration` (in cycles) replaces its own length,
  # and `clip` and `legato` scale it.
  defp seconds(hap, controls, st) do
    cycles = number(controls[:duration], F.to_float(Hap.duration(hap)))
    cycles * number(controls[:clip], 1) * number(controls[:legato], 1) / st.cps
  end

  defp number(%F{} = f, _default), do: F.to_float(f)
  defp number(n, _default) when is_number(n), do: n
  defp number(_, default), do: default

  # Tells subscribers (Ebb.Server connections) what happened to a slot.
  defp publish(event), do: Ebb.Server.publish(event)

  defp forget_warnings(warned, slot),
    do: MapSet.reject(warned, fn {s, _} -> s == slot end)

  defp hap_packet(hap, st) do
    onset = F.to_float(hap.whole.begin)
    packet_at(hap, onset, round(time_at(st, onset)) + st.latency_us + st.nudge_us, st)
  end

  defp packet_at(hap, onset, time, st) do
    delta = F.to_float(Hap.duration(hap)) / st.cps
    msg = OSC.message("/dirt/play", dirt_args(hap.value, st.cps, onset, delta))
    {OSC.bundle(time, [msg]), feed_events(hap, time, st)}
  end

  @doc false
  def dirt_args(value, cps, cycle, delta) do
    params = Ebb.Controls.sound_value(value)

    base = [{"cps", cps}, {"cycle", cycle / 1}, {"delta", delta / 1}]

    extra =
      params
      # color is for editors that highlight events, not for the synth
      |> Enum.reject(fn {k, v} -> is_nil(v) or k == :color end)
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

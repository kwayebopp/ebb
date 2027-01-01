# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Server do
  @moduledoc """
  A pattern server for other languages: Plink, or any language that can
  open a TCP socket and write JSON. It listens on `127.0.0.1:6013`; each
  request is one JSON object on one line, and each reply is one too.

      {"id": 1, "op": "play", "slot": "d1",
       "pattern": ["every", 4, ["fast", 2], ["s", "bd*2 [~ sd]"]]}
      {"id": 1, "ok": true}

      {"id": 2, "op": "play", "slot": "d2", "pattern": ["fsat", 2, "hh*8"]}
      {"id": 2, "error": "tree: unknown function \\"fsat\\" (did you mean fast?)"}

  Patterns are trees of calls (see `Ebb.Tree`), built only from Ebb's own
  pattern functions. No code is evaluated.

  | op | fields | does |
  |---|---|---|
  | `play` | `slot`, `pattern` | plays it; on error the old pattern keeps playing |
  | `once` | `pattern` | plays cycle 0 once |
  | `stop` | `slot` | stops a slot |
  | `hush`, `unhush` | | stops everything, or brings it back |
  | `mute`, `unmute` | `slot` (or `"all"`) | mutes a slot, keeping its pattern |
  | `solo` | `slots` (a list; `[]` unsolos) | plays only those |
  | `mix` | `slot` and any of `level`, `filter`, `reverb`, `delay` | changes the slot's mixer strip (see `Ebb.Strip`) |
  | `mix` | `on`: true or false | sends this connection a `mix` event now, and when a strip, mute, solo or the list of slots changes |
  | `setcps`, `setbpm` | `value` | sets the tempo |
  | `query` | `pattern`, optional `from`, `to` | the events, as JSON, without playing them |
  | `slots` | | the playing slots, and `cps` |
  | `functions` | | the names a tree may call |
  | `highlights` | `on`: true or false | sends this connection a `highlight` event as each word of evaluated code sounds |
  | `notes` | `on`: true or false | sends this connection a `note` event for each event played |
  | `ping` | | `{"ok": true, "version": ..., "cps": ...}` |

  Every request may carry an `id`, which its reply repeats. Ebb also
  pushes events, which have no `id`, when a slot goes wrong later:

      {"event": "failed", "slot": "d1", "message": "...; back to its previous pattern"}
      {"event": "stopped", "slot": "d1", "message": "..."}
      {"event": "warning", "slot": "d1", "message": "unknown control :gian (did you mean :gain?)"}

  Code that extends Ebb can push events of its own with `Ebb.emit/1`.

  Slots are `"d1"` to `"d16"`, or any other name (64 at most). If
  `server_token` is set, the first request must be
  `{"op": "hello", "token": "..."}`; a host other than loopback needs one.
  """

  use GenServer
  require Logger
  alias Ebb.{Clock, Fraction, Hap, Pattern, Tree}

  @max_line 65_536
  @max_named 64
  # what a connection can ask to be sent as it plays
  @bad_name "slot names are letters, digits and _, at most 32 long"
  @feeds %{"highlights" => :highlights, "notes" => :notes, "mix" => :mix}
  @strip %{"level" => :level, "filter" => :filter, "reverb" => :reverb, "delay" => :delay}
  # ms a write to a client may block before the connection is closed
  @send_timeout 1000
  # highlight or note messages a client may be behind before they are skipped
  @max_waiting 10
  # Literal atoms, so they exist whenever this module is loaded.
  @dslots Map.new(1..16, &{"d#{&1}", :"d#{&1}"})

  def start_link(opts \\ []),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  @doc "The TCP port the server is bound to."
  def port(server \\ __MODULE__), do: GenServer.call(server, :port)

  @impl true
  def init(opts) do
    get = fn key, default -> Keyword.get(opts, key, Application.get_env(:ebb, key, default)) end
    host = get.(:server_host, "127.0.0.1")
    port = get.(:server_port, 6013)
    token = get.(:server_token, nil)
    {:ok, ip} = host |> to_charlist() |> :inet.parse_address()

    cond do
      token == nil and not loopback?(ip) ->
        Logger.error("ebb: pattern server on #{host} needs server_token set; not listening")
        :ignore

      true ->
        listen = [
          :binary,
          packet: :line,
          active: false,
          reuseaddr: true,
          ip: ip,
          # a client that stops reading is dropped, not waited for
          send_timeout: @send_timeout,
          send_timeout_close: true
        ]

        case :gen_tcp.listen(port, listen) do
          {:ok, sock} ->
            conf = %{clock: get.(:clock, Clock), token: token}
            acceptor = spawn_link(fn -> accept(sock, conf) end)
            {:ok, %{sock: sock, acceptor: acceptor}}

          {:error, reason} ->
            Logger.warning(
              "ebb: pattern server port #{port} unavailable (#{inspect(reason)}); not listening"
            )

            :ignore
        end
    end
  end

  @impl true
  def handle_call(:port, _from, st), do: {:reply, st.sock |> :inet.port() |> elem(1), st}

  defp loopback?({127, _, _, _}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback?(_), do: false

  defp accept(sock, conf) do
    case :gen_tcp.accept(sock) do
      {:ok, client} ->
        pid = spawn(fn -> receive(do: (:go -> serve(client, conf))) end)
        :ok = :gen_tcp.controlling_process(client, pid)
        send(pid, :go)
        accept(sock, conf)

      {:error, :closed} ->
        :ok
    end
  end

  @doc false
  # Sends an event to every signed-in client.
  def publish(event) do
    if Process.whereis(Ebb.Events) do
      Registry.dispatch(Ebb.Events, :slots, fn subs ->
        for {pid, _} <- subs, do: send(pid, {:ebb_event, event})
      end)
    end

    :ok
  end

  # -- one connection ----------------------------------------------------------

  defp serve(client, conf) do
    Registry.register(Ebb.Events, :slots, nil)
    :inet.setopts(client, active: :once, buffer: @max_line, packet_size: @max_line)
    loop(client, %{conf: conf, authed: conf.token == nil, too_long: false, mix: nil})
  end

  defp loop(client, st) do
    receive do
      {:tcp, ^client, line} ->
        st = take(client, line, st)
        :inet.setopts(client, active: :once)
        loop(client, st)

      {:ebb_event, event} ->
        sent = if st.authed, do: reply(client, name_slot(event)), else: :ok
        if sent == :ok, do: loop(client, st), else: :gen_tcp.close(client)

      {:ebb_feed, events} ->
        # A client that falls behind loses events rather than getting them late
        {:message_queue_len, waiting} = Process.info(self(), :message_queue_len)

        if waiting > @max_waiting or send_events(client, events) == :ok,
          do: loop(client, st),
          else: :gen_tcp.close(client)

      :ebb_mix ->
        case send_mix(client, st) do
          {:ok, st} -> loop(client, st)
          _ -> :gen_tcp.close(client)
        end

      {:tcp_error, ^client, reason} ->
        reply(client, %{error: "connection error: #{inspect(reason)}"})
        :gen_tcp.close(client)

      {:tcp_closed, ^client} ->
        :ok

      _ ->
        loop(client, st)
    end
  end

  defp send_events(client, events) do
    :gen_tcp.send(client, Enum.map(events, &[JSON.encode!(name_slot(&1)), ?\n]))
  end

  # The clock only says that something changed. However many of those are
  # waiting, the client gets the state of now, once, and only if it is new.
  defp send_mix(client, st) do
    flush_mix()

    with true <- :mix in Registry.keys(Ebb.Events, self()),
         slots when slots != st.mix <- Clock.mixer(st.conf.clock),
         :ok <- reply(client, %{event: "mix", slots: slots}) do
      {:ok, %{st | mix: slots}}
    else
      {:error, _} = error -> error
      _nothing_new -> {:ok, st}
    end
  catch
    # the clock is restarting: the client still has to get the last state
    :exit, _ ->
      Process.send_after(self(), :ebb_mix, 100)
      {:ok, st}
  end

  defp flush_mix do
    receive do
      :ebb_mix -> flush_mix()
    after
      0 -> :ok
    end
  end

  # Events needn't be about a slot (see `Ebb.emit/1`).
  defp name_slot(%{slot: slot} = event), do: %{event | slot: slot_name(slot)}
  defp name_slot(event), do: event

  # Line mode hands over a line longer than the buffer in pieces, the last
  # ending in a newline: drop them all and say why.
  defp take(client, line, st) do
    cond do
      not String.ends_with?(line, "\n") ->
        %{st | too_long: true}

      st.too_long ->
        reply(client, %{error: "request longer than #{@max_line} bytes"})
        %{st | too_long: false}

      true ->
        handle_line(client, line, st)
    end
  end

  defp handle_line(client, line, st) do
    {id, result, st} =
      case JSON.decode(line) do
        {:ok, %{} = req} -> run(req, st)
        {:ok, _} -> {nil, {:error, "a request is a JSON object"}, st}
        {:error, _} -> {nil, {:error, "not valid JSON"}, st}
      end

    reply =
      case result do
        :ok -> %{ok: true}
        {:ok, %{} = more} -> Map.put(more, :ok, true)
        {:error, msg} -> %{error: msg}
      end

    reply(client, if(id == nil, do: reply, else: Map.put(reply, :id, id)))
    st
  end

  defp reply(client, map), do: :gen_tcp.send(client, [JSON.encode!(map), ?\n])

  defp run(%{"op" => "hello", "token" => token} = req, %{conf: %{token: token}} = st),
    do: {req["id"], :ok, %{st | authed: true}}

  # Asking for a feed can carry the token, so a client needs one request.
  defp run(
         %{"op" => feed, "token" => token} = req,
         %{authed: false, conf: %{token: token}} = st
       )
       when is_map_key(@feeds, feed),
       do: run(req, %{st | authed: true})

  defp run(req, %{authed: false} = st),
    do: {req["id"], {:error, "send {\"op\": \"hello\", \"token\": ...} first"}, st}

  defp run(req, st) do
    # whoever subscribes again gets the state again
    st = if req["op"] == "mix" and req["on"] == true, do: %{st | mix: nil}, else: st
    {req["id"], op(req["op"], req, st.conf.clock), st}
  rescue
    e -> {req["id"], {:error, Exception.message(e)}, st}
  end

  # -- operations -----------------------------------------------------------------

  defp op("ping", _req, clock),
    do: {:ok, %{version: to_string(Application.spec(:ebb, :vsn)), cps: Clock.cps(clock)}}

  defp op("hello", _req, _clock), do: :ok

  # Runs in the connection's own process, which is what gets registered; the
  # registry forgets it when the connection closes.
  defp op(feed, %{"on" => on}, _clock) when is_map_key(@feeds, feed) and is_boolean(on) do
    Registry.unregister(Ebb.Events, @feeds[feed])
    if on, do: Registry.register(Ebb.Events, @feeds[feed], nil)
    # the first state, after the reply
    if on and feed == "mix", do: send(self(), :ebb_mix)
    :ok
  end

  defp op("mix", %{"slot" => slot} = req, clock) do
    changes = for {key, name} <- @strip, is_map_key(req, key), do: {name, req[key]}

    with [_ | _] <- changes,
         {:ok, name} <- strip_name(slot, clock),
         {:ok, _} <- Clock.mix(clock, name, changes) do
      :ok
    else
      [] -> {:error, "mix: give level, filter, reverb or delay"}
      {:error, msg} -> {:error, "mix: " <> msg}
    end
  end

  defp op("play", %{"slot" => slot, "pattern" => tree}, clock) do
    with {:ok, slot} <- slot(slot, clock), {:ok, pat} <- Tree.build(tree) do
      Clock.play(clock, slot, pat)
    end
  end

  defp op("once", %{"pattern" => tree}, clock) do
    with {:ok, pat} <- Tree.build(tree), do: Clock.once(clock, pat)
  end

  defp op("stop", %{"slot" => slot}, clock) do
    with {:ok, slot} <- existing_slot(slot, clock), do: Clock.stop(clock, slot)
  end

  defp op("hush", _req, clock), do: Clock.hush(clock)

  defp op("unhush", _req, clock) do
    case Clock.unhush(clock) do
      :ok -> :ok
      :nothing -> {:error, "nothing to unhush"}
    end
  end

  defp op(mute, %{"slot" => "all"}, clock) when mute in ["mute", "unmute"],
    do: apply(Clock, String.to_existing_atom(mute), [clock, :all])

  defp op(mute, %{"slot" => slot}, clock) when mute in ["mute", "unmute"] do
    with {:ok, slot} <- existing_slot(slot, clock),
         do: apply(Clock, String.to_existing_atom(mute), [clock, slot])
  end

  defp op("solo", %{"slots" => slots}, clock) when is_list(slots) do
    found = Enum.map(slots, &existing_slot(&1, clock))

    case Enum.find(found, &match?({:error, _}, &1)) do
      nil -> Clock.solo(clock, Enum.map(found, fn {:ok, s} -> s end))
      err -> err
    end
  end

  defp op("setcps", %{"value" => x}, clock) when is_number(x) and x > 0,
    do: Clock.setcps(clock, x)

  defp op("setbpm", %{"value" => x}, clock) when is_number(x) and x > 0,
    do: Clock.setcps(clock, x / 60 / 4)

  defp op("query", %{"pattern" => tree} = req, _clock) do
    case span(Map.get(req, "from", 0), Map.get(req, "to")) do
      {:ok, from, to} ->
        with {:ok, pat} <- Tree.build(tree), {:ok, haps} <- query(pat, from, to) do
          {:ok, %{events: Enum.map(haps, &hap_json/1)}}
        end

      :error ->
        {:error, "query: from and to must be numbers, at most 16 cycles apart"}
    end
  end

  defp op("slots", _req, clock) do
    slots = clock |> Clock.slots() |> Map.keys() |> Enum.map(&slot_name/1)
    {:ok, %{slots: slots, cps: Clock.cps(clock)}}
  end

  defp op("functions", _req, _clock),
    do: {:ok, %{functions: Tree.names()}}

  defp op(op, _req, _clock) when is_binary(op) do
    known =
      ~w(play once stop hush unhush mute unmute solo mix setcps setbpm query slots functions
         highlights notes ping)

    if op in known,
      do: {:error, "#{op}: missing or wrong fields"},
      else: {:error, "unknown op #{inspect(op)}"}
  end

  defp op(_, _req, _clock), do: {:error, "a request needs an \"op\""}

  defp span(from, nil) when is_number(from), do: {:ok, from, from + 1}

  defp span(from, to) when is_number(from) and is_number(to) and to > from and to - from <= 16,
    do: {:ok, from, to}

  defp span(_, _), do: :error

  # Runs under the same limits as a d1 check, so a heavy pattern can't
  # stall the connection.
  defp query(pat, from, to) do
    fun = fn ->
      pat |> Pattern.query_arc(from, to) |> Enum.filter(&Hap.has_onset?/1) |> Enum.take(10_000)
    end

    case Clock.run_limited(%{q: fun}, 1000, 25_000_000) do
      %{q: {:ok, haps}} ->
        {:ok, haps}

      %{q: {:error, {:memory, msg}}} ->
        {:error, msg}

      %{q: {:error, {:timeout, _}}} ->
        {:error, "took longer than 1000 ms; is the pattern too heavy?"}

      %{q: {:error, msg}} ->
        {:error, msg}
    end
  end

  defp hap_json(hap) do
    %{
      begin: Fraction.to_float(hap.whole.begin),
      end: Fraction.to_float(hap.whole.end),
      value: json_value(hap.value)
    }
  end

  defp json_value(%{} = m) when not is_struct(m),
    do: Map.new(m, fn {k, v} -> {k, json_value(v)} end)

  defp json_value(%Fraction{} = f), do: Fraction.to_float(f)
  defp json_value(v) when is_number(v) or is_binary(v) or is_boolean(v) or is_nil(v), do: v
  defp json_value(v) when is_atom(v), do: Atom.to_string(v)
  defp json_value(v), do: inspect(v)

  # -- slots ------------------------------------------------------------------------

  # "d1".."d16" are atoms already; any other name stays a string, so the
  # network never creates atoms.
  defp slot(name, clock) when is_binary(name) do
    cond do
      Map.has_key?(@dslots, name) ->
        {:ok, @dslots[name]}

      not (name =~ ~r/^[A-Za-z][A-Za-z0-9_]{0,31}$/) ->
        {:error, @bad_name}

      true ->
        slots = Clock.slots(clock)
        existing = Enum.find(Map.keys(slots), &(to_string(&1) == name))
        named = slots |> Map.keys() |> Enum.count(&is_binary/1)

        cond do
          existing -> {:ok, existing}
          named >= @max_named -> {:error, "too many named slots (#{@max_named})"}
          true -> {:ok, name}
        end
    end
  end

  defp slot(n, clock) when is_integer(n), do: slot("d#{n}", clock)
  defp slot(other, _clock), do: {:error, "bad slot #{inspect(other)}"}

  # A strip can be set before its slot plays, so any good name will do, up to a
  # limit on how many the network can make.
  defp strip_name(n, clock) when is_integer(n), do: strip_name("d#{n}", clock)

  defp strip_name(name, clock) when is_binary(name) do
    strips = Clock.strips(clock)
    named = Enum.count(strips, fn {name, _} -> not is_map_key(@dslots, name) end)

    cond do
      is_map_key(@dslots, name) or is_map_key(strips, name) -> {:ok, name}
      not (name =~ ~r/^[A-Za-z][A-Za-z0-9_]{0,31}$/) -> {:error, @bad_name}
      named >= @max_named -> {:error, "too many named slots (#{@max_named})"}
      true -> {:ok, name}
    end
  end

  defp strip_name(other, _clock), do: {:error, "bad slot #{inspect(other)}"}

  defp existing_slot(name, clock) do
    name = if is_integer(name), do: "d#{name}", else: name

    case Enum.find(clock |> Clock.slots() |> Map.keys(), &(to_string(&1) == to_string(name))) do
      nil -> {:error, "no slot #{inspect(name)} is playing"}
      slot -> {:ok, slot}
    end
  end

  defp slot_name(nil), do: nil
  defp slot_name(slot), do: to_string(slot)
end

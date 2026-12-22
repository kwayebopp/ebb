# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.SuperDirt do
  @moduledoc """
  Boots SuperCollider and SuperDirt with Ebb, and stops them when the VM
  stops.

  When the app starts, this process runs `sclang` and waits until SuperDirt
  reports `listening to Tidal on port 57120`, so sound works by the time the
  `iex` prompt appears. It does nothing if something already listens on the
  port (for example SuperDirt you started yourself), or if `sclang` cannot be
  found.

  Your own `startup.scd` runs first, as it always does in `sclang`. If it
  mentions SuperDirt, Ebb assumes it starts SuperDirt (with your audio
  device and samples) and only waits for it. Otherwise Ebb runs
  `priv/superdirt/boot.scd`, a default setup.

  `sclang` runs under `priv/superdirt/run.sh`, which kills sclang and scsynth
  as soon as the VM goes away, however it exits: `System.stop/0`, Ctrl+C
  twice in `iex`, a crash or `kill -9`.

  Config (`:ebb` app env):

    * `:superdirt` - `:auto` (default) boots as above, `false` never boots
    * `:sclang` - path to `sclang`; default: `sclang` on the `PATH`, else
      the macOS app bundle
    * `:superdirt_script` - a `.scd` file to run instead of the default choice
    * `:superdirt_timeout` - seconds to wait for SuperDirt, default 60
    * `:port` - the SuperDirt port, shared with `Ebb.Clock`
  """

  use GenServer, restart: :temporary
  require Logger

  @mac_sclang "/Applications/SuperCollider.app/Contents/MacOS/sclang"
  @ready ~r/SuperDirt: listening to Tidal on port (\d+)/
  @server ~r/Booting server '[^']*' on address ([\w.:-]+?):(\d+)/
  # sclang lines worth showing while you play
  @noteworthy ~r/^(ERROR|FAILURE|WARNING|exception)|could be found|^late \d/
  @keep_lines 200

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  `:ready`, `:booting`, `:loading` (SuperDirt listens, scsynth still loads
  samples), or `:not_managed` when Ebb did not start SuperDirt.
  """
  def status do
    if Process.whereis(__MODULE__), do: GenServer.call(__MODULE__, :status), else: :not_managed
  end

  @doc "The last `n` lines sclang printed."
  def log(n \\ 50) do
    if Process.whereis(__MODULE__), do: GenServer.call(__MODULE__, {:log, n}), else: []
  end

  # ---------------------------------------------------------------------

  @impl true
  def init(opts) do
    env = Application.get_all_env(:ebb)
    get = fn key, default -> Keyword.get(opts, key, Keyword.get(env, key, default)) end
    port = get.(:port, 57120)

    with :auto <- get.(:superdirt, :auto),
         :free <- port_state(port),
         {:ok, sclang} <- find_sclang(get.(:sclang, nil)) do
      Process.flag(:trap_exit, true)
      boot(sclang, script_args(get.(:superdirt_script, nil)), port, get.(:superdirt_timeout, 60))
    else
      :in_use ->
        Logger.info("ebb: something already listens on UDP #{port}; using it as SuperDirt")
        :ignore

      {:error, :no_sclang} ->
        Logger.warning(
          "ebb: sclang not found; start SuperDirt yourself or set config :ebb, :sclang"
        )

        :ignore

      _off ->
        :ignore
    end
  end

  defp boot(sclang, args, port, timeout) do
    Logger.info("ebb: booting SuperDirt with #{sclang} …")
    started = System.monotonic_time(:millisecond)

    os_port =
      Port.open({:spawn_executable, Path.join(:code.priv_dir(:ebb), "superdirt/run.sh")}, [
        :binary,
        :exit_status,
        {:line, 4096},
        args: [sclang, "-D" | args],
        env: [{~c"EBB_DIRT_PORT", to_charlist(port)}]
      ])

    st = %{port: os_port, status: :booting, lines: [], expected_port: port, server: nil}
    deadline = started + timeout * 1000

    case await_ready(st, deadline) do
      {:ok, st} ->
        secs = Float.round((System.monotonic_time(:millisecond) - started) / 1000, 1)
        Logger.info("ebb: SuperDirt ready (#{secs} s)")
        {:ok, st}

      {:timeout, st} ->
        Logger.warning(
          "ebb: SuperDirt not ready after #{timeout} s; still waiting in the background (see Ebb.SuperDirt.log/1)"
        )

        {:ok, st}

      {:exited, status, st} ->
        Logger.error(
          "ebb: sclang exited (status #{status}) before SuperDirt was ready:\n" <>
            tail(st, 20)
        )

        :ignore
    end
  end

  defp await_ready(%{port: os_port} = st, deadline) do
    wait = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^os_port, {:data, data}} ->
        case take_line(st, data) do
          %{status: :loading} = st -> {:ok, finish_loading(st, deadline)}
          st -> await_ready(st, deadline)
        end

      {^os_port, {:exit_status, status}} ->
        {:exited, status, st}
    after
      wait -> {:timeout, st}
    end
  end

  defp take_line(st, {:eol, line}), do: take_line(st, line, true)
  defp take_line(st, {:noeol, line}), do: take_line(st, line, false)

  defp take_line(st, line, _complete) do
    st = %{st | lines: Enum.take([line | st.lines], @keep_lines)}

    case Regex.run(@ready, line) do
      [_, p] ->
        if String.to_integer(p) != st.expected_port do
          Logger.warning(
            "ebb: SuperDirt listens on #{p}, but Ebb sends to #{st.expected_port} (set config :ebb, :port)"
          )
        end

        %{st | status: :loading}

      _ ->
        st =
          case Regex.run(@server, line) do
            [_, host, port] -> %{st | server: {host, String.to_integer(port)}}
            _ -> st
          end

        if st.status == :ready and line =~ @noteworthy, do: Logger.warning("sclang: " <> line)
        st
    end
  end

  @impl true
  def handle_call(:status, _from, st), do: {:reply, st.status, st}

  def handle_call({:log, n}, _from, st),
    do: {:reply, st.lines |> Enum.take(n) |> Enum.reverse(), st}

  @impl true
  def handle_info({port, {:data, data}}, %{port: port} = st) do
    case take_line(st, data) do
      %{status: :loading} = st ->
        st = finish_loading(st, System.monotonic_time(:millisecond) + 60_000)
        Logger.info("ebb: SuperDirt ready")
        {:noreply, st}

      st ->
        {:noreply, st}
    end
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = st) do
    Logger.error("ebb: SuperDirt (sclang) exited with status #{status}:\n" <> tail(st, 10))
    {:stop, :normal, st}
  end

  def handle_info({:EXIT, port, _reason}, %{port: port} = st), do: {:noreply, st}
  def handle_info(_msg, st), do: {:noreply, st}

  @impl true
  # Closing stdin makes run.sh stop sclang and scsynth.
  def terminate(_reason, %{port: port}) do
    if Port.info(port), do: Port.close(port)
    :ok
  end

  # ---------------------------------------------------------------------

  # SuperDirt says it is listening before scsynth has finished reading the
  # samples (unless startup.scd calls s.sync). scsynth runs async commands in
  # order, so its /synced reply to our /sync means the samples are loaded.
  defp finish_loading(%{server: nil} = st, _deadline) do
    Logger.warning("ebb: could not see scsynth's address; samples may still be loading")
    %{st | status: :ready}
  end

  defp finish_loading(%{server: {host, port}} = st, deadline) do
    case sync_server(host, port, max(deadline - System.monotonic_time(:millisecond), 1000)) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "ebb: scsynth did not confirm sample loading (#{inspect(reason)}); continuing"
        )
    end

    %{st | status: :ready}
  end

  @doc false
  # Sends /sync to scsynth and waits for the matching /synced, resending
  # every 2 s in case a packet is lost.
  def sync_server(host, port, timeout_ms) do
    with {:ok, addr} <-
           host
           |> String.replace("localhost", "127.0.0.1")
           |> to_charlist()
           |> :inet.getaddr(:inet),
         {:ok, sock} <- :gen_udp.open(0, [:binary, active: false]) do
      id = :rand.uniform(1_000_000)
      deadline = System.monotonic_time(:millisecond) + timeout_ms

      try do
        await_synced(sock, addr, port, id, deadline)
      after
        :gen_udp.close(sock)
      end
    end
  end

  defp await_synced(sock, addr, port, id, deadline) do
    left = deadline - System.monotonic_time(:millisecond)

    if left <= 0 do
      {:error, :timeout}
    else
      :ok = :gen_udp.send(sock, addr, port, Ebb.OSC.message("/sync", [id]))
      recv_synced(sock, addr, port, id, deadline, System.monotonic_time(:millisecond) + 2000)
    end
  end

  defp recv_synced(sock, addr, port, id, deadline, resend_at) do
    wait = max(min(deadline, resend_at) - System.monotonic_time(:millisecond), 0)

    case :gen_udp.recv(sock, 0, wait) do
      {:ok, {_, _, packet}} ->
        case safe_decode(packet) do
          {:message, "/synced", [^id]} -> :ok
          _ -> recv_synced(sock, addr, port, id, deadline, resend_at)
        end

      {:error, :timeout} ->
        await_synced(sock, addr, port, id, deadline)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp safe_decode(packet) do
    Ebb.OSC.decode(packet)
  rescue
    _ -> :invalid
  end

  defp tail(st, n), do: st.lines |> Enum.take(n) |> Enum.reverse() |> Enum.join("\n")

  @doc false
  def port_state(port) do
    case :gen_udp.open(port, [:binary, ip: {0, 0, 0, 0}]) do
      {:ok, sock} ->
        :gen_udp.close(sock)
        :free

      {:error, :eaddrinuse} ->
        :in_use

      {:error, _} ->
        :free
    end
  end

  defp find_sclang(nil) do
    cond do
      path = System.find_executable("sclang") -> {:ok, path}
      File.exists?(@mac_sclang) -> {:ok, @mac_sclang}
      true -> {:error, :no_sclang}
    end
  end

  defp find_sclang(path), do: if(File.exists?(path), do: {:ok, path}, else: {:error, :no_sclang})

  @doc false
  # Arguments for sclang after -D: a script to run, or none when the user's
  # startup.scd starts SuperDirt itself.
  def script_args(script, startup \\ user_startup_file())

  def script_args(nil, startup) do
    if startup && File.exists?(startup) && File.read!(startup) =~ "SuperDirt",
      do: [],
      else: [Path.join(:code.priv_dir(:ebb), "superdirt/boot.scd")]
  end

  def script_args(script, _startup), do: [Path.expand(script)]

  defp user_startup_file do
    case :os.type() do
      {:unix, :darwin} -> Path.expand("~/Library/Application Support/SuperCollider/startup.scd")
      {:win32, _} -> Path.join(System.get_env("LOCALAPPDATA", ""), "SuperCollider/startup.scd")
      _ -> Path.expand("~/.config/SuperCollider/startup.scd")
    end
  end
end

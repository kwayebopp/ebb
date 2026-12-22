defmodule Cyclone.SuperDirt do
  @moduledoc """
  Boots SuperCollider and SuperDirt with Cyclone, and stops them when the VM
  stops.

  When the app starts, this process runs `sclang` and waits until SuperDirt
  reports `listening to Tidal on port 57120`, so sound works by the time the
  `iex` prompt appears. It does nothing if something already listens on the
  port (for example SuperDirt you started yourself), or if `sclang` cannot be
  found.

  Your own `startup.scd` runs first, as it always does in `sclang`. If it
  mentions SuperDirt, Cyclone assumes it starts SuperDirt (with your audio
  device and samples) and only waits for it. Otherwise Cyclone runs
  `priv/superdirt/boot.scd`, a default setup.

  `sclang` runs under `priv/superdirt/run.sh`, which kills sclang and scsynth
  as soon as the VM goes away, however it exits: `System.stop/0`, Ctrl+C
  twice in `iex`, a crash or `kill -9`.

  Config (`:cyclone` app env):

    * `:superdirt` - `:auto` (default) boots as above, `false` never boots
    * `:sclang` - path to `sclang`; default: `sclang` on the `PATH`, else
      the macOS app bundle
    * `:superdirt_script` - a `.scd` file to run instead of the default choice
    * `:superdirt_timeout` - seconds to wait for SuperDirt, default 60
    * `:port` - the SuperDirt port, shared with `Cyclone.Clock`
  """

  use GenServer, restart: :temporary
  require Logger

  @mac_sclang "/Applications/SuperCollider.app/Contents/MacOS/sclang"
  @ready ~r/SuperDirt: listening to Tidal on port (\d+)/
  # sclang lines worth showing while you play
  @noteworthy ~r/^(ERROR|FAILURE|WARNING|exception)|could be found|^late \d/
  @keep_lines 200

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "`:ready`, `:booting`, or `:not_managed` when Cyclone did not start SuperDirt."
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
    env = Application.get_all_env(:cyclone)
    get = fn key, default -> Keyword.get(opts, key, Keyword.get(env, key, default)) end
    port = get.(:port, 57120)

    with :auto <- get.(:superdirt, :auto),
         :free <- port_state(port),
         {:ok, sclang} <- find_sclang(get.(:sclang, nil)) do
      Process.flag(:trap_exit, true)
      boot(sclang, script_args(get.(:superdirt_script, nil)), port, get.(:superdirt_timeout, 60))
    else
      :in_use ->
        Logger.info("cyclone: something already listens on UDP #{port}; using it as SuperDirt")
        :ignore

      {:error, :no_sclang} ->
        Logger.warning(
          "cyclone: sclang not found; start SuperDirt yourself or set config :cyclone, :sclang"
        )

        :ignore

      _off ->
        :ignore
    end
  end

  defp boot(sclang, args, port, timeout) do
    Logger.info("cyclone: booting SuperDirt with #{sclang} …")
    started = System.monotonic_time(:millisecond)

    os_port =
      Port.open({:spawn_executable, Path.join(:code.priv_dir(:cyclone), "superdirt/run.sh")}, [
        :binary,
        :exit_status,
        {:line, 4096},
        args: [sclang, "-D" | args],
        env: [{~c"CYCLONE_DIRT_PORT", to_charlist(port)}]
      ])

    st = %{port: os_port, status: :booting, lines: [], expected_port: port}
    deadline = started + timeout * 1000

    case await_ready(st, deadline) do
      {:ok, st} ->
        secs = Float.round((System.monotonic_time(:millisecond) - started) / 1000, 1)
        Logger.info("cyclone: SuperDirt ready (#{secs} s)")
        {:ok, st}

      {:timeout, st} ->
        Logger.warning(
          "cyclone: SuperDirt not ready after #{timeout} s; still waiting in the background (see Cyclone.SuperDirt.log/1)"
        )

        {:ok, st}

      {:exited, status, st} ->
        Logger.error(
          "cyclone: sclang exited (status #{status}) before SuperDirt was ready:\n" <>
            tail(st, 20)
        )

        :ignore
    end
  end

  defp await_ready(%{port: os_port} = st, deadline) do
    wait = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^os_port, {:data, data}} ->
        st = take_line(st, data)
        if st.status == :ready, do: {:ok, st}, else: await_ready(st, deadline)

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
            "cyclone: SuperDirt listens on #{p}, but Cyclone sends to #{st.expected_port} (set config :cyclone, :port)"
          )
        end

        %{st | status: :ready}

      _ ->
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
    was = st.status
    st = take_line(st, data)
    if was == :booting and st.status == :ready, do: Logger.info("cyclone: SuperDirt ready")
    {:noreply, st}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = st) do
    Logger.error("cyclone: SuperDirt (sclang) exited with status #{status}:\n" <> tail(st, 10))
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
      else: [Path.join(:code.priv_dir(:cyclone), "superdirt/boot.scd")]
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

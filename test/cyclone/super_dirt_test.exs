defmodule Cyclone.SuperDirtTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Cyclone.SuperDirt

  @tag :tmp_dir
  test "uses the user's startup.scd when it starts SuperDirt", %{tmp_dir: dir} do
    startup = Path.join(dir, "startup.scd")
    File.write!(startup, "s.waitForBoot { ~dirt = SuperDirt(2, s); ~dirt.start(57120) }")
    assert SuperDirt.script_args(nil, startup) == []

    File.write!(startup, "\"hello\".postln;")
    assert [boot] = SuperDirt.script_args(nil, startup)
    assert boot =~ "priv/superdirt/boot.scd"
    assert File.exists?(boot)

    assert [boot] = SuperDirt.script_args(nil, Path.join(dir, "missing.scd"))
    assert boot =~ "boot.scd"
  end

  test "a configured script wins" do
    assert SuperDirt.script_args("my.scd", nil) == [Path.expand("my.scd")]
  end

  test "detects a port that is already in use" do
    {:ok, sock} = :gen_udp.open(0, ip: {0, 0, 0, 0})
    {:ok, port} = :inet.port(sock)
    assert SuperDirt.port_state(port) == :in_use
    :gen_udp.close(sock)
    assert SuperDirt.port_state(port) == :free
  end

  test "does not boot when something already listens on the port" do
    {:ok, sock} = :gen_udp.open(0, ip: {0, 0, 0, 0})
    {:ok, port} = :inet.port(sock)

    log =
      capture_log(fn ->
        assert SuperDirt.init(superdirt: :auto, port: port) == :ignore
      end)

    assert log =~ "already listens on UDP #{port}"
  end

  test "does nothing when turned off or sclang is missing" do
    assert SuperDirt.init(superdirt: false) == :ignore

    log =
      capture_log(fn ->
        assert SuperDirt.init(superdirt: :auto, port: 0, sclang: "/nope/sclang") == :ignore
      end)

    assert log =~ "sclang not found"
  end

  # A stand-in for scsynth: answers /sync with /synced after `delay` ms,
  # sending some unrelated packet first.
  defp fake_scsynth(delay) do
    {:ok, sock} = :gen_udp.open(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(sock)

    spawn_link(fn ->
      {:ok, {ip, from, packet}} = :gen_udp.recv(sock, 0, 5000)
      {:message, "/sync", [id]} = Cyclone.OSC.decode(packet)
      Process.sleep(delay)
      :gen_udp.send(sock, ip, from, "garbage")
      :gen_udp.send(sock, ip, from, Cyclone.OSC.message("/synced", [id + 1]))
      :gen_udp.send(sock, ip, from, Cyclone.OSC.message("/synced", [id]))
      Process.sleep(1000)
    end)

    port
  end

  test "sync_server waits for scsynth's matching /synced" do
    port = fake_scsynth(300)
    t0 = System.monotonic_time(:millisecond)
    assert SuperDirt.sync_server("localhost", port, 3000) == :ok
    assert System.monotonic_time(:millisecond) - t0 >= 300
  end

  test "sync_server times out when scsynth does not answer" do
    {:ok, sock} = :gen_udp.open(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(sock)
    assert SuperDirt.sync_server("127.0.0.1", port, 300) == {:error, :timeout}
  end

  @tag :tmp_dir
  test "boot waits for /synced, then teardown kills the sclang process", %{tmp_dir: dir} do
    scsynth_port = fake_scsynth(200)
    {:ok, probe} = :gen_udp.open(0)
    {:ok, dirt_port} = :inet.port(probe)
    :gen_udp.close(probe)

    marker = "cyclone_fake_sclang_#{System.unique_integer([:positive])}"
    # a child of the fake sclang, standing in for scsynth
    nap = "#{600 + :rand.uniform(9000)}"
    fake = Path.join(dir, marker)

    File.write!(fake, """
    #!/bin/sh
    echo "Booting server 'localhost' on address 127.0.0.1:#{scsynth_port}."
    echo "SuperDirt: listening to Tidal on port #{dirt_port}"
    sleep #{nap}
    """)

    File.chmod!(fake, 0o755)

    log =
      capture_log(fn ->
        {:ok, pid} =
          GenServer.start_link(SuperDirt,
            superdirt: :auto,
            port: dirt_port,
            sclang: fake,
            superdirt_timeout: 5
          )

        assert :sys.get_state(pid).status == :ready
        assert {_, 0} = System.cmd("pgrep", ["-f", marker])
        assert {_, 0} = System.cmd("pgrep", ["-f", "sleep #{nap}"])

        GenServer.stop(pid)
        Process.sleep(500)
        assert {_, 1} = System.cmd("pgrep", ["-f", marker])
        assert {_, 1} = System.cmd("pgrep", ["-f", "sleep #{nap}"])
      end)

    assert log =~ "SuperDirt ready"
    refute log =~ "did not confirm"
  end

  test "status and log without a managed SuperDirt" do
    assert SuperDirt.status() == :not_managed
    assert SuperDirt.log() == []
  end
end

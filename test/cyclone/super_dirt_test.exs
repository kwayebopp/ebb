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

  test "status and log without a managed SuperDirt" do
    assert SuperDirt.status() == :not_managed
    assert SuperDirt.log() == []
  end
end

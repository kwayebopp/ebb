defmodule Ebb.BinTest do
  # Where bin/ebb starts Ebb from. A stand-in for `elixir` says so and exits.
  use ExUnit.Case, async: true

  @script Path.expand("../../bin/ebb", __DIR__)
  @root Path.expand("../..", __DIR__)

  setup do
    dir = Path.join(System.tmp_dir!(), "ebb-bin-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "fake"))
    File.mkdir_p!(Path.join(dir, "my set"))
    File.write!(Path.join(dir, "my set/mix.exs"), "")
    fake = Path.join(dir, "fake/elixir")
    File.write!(fake, "#!/bin/sh\npwd -P\nprintf '%s\\n' \"$*\"\n")
    File.chmod!(fake, 0o755)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp run(dir, project, args \\ []) do
    path = Path.join(dir, "fake") <> ":" <> System.get_env("PATH")
    env = [{"PATH", path}, {"EBB_PROJECT", project}, {"EBB_NODE", nil}]
    System.cmd(@script, args, cd: dir, env: env, stderr_to_stdout: true)
  end

  defp real(path), do: path |> then(&System.cmd("pwd", ["-P"], cd: &1)) |> elem(0)

  test "without EBB_PROJECT, Ebb's own folder", %{dir: dir} do
    for unset <- [nil, ""] do
      assert {out, 0} = run(dir, unset, ["--no-compile"])
      assert String.starts_with?(out, real(@root))
      assert out =~ "--name ebb@127.0.0.1"
      assert out =~ "mix run --no-halt --no-compile"
    end
  end

  test "with EBB_PROJECT, that folder, relative to the caller or not", %{dir: dir} do
    for project <- ["my set", Path.join(dir, "my set")] do
      assert {out, 0} = run(dir, project)
      assert String.starts_with?(out, real(Path.join(dir, "my set")))
      assert out =~ "mix run --no-halt"
    end
  end

  test "says what is wrong with EBB_PROJECT", %{dir: dir} do
    assert {"ebb: EBB_PROJECT is not a folder that can be opened: nope\n", 1} = run(dir, "nope")
    assert {out, 1} = run(dir, "fake")
    assert out =~ ~r|^ebb: EBB_PROJECT has no mix.exs: .*/fake\n$|
  end
end

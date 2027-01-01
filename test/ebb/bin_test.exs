defmodule Ebb.BinTest do
  # Where bin/ebb starts Ebb from. A stand-in for `elixir` says so and exits.
  use ExUnit.Case, async: true

  @script Path.expand("../../bin/ebb", __DIR__)
  @root Path.expand("../..", __DIR__)

  setup do
    dir = Path.join(System.tmp_dir!(), "ebb-bin-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "fake"))
    File.mkdir_p!(Path.join(dir, "my set"))
    File.write!(Path.join(dir, "my set/mix.exs"), ~s|defp deps, do: [{:ebb, path: "x"}]|)
    File.mkdir_p!(Path.join(dir, "other"))
    File.write!(Path.join(dir, "other/mix.exs"), "app: :ebb,\n# {:ebb, path: 1}")
    fake = Path.join(dir, "fake/elixir")
    File.write!(fake, "#!/bin/sh\npwd -P\nprintf '%s\\n' \"$*\"\n")
    File.chmod!(fake, 0o755)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp run(dir, project, args \\ [], opts \\ []) do
    path = Path.join(dir, "fake") <> ":" <> System.get_env("PATH")
    env = [{"PATH", path}, {"EBB_PROJECT", project}, {"EBB_NODE", nil}]
    script = Keyword.get(opts, :script, @script)
    cd = Path.join(dir, Keyword.get(opts, :in, ""))
    System.cmd(script, args, cd: cd, env: env, stderr_to_stdout: true)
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
      assert out =~ "ebb: starting from "
      assert out =~ "\n" <> real(Path.join(dir, "my set"))
      assert out =~ "mix run --no-halt"
    end
  end

  test "in a project that depends on Ebb, that project", %{dir: dir} do
    assert {out, 0} = run(dir, nil, [], in: "my set")
    assert out =~ "\n" <> real(Path.join(dir, "my set"))
    # EBB_PROJECT wins, and other projects don't count
    assert {out, 0} = run(dir, "../my set", [], in: "other")
    assert out =~ "\n" <> real(Path.join(dir, "my set"))
    assert {out, 0} = run(dir, nil, [], in: "other")
    assert String.starts_with?(out, real(@root))
  end

  test "both scripts work through links", %{dir: dir} do
    for name <- ["ebb", "ebb-eval"] do
      File.ln_s!(Path.join(@root, "bin/#{name}"), Path.join(dir, "fake/#{name}-1"))
      File.ln_s!("#{name}-1", Path.join(dir, "fake/#{name}"))
    end

    assert {out, 0} = run(dir, nil, [], script: Path.join(dir, "fake/ebb"))
    assert String.starts_with?(out, real(@root))
    # with a node that doesn't exist, it gets as far as trying to reach it
    env = [{"EBB_NODE", "ebb-nobody@127.0.0.1"}]
    code = ~s(echo 1 | "#{dir}/fake/ebb-eval")
    assert {out, 2} = System.cmd("sh", ["-c", code], env: env, stderr_to_stdout: true)
    assert out =~ "could not reach ebb-nobody@127.0.0.1"
  end

  test "says what is wrong with EBB_PROJECT", %{dir: dir} do
    assert {"ebb: EBB_PROJECT is not a folder that can be opened: nope\n", 1} = run(dir, "nope")
    assert {out, 1} = run(dir, "fake")
    assert out =~ ~r|^ebb: EBB_PROJECT has no mix.exs: .*/fake\n$|
  end
end

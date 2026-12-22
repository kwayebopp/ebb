defmodule Ebb.TreeTest do
  use ExUnit.Case
  use Ebb
  alias Ebb.Tree

  defp events(tree) do
    {:ok, pat} = Tree.build(tree)

    pat
    |> first_cycle()
    |> Enum.filter(&Hap.has_onset?/1)
    |> Enum.map(&{Fraction.to_float(&1.whole.begin), &1.value})
  end

  defp same(tree, pat), do: assert(events(tree) == events_of(pat))

  defp events_of(pat),
    do:
      pat
      |> first_cycle()
      |> Enum.filter(&Hap.has_onset?/1)
      |> Enum.map(&{Fraction.to_float(&1.whole.begin), &1.value})

  defp error(tree) do
    assert {:error, msg} = Tree.build(tree)
    msg
  end

  test "strings, numbers, null and maps" do
    same("bd sd", "bd sd")
    same(1.5, pure(1.5))
    assert events(nil) == []
    same(%{"s" => "bd", "gain" => 0.8}, pure(%{s: "bd", gain: 0.8}))
    same(["s", ["pure", %{"str" => "bd*2"}]], s(pure("bd*2")))
  end

  test "the last element is the pattern" do
    same(["fast", 2, ["s", "bd sd"]], s("bd sd") |> fast(2))
    same(["lpf", 800, ["s", "bd"]], s("bd") |> lpf(800))
    same(["degrade_by", 0.5, ["s", "hh*8"]], s("hh*8") |> degrade_by(0.5))

    same(
      ["off", %{"frac" => [1, 8]}, ["add", ["n", 12]], ["n", "0 3"]],
      n("0 3") |> off(1 / 8, &add(&1, n(12)))
    )
  end

  test "constructors take all their arguments" do
    same(["stack", %{"list" => [["s", "bd"], ["s", "hh*2"]]}], stack([s("bd"), s("hh*2")]))
    same(["cat", %{"list" => ["bd", "sd"]}], cat(["bd", "sd"]))
    same(["n", "0 .. 3"], n("0 .. 3"))
  end

  test "function arguments: a name, a partial call, or a list of them" do
    same(["every", 1, ["fast", 2], ["s", "bd sd"]], s("bd sd") |> every(1, &fast(&1, 2)))
    same(["every", 1, "rev", ["s", "bd sd"]], s("bd sd") |> every(1, &rev/1))
    same(["jux", "rev", ["s", "bd sd"]], s("bd sd") |> jux(&rev/1))

    same(
      ["layer", %{"list" => ["rev", ["fast", 2]]}, ["s", "bd sd"]],
      s("bd sd") |> layer([&rev/1, &fast(&1, 2)])
    )

    same(
      ["fix", %{"s" => "bd"}, ["fast", 2], ["s", "bd sd"]],
      s("bd sd") |> fix(%{s: "bd"}, &fast(&1, 2))
    )
  end

  test "Tidal's operators, left to right" do
    same(["#", ["n", "0 3"], ["s", "x"]], n("0 3") |> set(s("x")))
    same(["+", ["n", "0 3"], ["n", 12]], n("0 3") |> add(n(12)))
  end

  test "external controls keep their names as strings" do
    same(["lpf", ["cf", "knob", 0.5], ["s", "bd"]], s("bd") |> lpf(cf("knob", 0.5)))
    same(["cs", "name", "x"], cs("name", "x"))
  end

  test "errors name the problem" do
    assert error(["fsat", 2, "bd"]) == ~s|tree: unknown function "fsat" (did you mean fast?)|

    assert error(["fast", ["s", "bd"]]) ==
             "tree: fast takes 1 argument(s) before its pattern, got 0"

    assert error(%{"s" => "bd", "wobble" => 1}) == ~s|tree: unknown control "wobble"|
    assert error(["s", "bd("]) =~ "mini:"
    assert error(["every", "x", "rev", "bd"]) =~ "tree: every:"
    assert error([1, 2]) =~ "tree: can't make a pattern from [1,2]"
    assert error(["every", 2, 3, "bd"]) =~ "tree: expected a function, got 3"
  end

  test "nothing outside the pattern functions is reachable" do
    for name <- ~w(system eval apply patternify with_query_span new query to_fun op
                   module_info __info__ signal steady),
        do: assert(error([name, "x"]) =~ "unknown function", name)

    refute Map.has_key?(Tree.functions(), "op")
  end

  test "size limits" do
    deep = Enum.reduce(1..70, "bd", fn _, t -> ["fast", 1, t] end)
    assert error(deep) =~ "nested more than 64 deep"
    wide = ["stack", %{"list" => List.duplicate("bd", 10_001)}]
    assert error(wide) =~ "more than 10000 nodes"
  end

  test "unknown strings never become atoms" do
    Tree.build(["warm_up", 1])
    Tree.build(%{"warm_up_ctrl" => 1})
    atoms = :erlang.system_info(:atom_count)

    for i <- 1..20 do
      Tree.build(["fn_#{i}", 1])
      Tree.build(%{"ctrl_#{i}" => 1})
    end

    assert :erlang.system_info(:atom_count) == atoms
  end
end

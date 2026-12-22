defmodule Ebb.ExtrasTest do
  # Expected values worked out from Tidal's Sound.Tidal.UI and Strudel's
  # controls.mjs definitions; the same cases as Plink's test/extras_test.rb.
  use ExUnit.Case, async: true
  use Ebb

  defp f(a, b), do: Fraction.new(a, b)

  # {onset, value} for each event starting in the first cycle, sorted.
  defp onsets(pat) do
    pat
    |> first_cycle()
    |> Enum.filter(&Hap.has_onset?/1)
    |> Enum.map(&{&1.whole.begin, &1.value})
    |> Enum.sort_by(fn {t, v} -> {Fraction.to_float(t), inspect(v)} end)
  end

  defp values(pat), do: pat |> first_cycle() |> Enum.map(& &1.value)

  test "echo and stut" do
    expected = [
      {f(0, 1), %{s: "bd", gain: 1.0}},
      {f(1, 8), %{s: "bd", gain: 0.5}},
      {f(1, 4), %{s: "bd", gain: 0.25}}
    ]

    assert onsets(s("bd") |> echo(3, f(1, 8), 0.5)) == expected
    assert onsets(s("bd") |> stut(3, 0.5, f(1, 8))) == expected
  end

  test "ghost" do
    ghost = %{s: "sn", gain: 0.7, end: 0.2, speed: 1.25}

    assert onsets(s("sn") |> ghost()) == [
             {f(0, 1), %{s: "sn"}},
             {f(3, 16), ghost},
             {f(5, 16), ghost}
           ]

    assert onsets(pure("a") |> ghost_with(f(1, 4), &fmap(&1, fn v -> String.upcase(v) end))) ==
             [{f(0, 1), "a"}, {f(3, 8), "A"}, {f(5, 8), "A"}]
  end

  test "chew is bite with speed" do
    pat = n("0 1 2 3") |> s("x")

    assert Enum.map(onsets(bite(pat, 4, "0 [2 1]")), &elem(&1, 0)) ==
             Enum.map(onsets(chew(pat, 4, "0 [2 1]")), &elem(&1, 0))

    assert Enum.map(onsets(chew(pat, 4, "0 [2 1]")), &elem(&1, 1).speed) == [0.5, 1.0, 1.0]
    assert Enum.map(values(chew(pat, 4, "[2 1]")), & &1.n) == [2, 1]
  end

  test "fix, unfix and contrast" do
    pat = n("0 1") |> s("bd sn")

    assert values(fix(pat, %{s: "sn"}, speed: 2)) == [
             %{n: 0, s: "bd"},
             %{n: 1, s: "sn", speed: 2}
           ]

    assert values(fix(pat, [s: "sn"], &speed(&1, 2))) == [
             %{n: 0, s: "bd"},
             %{n: 1, s: "sn", speed: 2}
           ]

    assert values(unfix(pat, %{s: "sn"}, speed: 2)) == [
             %{n: 0, s: "bd", speed: 2},
             %{n: 1, s: "sn"}
           ]

    assert values(contrast(pat, %{n: 1.0}, [crush: 3], vowel: "a")) ==
             [%{n: 0, s: "bd", vowel: "a"}, %{n: 1, s: "sn", crush: 3}]

    # a patterned matcher
    assert values(s("bd sn hh") |> fix(s("<sn hh>"), speed: 2)) ==
             [%{s: "bd"}, %{s: "sn", speed: 2}, %{s: "hh"}]
  end

  test "sew and stitch" do
    assert onsets(seq(["a", "a", "a", "a"]) |> sew("1 0", seq(["b", "b"]))) ==
             [{f(0, 1), "a"}, {f(1, 4), "a"}, {f(1, 2), "b"}]

    assert onsets(pure("a") |> stitch("1 0 1 1", pure("b"))) ==
             [{f(0, 1), "a"}, {f(1, 4), "b"}, {f(1, 2), "a"}, {f(3, 4), "a"}]

    assert onsets("x*2" |> sew("1 0", "y*2")) == [{f(0, 1), "x"}, {f(1, 2), "y"}]
  end

  test "rot" do
    abc = seq(["a", "b", "c"])
    assert values(rot(abc, 1)) == ~w(b c a)
    assert values(rot(abc, -1)) == ~w(c a b)
    assert values(abc |> rot("<1 2>") |> fast(2)) == ~w(b c a c a b)
    # gaps keep their place
    assert values(seq(["a", silence(), "b", "c"]) |> rot(1)) == ~w(b c a)
  end

  test "rolled" do
    assert onsets(n("[0,4,7]") |> rolled()) == [
             {f(0, 1), %{n: 0}},
             {f(1, 12), %{n: 4}},
             {f(1, 6), %{n: 7}}
           ]

    assert onsets(n("[0,4,7]") |> rolled_by(-0.5)) == [
             {f(0, 1), %{n: 7}},
             {f(1, 6), %{n: 4}},
             {f(1, 3), %{n: 0}}
           ]

    assert Enum.map(onsets(n("[0,4,7] [2,5]") |> rolled()), &elem(&1, 0)) ==
             [f(0, 1), f(1, 24), f(1, 12), f(1, 2), f(9, 16)]

    assert Enum.count(onsets(n("[0,4,7]") |> rolled_by(0)), &(elem(&1, 0) == f(0, 1))) == 3
  end

  test "quantise, qfloor, qceil" do
    xs = seq([0.12, 0.37, 1.9])
    assert values(quantise(xs, 4)) == [0, 0.25, 2]
    assert values(qfloor(xs, 1)) == [0, 0, 1]
    assert values(qceil(xs, 1)) == [1, 1, 2]
    # halves round to even, like Haskell's round
    assert values(quantise(seq([0.5, 1.5, 2.5]), 1)) == [0, 2, 2]
  end

  test "euclid_off rotates left like Tidal" do
    assert Enum.map(onsets(s("x") |> euclid_off(3, 8, 2)), &elem(&1, 0)) == [
             f(1, 8),
             f(1, 2),
             f(3, 4)
           ]

    assert onsets(s("x") |> euclid_off(3, 8, 2)) == onsets(s("x") |> eoff(3, 8, 2))
    assert values(s("x") |> euclid_off(3, 0, 1)) == []
  end

  test "euclid_full" do
    got = s("x") |> euclid_full(3, 8, s("y")) |> onsets() |> Enum.map_join(&elem(&1, 1).s)
    assert got == "xyyxyyxy"
  end

  test "aliases and shorthands" do
    assert first_cycle(s("x") |> somecycles(fast: 2)) ==
             first_cycle(s("x") |> some_cycles(fast: 2))

    assert first_cycle(late(cycle_choose(["a", "b"]), 1)) ==
             first_cycle(late(rand_cat(["a", "b"]), 1))

    assert first_cycle(n("[0,4,7]") |> every(1, :rolled)) == first_cycle(n("[0,4,7]") |> rolled())
    assert values(inv("1 0 1")) == [false, true, false]
  end
end

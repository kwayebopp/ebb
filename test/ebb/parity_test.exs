defmodule Ebb.ParityTest do
  # Functions ported from Plink: Ebb.Signals, Ebb.Structure, Ebb.Tonal,
  # Ebb.Sampling and the extra controls.
  use ExUnit.Case, async: true
  use Ebb

  defp ev(pat, b \\ 0, e \\ 1) do
    pat
    |> Pattern.query_arc(b, e)
    |> Enum.filter(&Hap.has_onset?/1)
    |> Enum.sort_by(&{Fraction.to_float(&1.whole.begin), inspect(&1.value)})
    |> Enum.map(&{Fraction.to_float(&1.whole.begin), &1.value})
  end

  defp vals(pat, b \\ 0, e \\ 1), do: pat |> ev(b, e) |> Enum.map(&elem(&1, 1))

  describe "signals" do
    test "bipolar signals" do
      assert sine2() |> segment(4) |> vals() |> Enum.map(&Float.round(&1, 6)) ==
               [0.0, 1.0, 0.0, -1.0]

      assert saw2() |> segment(2) |> vals() == [-1.0, 0.0]
      assert isquare() |> segment(2) |> vals() == [1.0, 0.0]
      assert itri() |> segment(4) |> vals() == [0.0, 0.5, 1.0, 0.5]
      assert "0 0.5 1" |> to_bipolar() |> vals() == [-1, 0.0, 1]
    end

    test "randomness is deterministic and in range" do
      r = perlin() |> segment(16) |> vals()
      assert Enum.all?(r, &(&1 >= 0 and &1 <= 1))
      assert perlin() |> segment(16) |> vals() == r

      assert randrun(4) |> vals() |> Enum.sort() == [0, 1, 2, 3]
      assert randrun(4) |> vals(1, 2) |> Enum.sort() == [0, 1, 2, 3]
      assert brand() |> segment(8) |> vals() |> Enum.all?(&is_boolean/1)

      assert choose(["a", "b"])
             |> segment(8)
             |> vals()
             |> MapSet.new()
             |> MapSet.subset?(MapSet.new(["a", "b"]))

      assert wchoose([["a", 1], ["b", 0]]) |> segment(8) |> vals() |> Enum.uniq() == ["a"]
    end

    test "seed changes the random numbers" do
      a = rand() |> segment(4) |> vals()
      refute rand() |> segment(4) |> seed(1) |> vals() == a
    end

    test "shuffle plays each part once a cycle" do
      assert "a b c d" |> shuffle(4) |> vals() |> Enum.sort() == ~w(a b c d)
      assert "a b c d" |> scramble(4) |> vals() |> length() == 4
    end

    test "value helpers" do
      assert "1.4 1.6 -1.5" |> round_() |> vals() == [1, 2, -2]
      assert "1.6" |> floor_() |> vals() == [1]
      assert "1.2" |> ceil_() |> vals() == [2]
      assert "-1 1" |> range2(0, 10) |> vals() == [0.0, 10.0]
      assert [_, hi] = "0 1" |> rangex(20, 2000) |> vals()
      assert_in_delta hi, 2000, 1.0e-6
    end
  end

  describe "structure" do
    test "chunk applies f to a moving quarter" do
      p = "0 1 2 3" |> chunk(4, &add(&1, 10))
      assert vals(p, 0, 1) == [10, 1, 2, 3]
      assert vals(p, 1, 2) == [0, 11, 2, 3]
      assert "0 1 2 3" |> chunk_back(4, &add(&1, 10)) |> vals(1, 2) == [0, 1, 2, 13]
    end

    test "inside, linger, brak, press" do
      assert "0 1 2 3" |> inside(2, &rev/1) |> vals() == [1, 0, 3, 2]
      assert "0 1 2 3" |> linger(0.25) |> vals() == [0, 0, 0, 0]
      assert "0 1 2 3" |> linger(-0.25) |> vals() == [3, 3, 3, 3]
      assert "a b" |> brak() |> ev(1, 2) == [{1.25, "a"}, {1.5, "b"}]
      assert "a b" |> press() |> ev() == [{0.25, "a"}, {0.75, "b"}]
    end

    test "within, ply_with, hurry, swing" do
      assert "0 1 2 3" |> within(0, 0.5, &add(&1, 10)) |> vals() == [10, 11, 2, 3]
      assert "0 1 2 3" |> within(0.25, 0.75, &add(&1, 10)) |> vals() == [0, 11, 12, 3]

      assert "0 1" |> within(0, 0.5, &fast(&1, 2)) |> ev() == [
               {0.0, 0},
               {0.25, 1},
               {0.5, 1}
             ]

      assert "0 1 2 3" |> within_(0, 0.5, &fast(&1, 2)) |> vals() == [0, 1, 0, 1, 2, 3]
      assert "0 1 2 3" |> within_(0.5, 1, &rev/1) |> vals() == [0, 1, 3, 2]
      assert "0 1 2 3" |> within_split(0.25, 0.75, &add(&1, 10)) |> vals() == [0, 11, 12, 13]
      # Strudel's: the end point is in, and a fast f spills past it
      assert "0 1" |> within_split(0, 0.5, &fast(&1, 2)) |> vals() == [0, 1, 0, 1]

      for name <- ["within_", "within_split"] do
        assert {:ok, _} = Ebb.Tree.build([name, 0, 0.5, ["fast", 2], "0 1 2 3"]), name
      end

      assert "1" |> ply_with(3, &add(&1, 1)) |> vals() == [1, 2, 3]
      assert s("bd") |> hurry(2) |> vals() == [%{s: "bd", speed: 2}, %{s: "bd", speed: 2}]

      assert "a*4" |> swing(2) |> ev() |> Enum.map(&elem(&1, 0)) == [
               0.0,
               1 / 4 + 1 / 12,
               0.5,
               3 / 4 + 1 / 12
             ]
    end

    test "restart and ribbon" do
      assert "<a b c d>" |> restart("<t ~ ~ t>") |> vals(3, 4) == ["a"]
      assert "<a b c d>" |> ribbon(1, 2) |> vals(0, 1) == ["b"]
      assert "<a b c d>" |> ribbon(1, 2) |> vals(2, 3) == ["b"]
    end

    test "arp and inhabit" do
      assert n("c'maj") |> arp("0 1 2") |> vals() == [%{n: 0}, %{n: 4}, %{n: 7}]

      assert n("c'maj") |> arp("up") |> ev() == [
               {0.0, %{n: 0}},
               {1 / 3, %{n: 4}},
               {2 / 3, %{n: 7}}
             ]

      assert n("c'maj") |> arp("down") |> vals() == [%{n: 7}, %{n: 4}, %{n: 0}]
      assert n("c'maj7") |> arp("converge") |> vals() |> Enum.map(& &1.n) == [0, 11, 4, 7]
      assert n("c'maj") |> arp("thumbup") |> vals() |> Enum.map(& &1.n) == [0, 4, 0, 7]
      assert n("c'maj") |> arp("updown") |> vals() |> Enum.map(& &1.n) == [0, 4, 7, 4]

      assert n("<c'maj e'min>") |> arp("<up down>") |> vals(1, 2) |> Enum.map(& &1.n) == [
               11,
               7,
               4
             ]

      assert {:ok, p} = Ebb.Tree.build(["arp", "up", ["n", "<c'maj e'min>"]])
      assert p |> vals() |> length() == 3

      assert "a b" |> inhabit(%{"a" => "x y", "b" => "z"}) |> ev() == [
               {0.0, "x"},
               {0.25, "y"},
               {0.5, "z"}
             ]
    end

    test "steps: take, drop, replicate, step_early, stack_left, stepalt, arrange" do
      assert "a b c d" |> take(2) |> vals() == ~w(a b)
      assert "a b c d" |> take(-1) |> vals() == ~w(d)
      assert "a b c d" |> drop(1) |> vals() == ~w(b c d)
      assert "a b" |> replicate(2) |> vals() == ~w(a b a b)
      assert "a b c d" |> step_early(1) |> vals() == ~w(b c d a)
      assert stack_left(["a b", "c d e f"]) |> ev() |> length() == 6
      assert stepalt([["a", "b"], "c"]) |> vals() == ~w(a c b c)
      assert arrange([[1, "a"], [1, "b b"]]) |> vals(1, 2) == ~w(b b)
    end

    test "euclid_legato fills the gaps" do
      assert s("x") |> euclid_legato(3, 8) |> ev() |> Enum.map(&elem(&1, 0)) == [0.0, 0.375, 0.75]
      assert "x" |> bjork([3, 8]) |> vals() |> length() == 3
    end

    test "operators" do
      assert "7 8" |> div_(2) |> vals() == [3.5, 4]
      assert "-1 5" |> mod(3) |> vals() == [2, 2]
      assert "2" |> pow(3) |> vals() == [8]
      assert "6" |> band(3) |> vals() == [2]
      assert "1 5" |> lt(3) |> vals() == [true, false]
      assert n("1 5") |> gte(3) |> vals() == [%{n: false}, %{n: true}]
      assert "a b" |> keepif("t f") |> vals() == ["a"]
    end
  end

  describe "tonal" do
    test "scale" do
      assert n("0 2 4 7") |> scale("c:major") |> vals() == [%{n: 0}, %{n: 4}, %{n: 7}, %{n: 12}]
      assert n("-1") |> scale("minor") |> vals() == [%{n: -2}]
      assert n("0") |> scale("e:minor") |> vals() == [%{n: 4}]
    end

    test "'d drops a voice and 'no leaves out a degree" do
      for {name, notes} <- [
            {"f4'm9", [-7, -4, 0, 3, 7]},
            {"f4'm9'no1", [-4, 0, 3, 7]},
            {"f4'm9'd2", [-9, -7, -4, 0, 7]},
            {"f4'm9'i'no1", [-4, 0, 3, 7]},
            {"ef4'13'no1'no5'no11'd1", [-5, 0, 1, 5]},
            # by pitch, not by place: 'i leaves the root on top
            {"c'maj'i'd1", [0, 4, 7]},
            {"c'maj'd3", [-12, 4, 7]},
            # left to right
            {"c'maj'no5'd1", [-8, 0]},
            {"c'maj'd1'i", [0, 4, 7]},
            # repeats keep their degree
            {"c'maj'5'no1", [4, 7, 16]},
            {"c'maj'o'no1", [4, 7]},
            # flattened and sharpened degrees
            {"c'm7f5'no5", [0, 3, 10]},
            {"c'7s5'no5", [0, 4, 10]},
            {"c'7f9'no9", [0, 4, 7, 10]},
            {"c'11s'no11", [0, 4, 7, 10, 14]},
            {"c'sus2'no2", [0, 7]},
            {"c'sus4'no4", [0, 7]},
            # the 9 in a dim7 is its 7th
            {"c'six'no6", [0, 4, 7]},
            {"c'dim7'no7", [0, 3, 6]},
            {"c'diminished7'no6", [0, 3, 6, 9]},
            # nothing to do
            {"c'maj'd0", [0, 4, 7]},
            {"c'maj'd4", [0, 4, 7]},
            {"c'maj'no7", [0, 4, 7]},
            {"c'maj'no8", [0, 4, 7]},
            {"c'1'no1", [0]},
            {"c'maj'd", [0, 4, 7]},
            {"c'maj'no", [0, 4, 7]},
            {"c'maj'd2x", [0, 4, 7]}
          ] do
        assert {name, Ebb.Tonal.chord(name)} == {name, notes}
      end

      assert n("f4'm9'd2")
             |> first_cycle()
             |> Enum.map(& &1.value.n)
             |> Enum.sort() == [-9, -7, -4, 0, 7]
    end

    test "chords play as stacks" do
      assert n("c'maj") |> vals() |> Enum.map(& &1.n) |> Enum.sort() == [0, 4, 7]
      assert Ebb.Tonal.chord("e'min7'ii") == [11, 14, 16, 19]
      assert Ebb.Tonal.chord("c'maj'5") == [0, 4, 7, 12, 16]
      assert Ebb.Tonal.chord("nope") == nil
    end

    test "mirror" do
      assert n("0 4 7") |> mirror() |> vals() == [%{n: 0}, %{n: -4}, %{n: -7}]
      assert n("0 4 7") |> mirror("g") |> vals() == [%{n: 14}, %{n: 10}, %{n: 7}]
    end
  end

  describe "sampling" do
    test "chop, striate, slice, splice, loop_at" do
      assert s("x") |> chop(2) |> vals() == [
               %{s: "x", begin: 0.0, end: 0.5},
               %{s: "x", begin: 0.5, end: 1.0}
             ]

      assert s("x y") |> striate(2) |> vals() |> Enum.map(& &1.begin) == [0.0, 0.0, 0.5, 0.5]

      assert s("b") |> slice(4, "0 3") |> vals() == [
               %{s: "b", begin: 0.0, end: 0.25},
               %{s: "b", begin: 0.75, end: 1.0}
             ]

      assert [%{speed: sp, unit: "c"}, _] = s("b") |> splice(4, "0 3") |> vals()
      assert_in_delta sp, 0.5, 1.0e-9
      assert s("b") |> loop_at(2) |> vals(0, 2) == [%{s: "b", speed: 0.5, unit: "c"}]
    end
  end

  test "new controls and aliases" do
    assert s("x") |> lpenv(2) |> vals() == [%{s: "x", cutoffegint: 2}]
    assert number("3") |> vals() == [%{n: 3}]
    assert up("c'maj") |> vals() |> length() == 3
    assert fshift("10") |> vals() == [%{fshift: 10}]
  end

  test "trees reach the new functions under Plink's names" do
    for {tree, want} <- [
          {["round", "1.6"], [2]},
          {["chunkback", 4, ["add", 10], "0 1 2 3"], [10, 1, 2, 3]},
          {["div", 2, "8"], [4]},
          {["when", "t", ["add", 1], "1"], [2]},
          {["inhabit", %{"a" => "x y"}, "a"], ["x", "y"]},
          {["scale", "c:major", ["n", "0 2"]], [%{n: 0}, %{n: 4}]},
          {["stack_left", %{"list" => ["a", "b c"]}], ["a", "b", "c"]},
          {["arrange", %{"list" => [%{"list" => [1, "a"]}]}], ["a"]}
        ] do
      assert {:ok, pat} = Ebb.Tree.build(tree), inspect(tree)

      assert vals(pat) |> Enum.sort_by(&inspect/1) == Enum.sort_by(want, &inspect/1),
             inspect(tree)
    end

    assert "round" in Ebb.Tree.names()
  end
end

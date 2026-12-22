defmodule Cyclone.StrudelConformanceTest do
  @moduledoc """
  Replays the cases in test/fixtures/strudel_cases.json and compares the
  haps with those real Strudel produced (test/fixtures/strudel_expected.json,
  made by test/fixtures/gen_strudel.mjs).
  """
  use ExUnit.Case, async: true

  alias Cyclone.{Hap, Pattern}

  @expected "test/fixtures/strudel_expected.json" |> File.read!() |> JSON.decode!()

  for {c, i} <- Enum.with_index(@expected), not Map.has_key?(c, "error") do
    name = c["mini"] || c["ex"]

    @tag case: c
    test "##{i} #{name}", %{case: c} do
      pat =
        if c["mini"] do
          Cyclone.Mini.parse!(c["mini"])
        else
          {pat, _} = Code.eval_string("use Cyclone\n" <> c["ex"])
          pat
        end

      actual =
        pat
        |> Pattern.query_arc(Map.get(c, "b", 0), Map.get(c, "e", 1))
        |> Enum.map(&from_hap/1)
        |> normalise()

      expected = c["haps"] |> Enum.map(&from_json/1) |> normalise()

      assert actual == expected
    end
  end

  defp from_hap(%Hap{whole: w, part: p, value: v}),
    do: {w && span(w.begin, w.end), span(p.begin, p.end), value(v)}

  defp from_json([w, [pb, pe], v]),
    do: {w && span(parse(hd(w)), parse(List.last(w))), span(parse(pb), parse(pe)), value(v)}

  defp span(b, e), do: "#{inspect(Cyclone.Fraction.new(b))} → #{inspect(Cyclone.Fraction.new(e))}"

  defp parse(s) do
    case String.split(s, "/") do
      [n] -> String.to_integer(n)
      [n, d] -> Cyclone.Fraction.new(String.to_integer(n), String.to_integer(d))
    end
  end

  # Numbers compare at 9 decimal places, so 3 == 3.0 and libm noise is ignored.
  defp value(v) when is_number(v), do: Float.round(v / 1, 9)
  defp value(v) when is_map(v), do: Map.new(v, fn {k, x} -> {to_string(k), value(x)} end)
  defp value(v) when is_list(v), do: Enum.map(v, &value/1)
  defp value(v), do: v

  defp normalise(haps), do: Enum.sort_by(haps, &inspect/1)
end

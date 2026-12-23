# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Tonal do
  @moduledoc """
  Scales, chords and melodic inversion, after Strudel's tonal package and
  Tidal's `Sound.Tidal.Scales` and `Chords`.

      n("0 2 4 <6 7>") |> scale("c:minor")
      n("<c'maj e'min7'ii>") |> arp("0 1 2 1")
      n("0 2 4") |> mirror()

  A chord is `root'name`, with optional modifiers, applied left to right.
  `n` and `note` play them as stacks.

    * `'ii` - inversions, one `i` each
    * `'o` - drop the root an octave
    * `'5` - that many notes, going up through the octaves
    * `'d2` - drop the second note from the top an octave (any number works)
    * `'no5` - leave out the fifth. The number is a chord degree: 1, 2, 3, 4,
      5, 6, 7, 9, 11 or 13. It is the note's degree in the chord as named, so
      `'i'no1` still leaves out the root.

  `'d` and `'no` change nothing if the chord has no such note, or if `'no`
  would leave it empty.
  """

  import Kernel, except: [struct: 2]
  import Ebb.Pattern
  alias Ebb.Controls

  @scales %{
    "major" => [0, 2, 4, 5, 7, 9, 11],
    "ionian" => [0, 2, 4, 5, 7, 9, 11],
    "dorian" => [0, 2, 3, 5, 7, 9, 10],
    "phrygian" => [0, 1, 3, 5, 7, 8, 10],
    "lydian" => [0, 2, 4, 6, 7, 9, 11],
    "mixolydian" => [0, 2, 4, 5, 7, 9, 10],
    "minor" => [0, 2, 3, 5, 7, 8, 10],
    "aeolian" => [0, 2, 3, 5, 7, 8, 10],
    "locrian" => [0, 1, 3, 5, 6, 8, 10],
    "harmonic_minor" => [0, 2, 3, 5, 7, 8, 11],
    "melodic_minor" => [0, 2, 3, 5, 7, 9, 11],
    "major_pentatonic" => [0, 2, 4, 7, 9],
    "minor_pentatonic" => [0, 3, 5, 7, 10],
    "pentatonic" => [0, 2, 4, 7, 9],
    "blues" => [0, 3, 5, 6, 7, 10],
    "whole" => [0, 2, 4, 6, 8, 10],
    "chromatic" => Enum.to_list(0..11),
    "ritusen" => [0, 2, 5, 7, 9],
    "egyptian" => [0, 2, 5, 7, 10],
    "hirajoshi" => [0, 2, 3, 7, 8],
    "iwato" => [0, 1, 5, 6, 10]
  }

  @chords %{
    "major" => [0, 4, 7],
    "aug" => [0, 4, 8],
    "six" => [0, 4, 7, 9],
    "six_nine" => [0, 4, 7, 9, 14],
    "major7" => [0, 4, 7, 11],
    "major9" => [0, 4, 7, 11, 14],
    "add9" => [0, 4, 7, 14],
    "major11" => [0, 4, 7, 11, 14, 17],
    "add11" => [0, 4, 7, 17],
    "major13" => [0, 4, 7, 11, 14, 21],
    "add13" => [0, 4, 7, 21],
    "dom7" => [0, 4, 7, 10],
    "dom9" => [0, 4, 7, 14],
    "dom11" => [0, 4, 7, 17],
    "dom13" => [0, 4, 7, 21],
    "seven_flat5" => [0, 4, 6, 10],
    "seven_sharp5" => [0, 4, 8, 10],
    "seven_flat9" => [0, 4, 7, 10, 13],
    "nine" => [0, 4, 7, 10, 14],
    "eleven" => [0, 4, 7, 10, 14, 17],
    "thirteen" => [0, 4, 7, 10, 14, 17, 21],
    "minor" => [0, 3, 7],
    "diminished" => [0, 3, 6],
    "minor_sharp5" => [0, 3, 8],
    "minor6" => [0, 3, 7, 9],
    "minor_six_nine" => [0, 3, 9, 7, 14],
    "minor7_flat5" => [0, 3, 6, 10],
    "minor_major7" => [0, 3, 7, 11],
    "diminished7" => [0, 3, 6, 9],
    "minor7" => [0, 3, 7, 10],
    "minor7_flat9" => [0, 3, 7, 10, 13],
    "minor7_sharp9" => [0, 3, 7, 10, 14],
    "minor9" => [0, 3, 7, 10, 14],
    "minor11" => [0, 3, 7, 10, 14, 17],
    "minor13" => [0, 3, 7, 10, 14, 17, 21],
    "one" => [0],
    "five" => [0, 7],
    "sus2" => [0, 2, 7],
    "sus4" => [0, 5, 7],
    "seven_sus2" => [0, 2, 7, 10],
    "seven_sus4" => [0, 5, 7, 10],
    "nine_sus4" => [0, 5, 7, 10, 14],
    "seven_flat10" => [0, 4, 7, 10, 15],
    "nine_sharp5" => [0, 1, 13],
    "minor9_sharp5" => [0, 1, 14],
    "seven_sharp5_flat9" => [0, 4, 8, 10, 13],
    "minor7_sharp5" => [0, 3, 8, 10],
    "eleven_sharp" => [0, 4, 7, 10, 14, 18],
    "minor11_sharp" => [0, 3, 7, 10, 14, 18]
  }

  @chord_aliases %{
    "maj" => "major",
    "M" => "major",
    "plus" => "aug",
    "sharp5" => "aug",
    "six9" => "six_nine",
    "sixby9" => "six_nine",
    "m6by9" => "minor_six_nine",
    "maj7" => "major7",
    "M7" => "major7",
    "maj9" => "major9",
    "M9" => "major9",
    "maj11" => "major11",
    "M11" => "major11",
    "maj13" => "major13",
    "M13" => "major13",
    "7" => "dom7",
    "7f5" => "seven_flat5",
    "7s5" => "seven_sharp5",
    "7f9" => "seven_flat9",
    "9" => "nine",
    "11" => "eleven",
    "13" => "thirteen",
    "min" => "minor",
    "m" => "minor",
    "dim" => "diminished",
    "mS5" => "minor_sharp5",
    "msharp5" => "minor_sharp5",
    "min6" => "minor6",
    "m6" => "minor6",
    "m69" => "minor_six_nine",
    "min69" => "minor_six_nine",
    "m7f5" => "minor7_flat5",
    "min7flat5" => "minor7_flat5",
    "mmaj7" => "minor_major7",
    "dim7" => "diminished7",
    "min7" => "minor7",
    "m7" => "minor7",
    "m7f9" => "minor7_flat9",
    "m7s9" => "minor7_sharp9",
    "min9" => "minor9",
    "m9" => "minor9",
    "min11" => "minor11",
    "m11" => "minor11",
    "min13" => "minor13",
    "m13" => "minor13",
    "1" => "one",
    "5" => "five",
    "7sus2" => "seven_sus2",
    "7sus4" => "seven_sus4",
    "9sus4" => "nine_sus4",
    "7f10" => "seven_flat10",
    "9s5" => "nine_sharp5",
    "m9s5" => "minor9_sharp5",
    "7s5f9" => "seven_sharp5_flat9",
    "m7s5" => "minor7_sharp5",
    "11s" => "eleven_sharp",
    "m11s" => "minor11_sharp"
  }

  @doc "The scale names `scale/2` knows."
  def scale_names, do: @scales |> Map.keys() |> Enum.sort()

  @doc "The chord names (with aliases) chords may use."
  def chord_names, do: (Map.keys(@chords) ++ Map.keys(@chord_aliases)) |> Enum.sort()

  @doc """
  The notes of a chord name such as `"c'maj"`, `"e'min7'ii"` or `"g'dom7'o"`,
  or `nil` if `x` isn't one.
  """
  def chord(x) when is_binary(x) do
    with [root, name | mods] <- String.split(x, "'"),
         notes when is_list(notes) <- @chords[name] || @chords[@chord_aliases[name]] do
      r = root_value(root)
      dim7? = (@chord_aliases[name] || name) == "diminished7"

      # each note keeps its degree, for 'no, however it is moved or repeated
      mods
      |> Enum.reduce(Enum.map(notes, &{&1 + r, degree(&1, dim7?)}), &chord_mod/2)
      |> Enum.map(&elem(&1, 0))
    else
      _ -> nil
    end
  end

  def chord(_), do: nil

  defp root_value(root) do
    Controls.note_value(root)
  rescue
    ArgumentError -> 0
  end

  # The chord degree of an offset from the root. The top of a dim7 is a
  # doubly flattened 7th, though it sounds like a 6th.
  defp degree(9, true), do: 7
  defp degree(0, _), do: 1
  defp degree(2, _), do: 2
  defp degree(o, _) when o in 3..4, do: 3
  defp degree(5, _), do: 4
  defp degree(o, _) when o in 6..8, do: 5
  defp degree(9, _), do: 6
  defp degree(o, _) when o in 10..11, do: 7
  defp degree(o, _) when o in 13..15, do: 9
  defp degree(o, _) when o in 17..18, do: 11
  defp degree(o, _) when o in 20..21, do: 13
  defp degree(_, _), do: nil

  defp up({note, degree}, octaves), do: {note + 12 * octaves, degree}

  defp chord_mod("d" <> n = mod, notes) do
    if mod =~ ~r/^d\d+$/, do: drop_voice(notes, String.to_integer(n)), else: notes
  end

  defp chord_mod("no" <> n = mod, notes) do
    if mod =~ ~r/^no\d+$/, do: leave_out(notes, String.to_integer(n)), else: notes
  end

  defp chord_mod(mod, notes) do
    cond do
      mod =~ ~r/^i+$/ ->
        Enum.reduce(1..String.length(mod), notes, fn _, [h | t] -> t ++ [up(h, 1)] end)

      mod == "o" and length(notes) > 2 ->
        [h | t] = notes
        [up(h, -1) | t]

      mod =~ ~r/^\d+$/ ->
        n = String.to_integer(mod)
        k = length(notes)
        for i <- 0..(n - 1)//1, do: up(Enum.at(notes, rem(i, k)), div(i, k))

      true ->
        notes
    end
  end

  defp drop_voice(notes, n) when n in 1..length(notes)//1 do
    notes
    |> Enum.sort_by(&elem(&1, 0))
    |> List.update_at(-n, &up(&1, -1))
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp drop_voice(notes, _n), do: notes

  defp leave_out(notes, degree) do
    case Enum.reject(notes, &(elem(&1, 1) == degree)) do
      [] -> notes
      rest -> rest
    end
  end

  @doc "Turns note names into numbers and chord names into stacks of them."
  def to_notes(pat) do
    pat = reify(pat)

    pat
    |> fmap(fn v ->
      case chord(v) do
        nil -> pure(Controls.note_value(v))
        notes -> stack(Enum.map(notes, &pure/1))
      end
    end)
    |> squeeze_join()
    |> set_steps(pat.steps)
  end

  @doc """
  Maps scale degrees to notes. `name` is a scale (`"minor"`), with an
  optional root (`"c:minor"`, `"eb3:dorian"`). Works on numbers and on the
  `n` or `note` of control maps.
  """
  def scale(pat, name) do
    patternify(
      pat,
      [name],
      fn p, [name] ->
        # "c:major" arrives from mini-notation as ["c", "major"]
        {root, sname} =
          case name do
            [r, s] ->
              {to_string(r), to_string(s)}

            _ ->
              case String.split(to_string(name), ":", parts: 2) do
                [r, s] -> {r, s}
                [s] -> {nil, s}
              end
          end

        steps = @scales[sname] || raise ArgumentError, "unknown scale #{inspect(name)}"
        offset = if root, do: Controls.note_value(root), else: 0
        k = length(steps)

        degree = fn v ->
          i = v |> number!() |> trunc()
          offset + Enum.at(steps, Integer.mod(i, k)) + 12 * Integer.floor_div(i, k)
        end

        fmap(p, fn
          %{note: v} = m -> %{m | note: degree.(v)}
          %{n: v} = m -> %{m | n: degree.(v)}
          %{} = m -> m
          v -> degree.(v)
        end)
      end,
      preserve_steps: true
    )
  end

  @doc """
  Melodic inversion: reflects notes around `axis` (a number or a note name,
  default 0), so intervals keep their size and change direction. Before
  `scale`, it inverts scale degrees instead.
  """
  def mirror(pat, axis \\ 0) do
    axis = if is_binary(axis), do: Controls.note_value(axis), else: axis

    pat
    |> reify()
    |> fmap(fn
      v when is_number(v) -> 2 * axis - v
      %{note: v} = m -> %{m | note: 2 * axis - number!(v)}
      %{n: v} = m -> %{m | n: 2 * axis - number!(v)}
      v -> v
    end)
  end

  @doc "Alias of `mirror/2`."
  def flip(pat, axis \\ 0), do: mirror(pat, axis)

  defp number!(v) when is_number(v), do: v
  defp number!(%Ebb.Fraction{} = v), do: Ebb.Fraction.to_number(v)

  defp number!(v) when is_binary(v) do
    case Float.parse(v) do
      {f, ""} -> if f == Float.round(f) and not String.contains?(v, "."), do: trunc(f), else: f
      _ -> raise ArgumentError, "expected a number, got #{inspect(v)}"
    end
  end

  defp number!(v), do: raise(ArgumentError, "expected a number, got #{inspect(v)}")
end

# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Controls do
  @moduledoc """
  Control functions build patterns of control maps, the values sent to
  SuperDirt.

  Each control has two forms:

      s("bd*2 sd")                    # create: %{s: "bd"}, ...
      s("bd*2 sd") |> gain("0.8 1")   # set on a pattern, structure from the left

  `s` (alias `sound`) splits `"bd:3"` into `%{s: "bd", n: 3}`. `note` and
  `n` turn note names into numbers, Tidal style: `c5` (or `c`) is 0,
  `a4` is -3, `cs5`/`c#5` is 1, `eb5` is 3.
  """

  alias Ebb.Pattern

  @numeric ~w(n note gain pan speed shape vowel cutoff resonance hcutoff hresonance bandf
    bandq room size dry orbit legato sustain attack release hold crush coarse delay
    delaytime delayfeedback lock accelerate unit squiz velocity amp channel cut
    begin loop octave detune voice midinote freq djf leslie lrate lsize phaserrate
    phaserdepth tremolorate tremolodepth distort triode krush kcutoff ring ringf
    ringdf octer octersub octersubsub waveloss binshift hbrick lbrick ccn ccv
    clhatdecay comb ctranspose cutoffegint decay degree dur enhance expression
    fadeInTime fadeTime frameRate frames fshift fshiftnote fshiftphase gate harmonic
    hatgrain hours imag lagogo lclap lclaves lclhat lcrash lfo lfocutoffint lfodelay
    lfoint lfopitchint lfoshape lfosync lhitom lkick llotom lophat lsnare midibend
    midichan midicmd miditouch minutes modwheel mtranspose nudge octaveR offset
    ophatdecay overgain overshape panorient panspan pansplay panwidth partials
    pitch1 pitch2 pitch3 polyTouch portamento progNum rate real sagogo sclap sclaves
    scram scrash seconds semitone slide smear songPtr stepsPerOctave stutterdepth
    stuttertime sustainpedal timescale timescalewin tomdecay tsdelay uid val
    vcfegint vcoegint xsdelay bank clip duration color)a

  @aliases %{
    lpf: :cutoff,
    lpq: :resonance,
    hpf: :hcutoff,
    hpq: :hresonance,
    bpf: :bandf,
    bpq: :bandq,
    sz: :size,
    dt: :delaytime,
    dfb: :delayfeedback,
    accel: :accelerate,
    ctf: :cutoff,
    res: :resonance,
    att: :attack,
    rel: :release,
    sus: :sustain,
    dec: :decay,
    vel: :velocity,
    phasr: :phaserrate,
    phasdp: :phaserdepth,
    tremr: :tremolorate,
    tremdp: :tremolodepth,
    dist: :distort,
    lpenv: :cutoffegint,
    voi: :voice,
    colour: :color
  }

  for name <- @numeric, name not in [:n, :note] do
    @doc "Control `#{name}`."
    def unquote(name)(value), do: control(unquote(name), value)
    def unquote(name)(pat, value), do: Pattern.set(pat, unquote(name)(value))
  end

  for {alias_name, name} <- @aliases, alias_name != name, alias_name not in @numeric do
    @doc "Alias of `#{name}/1`."
    def unquote(alias_name)(value), do: control(unquote(name), value)
    def unquote(alias_name)(pat, value), do: Pattern.set(pat, unquote(alias_name)(value))
  end

  @doc "Sample name, `\"bd:3\"` sets `n` too."
  def s(value), do: value |> Pattern.reify() |> Pattern.fmap(&sound_value(not_map!(:s, &1)))
  def s(pat, value), do: Pattern.set(pat, s(value))

  @doc "Alias of `s/1`."
  def sound(value),
    do: value |> Pattern.reify() |> Pattern.fmap(&sound_value(not_map!(:sound, &1)))

  def sound(pat, value), do: s(pat, value)

  @doc "Sample number or note (note names allowed)."
  def n(value), do: value |> notes(:n) |> Pattern.fmap(&%{n: &1})
  def n(pat, value), do: Pattern.set(pat, n(value))

  @doc "Note in semitones from c5 (note names allowed)."
  def note(value), do: value |> notes(:note) |> Pattern.fmap(&%{note: &1})

  def note(pat, value), do: Pattern.set(pat, note(value))

  # Note names become numbers, chord names ("c'maj") stacks of them.
  defp notes(value, name),
    do: value |> Pattern.reify() |> Pattern.fmap(&not_map!(name, &1)) |> Ebb.Tonal.to_notes()

  @doc "Alias of `n/1`."
  def number(value), do: n(value)
  def number(pat, value), do: n(pat, value)

  @doc "Alias of `note/1`."
  def up(value), do: note(value)
  def up(pat, value), do: note(pat, value)

  @doc "A generic control: `control(:cutoff, \"200 400\")`."
  def control(name, value) when is_atom(name),
    do: value |> Pattern.reify() |> Pattern.fmap(&%{name => &1})

  # `s("hh*8" |> gain(0.8))`: the controls ended up inside the argument.
  defp not_map!(name, %{} = map) do
    raise ArgumentError,
          "#{name}(...) got a control map #{inspect(map)} instead of " <>
            "#{if name in [:s, :sound], do: "sound names", else: "numbers or note names"}; " <>
            "check the parentheses"
  end

  defp not_map!(_name, v), do: v

  @known MapSet.new(@numeric ++ Map.keys(@aliases) ++ [:s, :sound, :number, :up, :end])

  @doc """
  For a control name that isn't one of Ebb's, the known name it is most
  likely a typo of, or `nil` when none is close, so custom synth
  parameters such as `:wobble` stay quiet.

      iex> Ebb.Controls.did_you_mean(:gian)
      :gain
      iex> Ebb.Controls.did_you_mean(:wobble)
      nil
  """
  def did_you_mean(name) when is_atom(name) do
    if MapSet.member?(@known, name) do
      nil
    else
      str = Atom.to_string(name)

      {best, score} =
        @known
        |> Enum.map(&{&1, String.jaro_distance(str, Atom.to_string(&1))})
        |> Enum.max_by(&elem(&1, 1))

      if score >= 0.8, do: best
    end
  end

  def did_you_mean(_), do: nil

  @doc false
  def sound_value(%{} = map), do: map
  def sound_value([name, n | _]), do: %{s: to_string(name), n: n}
  def sound_value([name]), do: %{s: to_string(name)}

  def sound_value(name) when is_binary(name) do
    case String.split(name, ":", parts: 2) do
      [s, n] ->
        case Integer.parse(n) do
          {i, ""} -> %{s: s, n: i}
          _ -> %{s: name}
        end

      _ ->
        %{s: name}
    end
  end

  def sound_value(other), do: %{s: to_string(other)}

  @doc """
  Converts a note name to semitones relative to c5. Numbers pass through.

      iex> Ebb.Controls.note_value("a4")
      -3
  """
  def note_value(v) when is_number(v), do: v

  def note_value(name) when is_binary(name) do
    case Regex.run(~r/^([a-gA-G])((?:[s#]|f|b)*)(-?\d+)?$/, name) do
      [_, letter, mods | rest] ->
        base = %{"c" => 0, "d" => 2, "e" => 4, "f" => 5, "g" => 7, "a" => 9, "b" => 11}
        semis = base[String.downcase(letter)]

        mod =
          mods
          |> String.graphemes()
          |> Enum.map(&if(&1 in ["s", "#"], do: 1, else: -1))
          |> Enum.sum()

        octave =
          case rest do
            [o] -> String.to_integer(o)
            _ -> 5
          end

        semis + mod + (octave - 5) * 12

      _ ->
        raise ArgumentError, "not a note name: #{inspect(name)}"
    end
  end
end

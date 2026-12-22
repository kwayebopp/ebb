# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.OSC do
  @moduledoc """
  Minimal OSC 1.0 encoding and decoding: messages and bundles with
  int32 (`i`), float32 (`f`), string (`s`) and blob (`b`) arguments.

  Integers encode as `i`, floats as `f`, binaries and atoms as `s`.
  Wrap a binary as `{:blob, bin}` to send it as a blob.
  """

  import Bitwise

  # Seconds between the NTP epoch (1900) and the Unix epoch (1970).
  @ntp_offset 2_208_988_800

  @doc "Encodes an OSC message."
  @spec message(String.t(), list()) :: binary()
  def message(address, args \\ []) do
    {tags, data} =
      Enum.reduce(args, {",", []}, fn arg, {tags, data} ->
        {tag, bin} = encode_arg(arg)
        {tags <> tag, [data | bin]}
      end)

    IO.iodata_to_binary([pad_string(address), pad_string(tags), data])
  end

  @doc """
  Encodes a bundle. `time` is `:immediately` or Unix time in microseconds.
  Elements are encoded messages or bundles.
  """
  @spec bundle(:immediately | integer(), [binary()]) :: binary()
  def bundle(time, elements) do
    IO.iodata_to_binary([
      pad_string("#bundle"),
      timetag(time),
      Enum.map(elements, &[<<byte_size(&1)::32>>, &1])
    ])
  end

  @doc "NTP timetag for Unix time in microseconds."
  def timetag(:immediately), do: <<0::32, 1::32>>

  def timetag(us) when is_integer(us) do
    secs = div(us, 1_000_000)
    frac = div(rem(us, 1_000_000) <<< 32, 1_000_000)
    <<secs + @ntp_offset::32, frac::32>>
  end

  @doc "Converts an NTP timetag back to Unix microseconds (`:immediately` for 1)."
  def timetag_to_us(<<0::32, 1::32>>), do: :immediately

  def timetag_to_us(<<secs::32, frac::32>>),
    do: (secs - @ntp_offset) * 1_000_000 + div(frac * 1_000_000 + (1 <<< 31), 1 <<< 32)

  defp encode_arg(i) when is_integer(i), do: {"i", <<i::signed-32>>}
  defp encode_arg(f) when is_float(f), do: {"f", <<f::float-32>>}
  defp encode_arg({:double, f}) when is_number(f), do: {"d", <<f / 1::float-64>>}
  defp encode_arg(true), do: {"T", <<>>}
  defp encode_arg(false), do: {"F", <<>>}
  defp encode_arg(nil), do: {"N", <<>>}
  defp encode_arg(%Ebb.Fraction{} = f), do: encode_arg(Ebb.Fraction.to_float(f))
  defp encode_arg(a) when is_atom(a), do: encode_arg(Atom.to_string(a))
  defp encode_arg(s) when is_binary(s), do: {"s", pad_string(s)}

  defp encode_arg({:blob, b}) when is_binary(b),
    do: {"b", [<<byte_size(b)::32>>, b, padding(byte_size(b))]}

  defp encode_arg(other), do: encode_arg(to_string(other))

  defp pad_string(s), do: [s, <<0>>, padding(byte_size(s) + 1)]

  defp padding(len) do
    case rem(len, 4) do
      0 -> <<>>
      r -> :binary.copy(<<0>>, 4 - r)
    end
  end

  @doc """
  Decodes a packet into `{:message, address, args}` or
  `{:bundle, time, elements}`.
  """
  def decode(<<"#bundle", 0, tag::binary-8, rest::binary>>),
    do: {:bundle, timetag_to_us(tag), decode_elements(rest)}

  def decode(packet) do
    {address, rest} = read_string(packet)
    {"," <> tags, rest} = read_string(rest)
    {:message, address, decode_args(String.graphemes(tags), rest)}
  end

  defp decode_elements(<<>>), do: []

  defp decode_elements(<<size::32, el::binary-size(size), rest::binary>>),
    do: [decode(el) | decode_elements(rest)]

  defp decode_args([], _), do: []
  defp decode_args(["i" | t], <<i::signed-32, rest::binary>>), do: [i | decode_args(t, rest)]
  defp decode_args(["f" | t], <<f::float-32, rest::binary>>), do: [f | decode_args(t, rest)]
  defp decode_args(["d" | t], <<f::float-64, rest::binary>>), do: [f | decode_args(t, rest)]
  defp decode_args(["h" | t], <<i::signed-64, rest::binary>>), do: [i | decode_args(t, rest)]
  defp decode_args(["T" | t], rest), do: [true | decode_args(t, rest)]
  defp decode_args(["F" | t], rest), do: [false | decode_args(t, rest)]
  defp decode_args(["N" | t], rest), do: [nil | decode_args(t, rest)]

  defp decode_args(["s" | t], rest) do
    {s, rest} = read_string(rest)
    [s | decode_args(t, rest)]
  end

  defp decode_args(["b" | t], <<size::32, b::binary-size(size), rest::binary>>) do
    skip = byte_size(padding(size))
    <<_::binary-size(^skip), rest::binary>> = rest
    [{:blob, b} | decode_args(t, rest)]
  end

  defp read_string(bin) do
    [s, _] = :binary.split(bin, <<0>>)
    total = byte_size(s) + 1 + byte_size(padding(byte_size(s) + 1))
    <<_::binary-size(^total), rest::binary>> = bin
    {s, rest}
  end
end

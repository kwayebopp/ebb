# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.Sigils do
  @moduledoc """
  `~m` parses mini-notation. Without interpolation the string is checked
  when the code is compiled, so typos fail before anything changes.

  A modifier names the control to wrap the values in:

      ~m"bd*2 sd"        # plain values
      ~m"bd*2 sd"s       # s("bd*2 sd")
      ~m"c e g"note      # note("c e g")
      ~m"0.5 1"gain      # gain("0.5 1")
  """

  defmacro sigil_m({:<<>>, _meta, [str]}, mods) when is_binary(str) do
    Ebb.Mini.ast!(str)
    wrap(quote(do: Ebb.Mini.parse!(unquote(str))), mods)
  end

  defmacro sigil_m({:<<>>, _meta, _parts} = interpolated, mods) do
    wrap(quote(do: Ebb.Mini.parse!(unquote(interpolated))), mods)
  end

  defp wrap(ast, []), do: ast

  defp wrap(ast, mods) do
    control = List.to_atom(mods)

    unless function_exported?(Ebb.Controls, control, 1) do
      raise ArgumentError, "~m: unknown control #{inspect(control)}"
    end

    quote do: Ebb.Controls.unquote(control)(unquote(ast))
  end
end

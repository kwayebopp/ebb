# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb do
  @moduledoc """
  Ebb: TidalCycles-style patterns for Elixir, after Strudel.

  `use Ebb` imports the whole live-coding vocabulary: pattern
  functions (`Ebb.Pattern`), controls (`Ebb.Controls`), the
  slots and tempo commands (`Ebb.Live`) and the `~m` sigil
  (`Ebb.Sigils`). The project's `.iex.exs` does this for you.

      use Ebb
      d1 s("bd*2 [~ sd]") |> every(3, fast: 2)
  """

  defmacro __using__(_opts) do
    quote do
      import Kernel, except: [struct: 2]
      import Ebb.Pattern
      import Ebb.Extras
      import Ebb.Signals
      import Ebb.Structure
      import Ebb.Tonal
      import Ebb.Sampling
      import Ebb.Controls
      import Ebb.Live
      import Ebb.Sigils
      alias Ebb.{Pattern, Mini, Clock, Fraction, TimeSpan, Hap, OSC}
      :ok
    end
  end
end

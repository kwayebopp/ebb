defmodule Cyclone do
  @moduledoc """
  Cyclone: TidalCycles-style patterns for Elixir, after Strudel.

  `use Cyclone` imports the whole live-coding vocabulary: pattern
  functions (`Cyclone.Pattern`), controls (`Cyclone.Controls`), the
  slots and tempo commands (`Cyclone.Live`) and the `~m` sigil
  (`Cyclone.Sigils`). The project's `.iex.exs` does this for you.

      use Cyclone
      d1 s("bd*2 [~ sd]") |> every(3, fast: 2)
  """

  defmacro __using__(_opts) do
    quote do
      import Kernel, except: [struct: 2]
      import Cyclone.Pattern
      import Cyclone.Controls
      import Cyclone.Live
      import Cyclone.Sigils
      alias Cyclone.{Pattern, Mini, Clock, Fraction, TimeSpan, Hap, OSC}
      :ok
    end
  end
end

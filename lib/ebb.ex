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
      import Ebb.Controls
      import Ebb.Live
      import Ebb.Sigils
      alias Ebb.{Pattern, Mini, Clock, Fraction, TimeSpan, Hap, OSC}
      :ok
    end
  end
end

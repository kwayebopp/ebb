# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.

defmodule Ebb.State do
  @moduledoc """
  What a pattern is queried with: a time span plus a map of controls
  (for example `:rand_seed`) that patterns can read.
  """

  alias Ebb.TimeSpan

  @enforce_keys [:span]
  defstruct [:span, controls: %{}]

  @type t :: %__MODULE__{span: TimeSpan.t(), controls: map()}

  def new(%TimeSpan{} = span, controls \\ %{}), do: %__MODULE__{span: span, controls: controls}

  def set_span(%__MODULE__{} = st, span), do: %{st | span: span}
  def with_span(%__MODULE__{} = st, fun), do: %{st | span: fun.(st.span)}

  def set_controls(%__MODULE__{} = st, controls),
    do: %{st | controls: Map.merge(st.controls, controls)}
end

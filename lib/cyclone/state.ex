defmodule Cyclone.State do
  @moduledoc """
  What a pattern is queried with: a time span plus a map of controls
  (for example `:rand_seed`) that patterns can read.
  """

  alias Cyclone.TimeSpan

  @enforce_keys [:span]
  defstruct [:span, controls: %{}]

  @type t :: %__MODULE__{span: TimeSpan.t(), controls: map()}

  def new(%TimeSpan{} = span, controls \\ %{}), do: %__MODULE__{span: span, controls: controls}

  def set_span(%__MODULE__{} = st, span), do: %{st | span: span}
  def with_span(%__MODULE__{} = st, fun), do: %{st | span: fun.(st.span)}

  def set_controls(%__MODULE__{} = st, controls),
    do: %{st | controls: Map.merge(st.controls, controls)}
end

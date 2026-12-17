defmodule TypeSafe.Image do
  @moduledoc """
  A still PNG or JPEG file in memory, built with `TypeSafe.image/2`.

  Pass images in the `:assets` option of `TypeSafe.system_one/2`. Use the map
  key as a reference in the request. The client checks the declared format
  and byte limits. The service verifies image contents and dimensions.
  """
  @derive {Inspect, only: [:format]}
  @enforce_keys [:data, :format]
  defstruct [:data, :format]

  @type format :: :png | :jpeg | :jpg
  @type t :: %__MODULE__{data: binary(), format: format()}
end

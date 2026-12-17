defmodule TypeSafe.Image do
  @moduledoc """
  A still PNG or JPEG file in memory, built with `TypeSafe.image/2`.

  Save the [sample PNG](guides/models-and-images.md#send-images) in your working
  directory as `red-square.png`. Read the file as bytes and give it a reference. Use the reference both
  in the state and as a key in `:assets` when calling `TypeSafe.system_one/2`.

  ```elixir
  ref = Base.url_encode64(:crypto.strong_rand_bytes(18))
  photo = TypeSafe.image(File.read!("red-square.png"), :png)
  state = %{photo: ref}
  assets = %{ref => photo}
  ```

  Pass the same raw bytes for multipart and base64 JSON uploads. The client
  checks the declared format and byte limits and handles encoding. The
  service verifies the contents and dimensions. See [send images](guides/models-and-images.md#send-images)
  for the complete request.
  """
  @derive {Inspect, only: [:format]}
  @enforce_keys [:data, :format]
  defstruct [:data, :format]

  @type format :: :png | :jpeg | :jpg
  @type t :: %__MODULE__{data: binary(), format: format()}
end

defmodule TypeSafe.Assets do
  @moduledoc false

  alias TypeSafe.{Error, Image}

  @file_limit 16 * 1024 * 1024
  @body_limit 32 * 1024 * 1024

  def prepare(opts, state, questions) do
    case Keyword.fetch(opts, :assets) do
      :error ->
        if Keyword.has_key?(opts, :asset_encoding), do: invalid(), else: {:ok, nil}

      {:ok, assets} ->
        encoding = Keyword.get(opts, :asset_encoding, :multipart)
        prepare(assets, encoding, state, questions)
    end
  end

  defp prepare(assets, encoding, state, questions)
       when is_non_struct_map(assets) and map_size(assets) > 0 and encoding in [:json, :multipart] do
    if Enum.all?(assets, &valid?/1) and within_limits?(assets, encoding) and
         referenced?(assets, state, questions) do
      {:ok, encode(assets, encoding)}
    else
      invalid()
    end
  end

  defp prepare(_assets, _encoding, _state, _questions), do: invalid()

  defp valid?({key, %Image{format: format, data: data}})
       when is_binary(key) and byte_size(key) in 1..1024 and
              format in [:png, :jpeg, :jpg] and is_binary(data) and
              byte_size(data) in 1..@file_limit,
       do: String.valid?(key) and String.trim(key) != ""

  defp valid?(_entry), do: false

  # Reject oversized files before allocating base64. Request checks the full
  # serialized size, including the actual model ID and multipart framing.
  defp within_limits?(assets, encoding) do
    {keys, files} =
      Enum.reduce(assets, {0, 0}, fn {key, image}, {keys, files} ->
        size = byte_size(image.data)
        bytes = if encoding == :json, do: 4 * div(size + 2, 3), else: size
        {keys + byte_size(key), files + bytes}
      end)

    keys <= 65_536 and files < @body_limit
  end

  # Check the serialized values so custom JSON encoders and escaped strings
  # work too. Never match question IDs, type tags, labels or other map keys.
  defp referenced?(assets, state, questions) do
    pattern = :binary.compile_pattern(Map.keys(assets))
    values = state |> IO.iodata_to_binary() |> JSON.decode!()
    remaining = unused(values, assets, pattern)

    questions
    |> JSON.decode!()
    |> Map.values()
    |> Enum.reduce(remaining, fn question, acc ->
      unused([question["instructions"], question["criteria"]], acc, pattern)
    end)
    |> map_size() == 0
  end

  defp unused(_value, remaining, _pattern) when map_size(remaining) == 0, do: remaining

  defp unused(value, remaining, pattern) when is_binary(value) do
    case :binary.match(value, pattern) do
      {start, length} ->
        rest = start + length
        key = binary_part(value, start, length)

        unused(
          binary_part(value, rest, byte_size(value) - rest),
          Map.delete(remaining, key),
          pattern
        )

      :nomatch ->
        remaining
    end
  end

  defp unused(value, remaining, pattern) when is_map(value),
    do: unused(Map.values(value), remaining, pattern)

  defp unused(value, remaining, pattern) when is_list(value),
    do: Enum.reduce(value, remaining, &unused(&1, &2, pattern))

  defp unused(_value, remaining, _pattern), do: remaining

  defp encode(assets, :json) do
    entries =
      Map.new(assets, fn {key, image} ->
        {key, %{type: "image", format: image.format, data_base64: Base.encode64(image.data)}}
      end)

    %{json: JSON.encode_to_iodata!(entries), parts: [], content_type: "application/json"}
  end

  defp encode(assets, :multipart) do
    boundary = Base.url_encode64(:crypto.strong_rand_bytes(24))

    {entries, parts} =
      assets
      |> Enum.with_index()
      |> Enum.map(fn {{key, image}, index} ->
        name = "image-#{index}"
        type = if image.format == :png, do: "image/png", else: "image/jpeg"
        entry = {key, %{type: "image", part: name}}
        {entry, part(boundary, name, type, image.data)}
      end)
      |> Enum.unzip()

    %{
      json: JSON.encode_to_iodata!(Map.new(entries)),
      parts: parts,
      boundary: boundary,
      content_type: "multipart/form-data; boundary=" <> boundary
    }
  end

  def wrap(%{boundary: boundary, parts: parts}, json) do
    [part(boundary, "request", "application/json", json), parts, "--", boundary, "--\r\n"]
  end

  def wrap(_assets, json), do: json

  defp part(boundary, name, type, data) do
    [
      "--",
      boundary,
      "\r\nContent-Disposition: form-data; name=\"",
      name,
      if(name == "request", do: "\"\r\n", else: "\"; filename=\"#{name}\"\r\n"),
      "Content-Type: ",
      type,
      "\r\n\r\n",
      data,
      "\r\n"
    ]
  end

  defp invalid, do: {:error, Error.new(:validation, "Invalid or unreferenced image assets")}
end

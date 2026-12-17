defmodule TypeSafe.Request do
  @moduledoc false
  alias TypeSafe.{Assets, Error, Question, Retry}

  @options [:state, :questions, :model, :timeout, :retry, :long_context, :assets, :asset_encoding]
  @body_limit 32 * 1024 * 1024

  def list_models do
    %{
      schema: :models,
      timeout: nil,
      retry: nil,
      started: System.monotonic_time(:millisecond),
      method: "GET",
      path: "/v1/models",
      headers: [],
      body: nil
    }
  end

  @spec prepare(term()) :: {:ok, map()} | {:error, Error.t()}
  def prepare(opts) when is_list(opts) do
    with :ok <- options(opts),
         {:ok, questions} <- Question.to_wire(Keyword.get(opts, :questions)),
         {:ok, state} <- state(opts),
         {:ok, retry} <- retry(Keyword.get(opts, :retry)) do
      prepare(opts, state, questions, retry)
    end
  rescue
    Protocol.UndefinedError -> invalid()
    ArgumentError -> invalid()
  catch
    # OTP JSON raises these for raw bytes in UTF-8 request fields.
    :error, {:invalid_byte, _byte} -> invalid()
    :error, :unexpected_end -> invalid()
  end

  def prepare(_opts), do: invalid()

  defp prepare(opts, state, questions, retry) do
    state = JSON.encode_to_iodata!(state)
    encoded = JSON.encode!(questions)
    box = Enum.any?(questions, fn {_key, question} -> question.type == "box" end)

    with :ok <- validate_box(box, opts[:assets], opts[:model]),
         {:ok, assets} <- Assets.prepare(opts, state, encoded) do
      {:ok,
       %{
         state: state,
         questions: encoded,
         schema: questions,
         model: opts[:model],
         assets: assets,
         box: box,
         headers: feature_headers(assets, opts[:long_context]),
         timeout: opts[:timeout],
         retry: retry,
         started: System.monotonic_time(:millisecond)
       }}
    end
  end

  defp validate_box(true, nil, _model),
    do: {:error, Error.new(:validation, "Box requires a referenced image")}

  defp validate_box(true, _assets, "jev-1.13.0"),
    do: {:error, Error.new(:validation, "Box requires Jev 1.14 or later")}

  defp validate_box(_box, _assets, _model), do: :ok

  defp feature_headers(assets, long_context) do
    headers = if assets, do: [{"typesafe-danger-zone-images", "true"}], else: []
    if long_context, do: [{"typesafe-danger-zone-long-context", "true"} | headers], else: headers
  end

  @spec body(map(), String.t()) :: iodata()
  def body(request, model) do
    assets = request.assets

    json = [
      "{\"state\":",
      request.state,
      ",\"questions\":",
      request.questions,
      ",\"model\":",
      JSON.encode_to_iodata!(request.model || model),
      if(assets, do: [",\"assets\":", assets.json], else: []),
      "}"
    ]

    Assets.wrap(assets, json)
  end

  # The old pool may already have selected a worker when code changes.
  # It expects a bare map and applied no size limit to text requests.
  @spec encode_body(map(), String.t()) :: map() | {:ok, map()} | {:error, Error.t()}
  def encode_body(%{state: _} = request, model) when not is_map_key(request, :assets) do
    {:ok, input} = encode_body(request, model, :custom)
    input
  end

  def encode_body(request, model), do: encode_body(request, model, :typesafe)

  @spec encode_body(map(), String.t(), :typesafe | :custom) :: {:ok, map()} | {:error, Error.t()}
  def encode_body(%{method: "GET"} = request, _model, _endpoint), do: {:ok, request}

  # A caller may have completed prepare/1 under 0.1.1 before code was replaced.
  def encode_body(request, model, endpoint) when not is_map_key(request, :assets) do
    encode_body(Map.merge(request, %{assets: nil, box: false, headers: []}), model, endpoint)
  end

  def encode_body(request, model, endpoint) do
    with :ok <- validate_box(request.box, request.assets, request.model || model) do
      body = body(request, model)
      size = IO.iodata_length(body)
      encode_post(request, body, size, endpoint)
    end
  end

  defp encode_post(request, _body, size, endpoint)
       when size > @body_limit and (endpoint == :typesafe or not is_nil(request.assets)),
       do: {:error, Error.new(:validation, "Request body exceeds 32 MiB")}

  defp encode_post(request, body, _size, _endpoint) do
    type = if request.assets, do: request.assets.content_type, else: "application/json"
    {:ok, post(request, IO.iodata_to_binary(body), type, request.headers)}
  end

  # Old queued requests and retries already contain the final JSON bytes.
  # Preserve them and the original deadline instead of preparing a new call.
  @spec for_submission(map()) :: map()
  def for_submission(%{method: _} = input), do: input

  def for_submission(%{body: body} = input),
    do: post(input, body, "application/json", [])

  defp post(request, body, type, feature_headers) do
    headers = [
      {"content-type", type},
      {"content-length", Integer.to_string(byte_size(body))} | feature_headers
    ]

    %{
      method: "POST",
      path: "/v1/systemone",
      headers: headers,
      body: body,
      timeout: request.timeout,
      retry: request.retry,
      started: request.started
    }
  end

  defp options(opts) do
    if Keyword.keyword?(opts) and Enum.all?(Keyword.keys(opts), &(&1 in @options)) and
         model?(opts[:model]) and is_boolean(Keyword.get(opts, :long_context, false)) and
         timeout?(opts[:timeout]) do
      :ok
    else
      invalid()
    end
  end

  defp timeout?(value), do: is_nil(value) or (is_integer(value) and value > 0)
  defp model?(nil), do: true
  defp model?(model), do: is_binary(model) and model != "" and String.valid?(model)

  defp state(opts) do
    case Keyword.fetch(opts, :state) do
      {:ok, value} when is_binary(value) or is_map(value) or is_list(value) -> {:ok, value}
      _other -> invalid()
    end
  end

  defp retry(nil), do: {:ok, nil}
  defp retry(value), do: Retry.new(value)
  defp invalid, do: {:error, Error.new(:validation, "Invalid request options or JSON input")}
end

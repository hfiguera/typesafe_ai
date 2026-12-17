defmodule TypeSafe.Client do
  @moduledoc """
  Starts and manages the connections your application uses to call TypeSafe AI.

  ## Start once and reuse

  In a Mix application, follow [the supervision setup](guides/getting-started.md#2-start-one-client-with-your-application).
  It reads the key in `config/runtime.exs` and sets `:typesafe` to `:disabled`
  in tests. With that configuration in place, build the client children in
  `MyApp.Application.start/2`.

  ```elixir
  typesafe_children =
    case Application.fetch_env!(:my_app, :typesafe) do
      :disabled -> []
      options -> [{TypeSafe.Client, Keyword.put(options, :name, MyApp.TypeSafe)}]
    end

  children = typesafe_children
  ```

  Keep your other children in the list and pass it to the existing supervisor.
  For a standalone session, follow [the IEx setup](guides/getting-started.md#standalone-setup).

  Use `MyApp.TypeSafe` as the first argument to `TypeSafe.system_one/2`
  or `TypeSafe.list_models/1`. The first request opens a connection and
  authenticates with the service. Starting the client only checks local
  configuration.

  ## Which settings should I change?

  | If you need to… | Start with |
  | --- | --- |
  | Use a specific model for every call | Set `:model` on the client. Override it on individual evaluations as needed. |
  | Limit time spent waiting | Choose `:timeout` for the entire request, including retries. Use `:connect_timeout` to bound connection setup. |
  | Limit work waiting in the client | Lower `:max_queue` and handle `:overloaded`. |
  | Process more inputs at once | [Limit caller concurrency](guides/configuration.md#bound-concurrent-work) and measure before increasing `:pool_size`. |
  | Use two API keys | [Start two named clients](guides/configuration.md#multiple-clients) with distinct child IDs. |

  See `start_link/1` for all options and defaults.

  ## What happens during a request?

  The default client reuses one connection. HTTP/1 handles one request at
  a time. HTTP/2 can run several at once, up to the lower of the server's
  stream limit and `:max_concurrency`. A pool gives each worker its own
  connection and queue. See [performance and capacity](guides/performance.md).

  The worker buffers the response up to `:max_response_bytes`, then releases
  the slot. The caller decodes and validates the answer, checking the deadline
  before and after decoding. Bound the number of callers to keep memory use
  predictable.

  If the caller exits, the client cancels its pending work. This closes an
  HTTP/1 connection or resets the affected HTTP/2 stream. Later calls reconnect
  as needed. The service may already have processed a request when a connection
  fails. Read `TypeSafe.Retry` before enabling transport retries.
  """
  use GenServer

  alias TypeSafe.{Config, Connection, Error, Model, Pool, Request, Response, Retry}

  # Use fewer upload steps for modest buffered bodies. Larger uploads retain
  # the smaller send budget so other streams can make progress.
  # Mint splits each send into legal protocol frames.
  @buffered_upload_bytes 131_072
  @buffered_upload_chunk_bytes 65_536
  @upload_chunk_bytes 16_384

  @doc """
  Starts a client linked to the caller, usually through a supervisor.

  For the full setup, follow [standalone IEx](guides/getting-started.md#standalone-setup).
  If you already have the library loaded and `TYPESAFE_API_KEY` set, start
  the client below. If it is running, skip straight to the model lookup.

  ```elixir
  {:ok, _pid} =
    TypeSafe.Client.start_link(name: MyApp.TypeSafe, api_key: System.fetch_env!("TYPESAFE_API_KEY"))
  ```

  The following authenticated call checks that the service accepts the key.

  ```elixir
  TypeSafe.list_models(MyApp.TypeSafe)
  ```

  A second start with the same name returns `{:error, {:already_started, pid}}`.
  Reuse that client for subsequent requests. To check which PID owns the
  name, call `Process.whereis(MyApp.TypeSafe)`. A result of `nil` means
  the client is not running on this node.

  ## Unnamed clients

  A script can omit `:name` and keep the PID from `{:ok, pid}`. Pass that PID
  to each call, for example `TypeSafe.list_models(pid)`. An unnamed client
  cannot be reached through `MyApp.TypeSafe`.

  ## Options

  | Option | Default | Description |
  | --- | --- | --- |
  | `:api_key` | Required | Non-empty binary; CR, LF, and NUL are rejected |
  | `:name` | Unnamed | A `GenServer` registration name |
  | `:base_url` | `"https://api.typesafe.ai"` | HTTP(S) endpoint root, optionally with a path prefix |
  | `:model` | `"jev-latest"` | Non-empty UTF-8 model identifier |
  | `:timeout` | `30_000` | Positive overall deadline, in milliseconds |
  | `:connect_timeout` | `5_000` | Positive connection timeout, in milliseconds |
  | `:pool_size` | `1` | Positive number of independent connection workers |
  | `:max_concurrency` | `10` | Positive maximum number of HTTP/2 streams per connection |
  | `:max_queue` | `100` | Non-negative number of additional outstanding slots per connection |
  | `:max_response_bytes` | `8_388_608` | Positive response body limit in bytes |
  | `:protocols` | `[:http1, :http2]` | Either or both protocols, without duplicates |
  | `:transport_opts` | `[]` | TLS options: `:cacerts`, `:cacertfile`, `:versions` |
  | `:retry` | `[]` | Keyword options or a `TypeSafe.Retry` struct |

  Unknown options are rejected. `:base_url` must not contain credentials, a query,
  or a fragment. Requests append `/v1/systemone` or `/v1/models` to its optional path prefix.
  HTTPS verifies the certificate and hostname using OTP's CA store, or the
  supplied certificates. Verification cannot be disabled through these options.

  Returns `{:ok, pid}` on startup. Invalid client configuration returns
  `{:error, %TypeSafe.Error{kind: :configuration}}` with a safe description.
  Process registration failures follow normal `GenServer.start_link/3` behavior.

  ## Examples

      iex> {:error, error} = TypeSafe.Client.start_link(api_key: "")
      iex> error.kind
      :configuration
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    with {:ok, config} <- Config.new(opts) do
      start_configured(config)
    end
  end

  defp start_configured(%{pool_size: 1} = config) do
    GenServer.start_link(__MODULE__, config, if(config.name, do: [name: config.name], else: []))
  end

  defp start_configured(config), do: Pool.start_link(config)

  @doc false
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    pooled = Keyword.get(opts, :pool_size, 1) != 1

    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      type: if(pooled, do: :supervisor, else: :worker),
      shutdown: if(pooled, do: :infinity, else: 5_000)
    }
  end

  @doc false
  @spec evaluate(GenServer.server(), map()) ::
          {:ok, Response.t() | [Model.t()]} | {:error, Error.t()}
  def evaluate(client, request) do
    case Pool.evaluate(client, Map.delete(request, :schema)) do
      {:decode, body, deadline, id, attempts} ->
        result = decode(body, request.schema, deadline)
        emit_stop(request.started, attempts, id, result)
        result

      result ->
        result
    end
  catch
    :exit, _reason -> {:error, Error.new(:unavailable, "Client is unavailable")}
  end

  @impl true
  def init({config, pool, routing}) do
    Pool.register(pool, routing, config)
    init(config)
  end

  def init(config) do
    Pool.register(self(), {:connection, config.model}, config)

    {:ok,
     %{
       config: config,
       conn: nil,
       transport_generation: nil,
       connector: nil,
       requests: %{},
       refs: %{},
       uploads: MapSet.new(),
       queue: :queue.new()
     }}
  end

  @impl true
  def code_change(_old_version, state, _extra), do: {:ok, check_transport(state)}

  # A dependency can be replaced without a Client code_change/3 callback,
  # including between the first and subsequent messages on a live socket.
  defp check_transport(%{conn: nil} = state), do: state

  defp check_transport(state) do
    generation = Connection.generation(state.conn)

    cond do
      Map.get(state, :transport_generation) == generation -> state
      Connection.compatible?(state.conn) -> Map.put(state, :transport_generation, generation)
      true -> retire_transport(state)
    end
  end

  # An operation may also return normally across a load. Discard its result
  # before processing events or applying the ordinary transport retry policy.
  defp transport(%{conn: conn, transport_generation: generation}, operation) do
    result = Connection.run(conn, operation)

    if generation == Connection.generation(conn) or Connection.compatible?(conn),
      do: result,
      else: :stale
  end

  defp retire_transport(state, submitting \\ []) do
    Connection.discard(state.conn, state.config)

    # A request interrupted inside Mint.HTTP.request/5 can be on the wire
    # without a returned stream ref. Never replay it or any existing stream.
    error = Error.new(:transport, "Transport upgraded; evaluation may have been processed")

    (submitting ++ Map.values(state.refs))
    |> Enum.reduce(%{state | conn: nil}, &finish(&2, &1, {:error, error}))
    |> pump()
  end

  @impl true
  def handle_call(message, from, state), do: call(message, from, check_transport(state))

  defp call({:upgrade_route, key}, _from, state) do
    {:reply, Pool.upgrade_route(key, state.config), state}
  end

  defp call({:evaluate, request}, from, state) do
    capacity = limit(state) + state.config.max_queue

    if map_size(state.requests) < capacity do
      {:noreply, state |> enqueue(request, from) |> pump()}
    else
      {:reply, {:error, Error.new(:overloaded, "Client queue is full")}, state}
    end
  end

  @impl true
  def handle_info(message, state), do: info(message, check_transport(state))

  defp info(:typesafe_upgraded, state), do: {:noreply, state}

  defp info({:typesafe_connected, pid, result}, %{connector: {pid, monitor}} = state) do
    Process.demonitor(monitor, [:flush])
    state = %{state | connector: nil}

    case activate(result, state.config) do
      {:ok, conn, generation} ->
        state = Map.put(state, :transport_generation, generation)
        {:noreply, pump(%{state | conn: conn})}

      :stale ->
        {:noreply, pump(state)}

      {:error, _reason} ->
        {:noreply, fail_waiting(state)}
    end
  end

  defp info({:typesafe_connected, _pid, {:ok, conn}}, state) do
    close(conn, state.config)
    {:noreply, state}
  end

  defp info({:typesafe_connected, _pid, _result}, state), do: {:noreply, state}

  defp info({:deadline, id}, state) do
    {:noreply,
     state |> abandon(id, {:error, Error.new(:timeout, "Request deadline exceeded")}) |> pump()}
  end

  defp info({:retry, id}, state) do
    case state.requests[id] do
      %{phase: :backoff} = request ->
        state = put_in(state.requests[id], %{request | phase: :queued, retry_timer: nil})
        {:noreply, pump(%{state | queue: :queue.in(id, state.queue)})}

      _other ->
        {:noreply, state}
    end
  end

  defp info({:upload, id}, state) do
    case state.requests[id] do
      %{phase: :inflight} ->
        state = put_in(state.requests[id].upload_scheduled, false)
        {:noreply, state |> upload(id) |> pump()}

      _other ->
        {:noreply, state}
    end
  end

  defp info(
         {:DOWN, monitor, :process, _pid, _reason},
         %{connector: {_worker, monitor}} = state
       ) do
    {:noreply, fail_waiting(%{state | connector: nil})}
  end

  defp info({:DOWN, monitor, :process, _pid, _reason}, state) do
    case Enum.find(state.requests, fn {_id, r} -> r.monitor == monitor end) do
      {id, _request} -> {:noreply, state |> abandon(id, :caller_down) |> pump()}
      nil -> {:noreply, state}
    end
  end

  defp info(message, %{conn: conn} = state) when not is_nil(conn) do
    case transport(state, &Connection.stream(&1, message)) do
      :stale ->
        {:noreply, retire_transport(state)}

      :unknown ->
        {:noreply, state}

      {:ok, conn, events} ->
        {:noreply, state |> Map.put(:conn, conn) |> events(events) |> pump()}

      {:error, conn, _reason, events} ->
        {:noreply, state |> Map.put(:conn, conn) |> events(events) |> disconnect() |> pump()}
    end
  end

  defp info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    close(state.conn, state.config)
    stop_connector(state.connector)

    Enum.each(Map.keys(state.requests), fn id ->
      finish(state, id, {:error, Error.new(:unavailable, "Client stopped")})
    end)

    :ok
  end

  @impl true
  def format_status(status) do
    Map.new(status, fn
      {:state, state} ->
        {:state, %{pending: map_size(state.requests), connected: not is_nil(state.conn)}}

      {key, _value} when key in [:message, :log, :reason] ->
        {key, :redacted}

      other ->
        other
    end)
  end

  defp enqueue(state, request, from) do
    id = make_ref()
    deadline = request.started + (request.timeout || state.config.timeout)
    timer = Process.send_after(self(), {:deadline, id}, max(deadline - now(), 0))

    r = %{
      input: request,
      from: from,
      monitor: Process.monitor(elem(from, 0)),
      timer: timer,
      retry_timer: nil,
      deadline: deadline,
      phase: :queued,
      attempt: 0,
      ref: nil,
      status: nil,
      headers: [],
      chunks: [],
      bytes: 0,
      upload: nil,
      upload_scheduled: false,
      retry: request.retry || state.config.retry
    }

    emit(:start, %{system_time: System.system_time()}, %{request_id: id})
    %{state | requests: Map.put(state.requests, id, r), queue: :queue.in(id, state.queue)}
  end

  defp pump(%{requests: requests} = state) when map_size(requests) == 0 do
    stop_connector(state.connector)
    %{state | connector: nil, queue: :queue.new()}
  end

  defp pump(%{conn: nil, connector: nil} = state) do
    if :queue.is_empty(state.queue),
      do: state,
      else: %{state | connector: Connection.start(state.config, self())}
  end

  defp pump(%{conn: nil} = state), do: state

  defp pump(state) do
    cond do
      Mint.HTTP.open?(state.conn, :write) ->
        state |> flush_uploads() |> dispatch()

      Mint.HTTP.open?(state.conn, :read) and map_size(state.refs) > 0 ->
        flush_uploads(state)

      true ->
        state |> disconnect() |> pump()
    end
  end

  defp dispatch(%{conn: nil} = state), do: pump(state)

  defp dispatch(state) do
    if not :queue.is_empty(state.queue) and map_size(state.refs) < limit(state) do
      # A synchronous telemetry handler or an earlier stream in this very
      # callback may have spanned the upgrade. Keep unsent work in the queue.
      next(check_transport(state))
    else
      state
    end
  end

  defp next(%{conn: nil} = state), do: state

  defp next(state) do
    current_time = now()

    case :queue.out(state.queue) do
      {:empty, _queue} ->
        state

      {{:value, id}, queue} ->
        state = %{state | queue: queue}

        case state.requests[id] do
          nil ->
            dispatch(state)

          %{deadline: deadline} when deadline <= current_time ->
            state
            |> finish(id, {:error, Error.new(:timeout, "Request deadline exceeded")})
            |> dispatch()

          request ->
            state |> submit(id, request) |> dispatch()
        end
    end
  end

  defp submit(state, id, request) do
    input = Request.for_submission(request.input)
    path = String.trim_trailing(state.config.uri.path || "", "/") <> input.path

    headers = [
      {"authorization", "Bearer " <> state.config.api_key},
      {"accept", "application/json"} | input.headers
    ]

    mode = if input.body, do: :stream, else: nil

    request = %{request | attempt: request.attempt + 1, phase: :inflight}
    state = put_in(state.requests[id], request)

    case transport(state, &Mint.HTTP.request(&1, input.method, path, headers, mode)) do
      :stale ->
        retire_transport(state, [id])

      {:ok, conn, ref} ->
        state = %{state | conn: conn, refs: Map.put(state.refs, ref, id)}
        state = put_in(state.requests[id], %{request | ref: ref, upload: input.body})

        if input.body do
          upload(%{state | uploads: MapSet.put(state.uploads, id)}, id)
        else
          state
        end

      {:error, conn, _reason} ->
        state |> Map.put(:conn, conn) |> transport_failure(id) |> disconnect()
    end
  end

  defp flush_uploads(state) do
    Enum.reduce(state.uploads, state, &upload(&2, &1))
  end

  defp upload(%{conn: nil} = state, _id), do: state

  defp upload(state, id) do
    current_time = now()

    case state.requests[id] do
      %{deadline: deadline} when deadline <= current_time ->
        abandon(state, id, {:error, Error.new(:timeout, "Request deadline exceeded")})

      # A final HTTP/1 response can span several socket messages. Stop
      # writing while the response drains, but continue after a 1xx.
      %{status: status} when is_struct(state.conn, Mint.HTTP1) and status in 200..999 ->
        state

      %{upload: body, ref: ref, upload_scheduled: false, input: %{body: original}}
      when is_binary(body) ->
        upload_chunk(state, id, ref, body, original)

      _other ->
        state
    end
  end

  defp upload_chunk(state, id, ref, body, original) do
    budget =
      if byte_size(original) <= @buffered_upload_bytes,
        do: @buffered_upload_chunk_bytes,
        else: @upload_chunk_bytes

    case transport(state, &Connection.body_window(&1, ref)) do
      :stale -> retire_transport(state)
      window -> send_chunk(state, id, body, max(0, min(byte_size(body), min(window, budget))))
    end
  end

  defp send_chunk(state, _id, body, 0) when body != "", do: state

  defp send_chunk(state, id, body, size) do
    chunk = binary_part(body, 0, size)
    rest = binary_part(body, size, byte_size(body) - size)
    data = if body == "", do: :eof, else: chunk

    case transport(state, &Connection.stream_body(&1, state.requests[id].ref, data)) do
      :stale ->
        retire_transport(state)

      {:ok, conn} ->
        state = %{state | conn: conn}
        state = put_in(state.requests[id].upload, if(data == :eof, do: nil, else: rest))

        cond do
          data == :eof ->
            %{state | uploads: MapSet.delete(state.uploads, id)}

          rest == "" ->
            # Mint HTTP/1 cannot parse the response until it receives :eof.
            # Finalize before yielding, since the server now has the full body.
            upload(state, id)

          true ->
            send(self(), {:upload, id})
            put_in(state.requests[id].upload_scheduled, true)
        end

      {:error, conn, _reason} ->
        state |> Map.put(:conn, conn) |> disconnect()
    end
  end

  defp events(state, events), do: Enum.reduce(events, state, &event/2)

  defp event(event, state) do
    ref = elem(event, 1)

    case state.refs[ref] do
      nil -> state
      id -> response_event(event, id, state)
    end
  end

  defp response_event({:status, _ref, status}, id, state),
    do: put_in(state.requests[id].status, status)

  defp response_event({:headers, _ref, headers}, id, state),
    do: update_in(state.requests[id].headers, &(&1 ++ headers))

  defp response_event({:data, _ref, chunk}, id, state) do
    r = state.requests[id]

    if r.bytes + byte_size(chunk) <= state.config.max_response_bytes do
      put_in(state.requests[id], %{
        r
        | chunks: [chunk | r.chunks],
          bytes: r.bytes + byte_size(chunk)
      })
    else
      abandon(state, id, {:error, Error.new(:invalid_response, "Response exceeds size limit")})
    end
  end

  defp response_event({:done, ref}, id, state) do
    r = state.requests[id]
    state = %{state | refs: Map.delete(state.refs, ref)}
    state = put_in(state.requests[id].ref, nil)

    # The peer has replied before we finished the declared request body.
    # Its socket cannot carry a retry or another request. Detach the stream
    # first so disconnect/1 preserves the actual response and retry policy.
    state =
      if is_binary(r.upload) and Mint.HTTP.protocol(state.conn) == :http1,
        do: disconnect(state),
        else: state

    cond do
      r.deadline <= now() ->
        finish(state, id, {:error, Error.new(:timeout, "Request deadline exceeded")})

      r.status in 200..299 ->
        body = r.chunks |> Enum.reverse() |> IO.iodata_to_binary()
        finish(state, id, {:decode, body})

      r.status in r.retry.statuses and r.attempt < r.retry.max_attempts ->
        retry(state, id)

      true ->
        finish(state, id, {:error, Error.new(:http, "TypeSafe returned an HTTP error", r.status)})
    end
  end

  defp response_event({:error, ref, _reason}, id, state) do
    state = %{state | refs: Map.delete(state.refs, ref)}
    state |> put_in([:requests, id, :ref], nil) |> transport_failure(id)
  end

  defp transport_failure(state, id) do
    r = state.requests[id]

    if r.retry.retry_transport and r.attempt < r.retry.max_attempts do
      retry(state, id)
    else
      finish(
        state,
        id,
        {:error, Error.new(:transport, "Connection failed; evaluation may have been processed")}
      )
    end
  end

  defp retry(state, id) do
    r = state.requests[id]
    delay = Retry.delay(r.retry, max(r.attempt, 1), r.headers)

    if now() + delay >= r.deadline do
      finish(state, id, {:error, Error.new(:timeout, "Retry would exceed request deadline")})
    else
      timer = Process.send_after(self(), {:retry, id}, delay)
      emit(:retry, %{delay: delay, attempt: r.attempt}, %{request_id: id, status: r.status})

      state = %{state | uploads: MapSet.delete(state.uploads, id)}

      put_in(state.requests[id], %{
        r
        | phase: :backoff,
          retry_timer: timer,
          ref: nil,
          upload: nil,
          upload_scheduled: false,
          chunks: [],
          headers: [],
          bytes: 0,
          status: nil
      })
    end
  end

  defp abandon(state, id, result) do
    case state.requests[id] do
      nil ->
        state

      %{ref: nil} ->
        finish(state, id, result)

      %{ref: ref} ->
        state = finish(state, id, result)

        if state.conn && Mint.HTTP.protocol(state.conn) == :http2 do
          cancel_stream(state, ref)
        else
          disconnect(state)
        end
    end
  end

  defp cancel_stream(state, ref) do
    case transport(state, &Mint.HTTP2.cancel_request(&1, ref)) do
      :stale -> retire_transport(state)
      {:ok, conn} -> %{state | conn: conn}
      {:error, conn, _reason} -> state |> Map.put(:conn, conn) |> disconnect()
    end
  end

  defp finish(state, id, result) do
    {r, requests} = Map.pop(state.requests, id)
    Process.cancel_timer(r.timer)
    cancel_timer(r.retry_timer)
    Process.demonitor(r.monitor, [:flush])
    deliver(r, id, result)

    %{
      state
      | requests: requests,
        refs: Map.delete(state.refs, r.ref),
        uploads: MapSet.delete(state.uploads, id),
        queue:
          if(r.phase == :queued, do: :queue.filter(&(&1 != id), state.queue), else: state.queue)
    }
  end

  defp deliver(request, id, {:decode, body}) do
    GenServer.reply(request.from, {:decode, body, request.deadline, id, request.attempt})
  end

  defp deliver(request, id, result) do
    if result != :caller_down, do: GenServer.reply(request.from, result)
    emit_stop(request.input.started, request.attempt, id, result)
  end

  defp decode(body, schema, deadline) do
    if now() >= deadline do
      {:error, Error.new(:timeout, "Request deadline exceeded")}
    else
      result = if schema == :models, do: Model.decode(body), else: Response.decode(body, schema)

      if now() >= deadline,
        do: {:error, Error.new(:timeout, "Request deadline exceeded")},
        else: result
    end
  end

  defp emit_stop(started, attempts, id, result) do
    emit(
      :stop,
      Map.merge(%{duration: now() - started, attempts: attempts}, usage(result)),
      %{request_id: id, outcome: outcome(result)}
    )
  end

  defp disconnect(state) do
    close(state.conn, state.config)
    ids = Map.values(state.refs)
    state = %{state | conn: nil, refs: %{}, uploads: MapSet.new()}

    Enum.reduce(ids, state, fn id, acc ->
      acc |> put_in([:requests, id, :ref], nil) |> transport_failure(id)
    end)
  end

  defp fail_waiting(state) do
    Enum.reduce(Map.keys(state.requests), state, fn id, acc ->
      finish(acc, id, {:error, Error.new(:transport, "Could not establish connection")})
    end)
  end

  defp activate({:ok, conn}, config) do
    # The connector can finish after the worker has already upgraded.
    generation = Connection.generation(conn)
    conn = Connection.prepare_fresh(conn)

    with true <- Connection.compatible?(conn),
         {:ok, active} <- Connection.run(conn, &Mint.HTTP.set_mode(&1, :active)) do
      {:ok, active, generation}
    else
      stale when stale in [false, :stale] ->
        Connection.discard(conn, config)
        :stale

      {:error, reason} ->
        close(conn, config)
        {:error, reason}
    end
  end

  defp activate(error, _config), do: error

  defp close(nil, _config), do: :ok

  defp close(conn, config) do
    if not Connection.compatible?(conn) or Connection.run(conn, &Mint.HTTP.close/1) == :stale,
      do: Connection.discard(conn, config)
  end

  defp cancel_timer(nil), do: :ok
  defp cancel_timer(timer), do: Process.cancel_timer(timer)
  defp stop_connector(nil), do: :ok

  defp stop_connector({pid, monitor}) do
    Process.demonitor(monitor, [:flush])
    Process.exit(pid, :kill)
  end

  defp limit(%{conn: nil}), do: 1

  defp limit(state) do
    case Mint.HTTP.protocol(state.conn) do
      :http1 ->
        1

      :http2 ->
        min(
          state.config.max_concurrency,
          Mint.HTTP2.get_server_setting(state.conn, :max_concurrent_streams)
        )
    end
  end

  defp usage({:ok, %Response{usage: usage}}), do: usage
  defp usage(_result), do: %{}
  defp outcome({:ok, _response}), do: :ok
  defp outcome({:error, error}), do: error.kind
  defp outcome(:caller_down), do: :cancelled

  defp emit(event, measurements, metadata),
    do: :telemetry.execute([:typesafe, :request, event], measurements, metadata)

  defp now, do: System.monotonic_time(:millisecond)
end

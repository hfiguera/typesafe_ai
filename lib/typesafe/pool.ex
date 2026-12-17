defmodule TypeSafe.Pool do
  @moduledoc false
  use Supervisor

  alias TypeSafe.{Client, Config, Error, PoolRegistry, Request}

  @spec start_link(struct()) :: Supervisor.on_start()
  def start_link(config) do
    Supervisor.start_link(__MODULE__, config, if(config.name, do: [name: config.name], else: []))
  end

  @impl true
  def init(config) do
    pool = self()
    counter = :atomics.new(1, signed: false)
    routing = {counter, config.pool_size, config.model}

    children =
      for index <- 0..(config.pool_size - 1) do
        name = {:via, Registry, {PoolRegistry, {pool, index}}}
        worker = %{config | name: name, pool_size: 1}

        init =
          if index == 0,
            do: {worker, pool, routing},
            else: worker

        %{
          id: index,
          start: {GenServer, :start_link, [Client, init, [name: name]]}
        }
      end

    Supervisor.init(children, strategy: :one_for_one)
  end

  @spec evaluate(GenServer.server(), map()) :: term()
  def evaluate(client, request) do
    pid = GenServer.whereis(client)

    if is_pid(pid) and node(pid) == node() do
      evaluate_local(pid, request)
    else
      {:error, Error.new(:unavailable, "Client is not available on this node")}
    end
  end

  defp evaluate_local(pid, request) do
    case lookup(pid) do
      [{_owner, {counter, size, model, endpoint}}] ->
        with {:ok, encoded} <- Request.encode_body(request, model, endpoint) do
          index = rem(:atomics.add_get(counter, 1, 1) - 1, size)
          dispatch(pid, encoded, index, size, size)
        end

      [{^pid, {:connection, model, endpoint}}] ->
        with {:ok, encoded} <- Request.encode_body(request, model, endpoint) do
          GenServer.call(pid, {:evaluate, encoded}, :infinity)
        end

      [] ->
        {:error, Error.new(:unavailable, "Client routing is unavailable")}
    end
  end

  # A running supervisor can restart worker zero with an extended child spec.
  def register(pid, {counter, size, model, _endpoint}, config),
    do: register(pid, {counter, size, model}, config)

  # A 0.1.1 caller can still be resolving the name when new callers arrive.
  # Keep its PID entry intact. Both routes share the counter and owner, so
  # Registry also removes them together when worker zero exits.
  def register(pid, route, config) do
    {:ok, _} = Registry.register(PoolRegistry, pid, route)
    publish(pid, route, config)
  end

  def upgrade_route(pid, config) do
    case Registry.lookup(PoolRegistry, pid) do
      [{owner, route}] when owner == self() -> publish(pid, route, config)
      _ -> []
    end
  end

  defp publish(pid, route, config) do
    current = Tuple.insert_at(route, tuple_size(route), Config.endpoint_type(config))

    case Registry.register(PoolRegistry, {:route, pid}, current) do
      {:ok, _} -> [{self(), current}]
      # Concurrent callers may all have observed the legacy route.
      {:error, {:already_registered, owner}} when owner == self() -> [{owner, current}]
    end
  end

  defp lookup(pid) do
    case Registry.lookup(PoolRegistry, {:route, pid}) do
      [] -> lookup_legacy(pid)
      current -> current
    end
  rescue
    ArgumentError -> []
  end

  defp lookup_legacy(pid) do
    case Registry.lookup(PoolRegistry, pid) do
      [{^pid, {:connection, _model}}] ->
        GenServer.call(pid, {:upgrade_route, pid}, :infinity)

      [{owner, {_counter, size, _model}}] when is_integer(size) ->
        GenServer.call(owner, {:upgrade_route, pid}, :infinity)

      current ->
        current
    end
  end

  defp dispatch(_pool, _request, _index, _size, 0),
    do: {:error, Error.new(:overloaded, "Client pool is full")}

  defp dispatch(pool, request, index, size, remaining) do
    worker = {:via, Registry, {PoolRegistry, {pool, index}}}

    case GenServer.call(worker, {:evaluate, request}, :infinity) do
      {:error, %Error{kind: :overloaded}} ->
        # Only rejected work can move to another connection; accepted work may
        # already have reached the service and must retain its retry policy.
        dispatch(pool, request, rem(index + 1, size), size, remaining - 1)

      result ->
        result
    end
  end
end

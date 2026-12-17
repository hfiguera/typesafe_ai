defmodule TypeSafe.Upgrade do
  @moduledoc """
  Coordinates an atomic hot upgrade from TypeSafe 0.1.1 on the local node.

  Load this module first, then call `atomic_load/2` from your release process.
  See the [upgrade guide](guides/configuration.md#hot-upgrades-from-0-1-1)
  for the complete procedure and the alternative staged upgrade.
  """

  @doc """
  Loads TypeSafe and its transport dependencies together at a callback boundary.

  Pass the complete list of modules or BEAM triples accepted by
  `:code.atomic_load/1`. Prepare the list from the new release. Run one upgrade
  at a time with the TypeSafe application running and a stable set of clients.
  Requests can continue to arrive while the workers are paused.

  The timeout in milliseconds bounds the wait for workers to pause. If a worker
  is unavailable or the worker set changes, the load is aborted. Workers paused
  here are resumed on both success and failure. Request deadlines keep running.
  """
  @spec atomic_load([module() | {module(), charlist(), binary()}], pos_integer()) ::
          :ok | {:error, term()}
  def atomic_load(modules, timeout \\ 5_000) when is_integer(timeout) and timeout > 0 do
    # Do the expensive BEAM validation before pausing any workers.
    with {:ok, prepared} <- :code.prepare_loading(modules) do
      caller = self()

      # A release caller exiting mid-upgrade must not strand suspended workers.
      {pid, ref} =
        spawn_monitor(fn ->
          deadline = System.monotonic_time(:millisecond) + timeout
          result = load(prepared, deadline, caller)
          send(caller, {self(), result})
        end)

      receive do
        {^pid, result} ->
          Process.demonitor(ref, [:flush])
          result

        {:DOWN, ^ref, :process, ^pid, reason} ->
          {:error, {:upgrade_failed, reason}}
      end
    end
  end

  defp load(prepared, deadline, caller) do
    workers = workers()

    pause(workers, deadline, fn ->
      cond do
        workers != workers() -> {:error, :workers_changed}
        not Process.alive?(caller) -> {:error, :caller_exited}
        true -> finish(prepared, workers)
      end
    end)
  end

  # Both releases register each worker under its own PID, including worker
  # zero. The supervisor route and the names used for dispatch are separate.
  defp workers do
    Registry.select(TypeSafe.PoolRegistry, [{{:"$1", :"$1", {:connection, :_}}, [], [:"$1"]}])
    |> Enum.sort()
  end

  defp pause([], _deadline, load), do: load.()

  defp pause([pid | rest], deadline, load) do
    case :sys.get_status(pid, remaining(deadline)) do
      {:status, ^pid, _, [_, :running | _]} ->
        suspend(pid, deadline, fn -> pause(rest, deadline, load) end)

      _ ->
        {:error, {:already_suspended, pid}}
    end
  catch
    :exit, _ -> {:error, {:worker_unavailable, pid}}
  end

  defp suspend(pid, deadline, next) do
    :ok = :sys.suspend(pid, remaining(deadline))
    next.()
  after
    # A timed-out suspend may still be in the mailbox. Resume from the
    # same sender so the two system messages are processed in order.
    resume(pid)
  end

  defp remaining(deadline), do: max(0, deadline - System.monotonic_time(:millisecond))

  defp resume(pid) do
    :sys.resume(pid)
  catch
    :exit, _ -> :ok
  end

  defp finish(prepared, workers) do
    with :ok <- :code.finish_loading(prepared) do
      # Trigger the new handle_info/2 transport check even on an idle socket
      # with outstanding work. Never wait for a response or deadline to do it.
      for pid <- workers, do: send(pid, :typesafe_upgraded)
      :ok
    end
  end
end

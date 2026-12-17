defmodule TypeSafe.UpgradeTest do
  # The coordinator visits every TypeSafe worker on this node. Only prepare
  # an empty batch here. Real module replacement runs in the isolated VMs.
  use ExUnit.Case, async: false

  alias TypeSafe.{Client, Upgrade}

  setup do
    single = start_supervised!(Supervisor.child_spec({Client, api_key: "fixture"}, id: :single))
    pool = start_supervised!({Client, api_key: "fixture", pool_size: 2})
    workers = Enum.sort([single | Enum.map(Supervisor.which_children(pool), &elem(&1, 1))])
    %{workers: workers}
  end

  test "aborting preserves a prior suspension and releases earlier workers", %{workers: workers} do
    last = List.last(workers)
    :ok = :sys.suspend(last)

    try do
      assert {:error, {:already_suspended, ^last}} = Upgrade.atomic_load([])
      assert status(last) == :suspended
      for pid <- List.delete(workers, last), do: assert(status(pid) == :running)
    after
      :ok = :sys.resume(last)
    end
  end

  test "an unresponsive worker aborts the load and leaves the group usable", %{workers: workers} do
    owner = self()
    last = List.last(workers)

    blocked =
      Task.async(fn ->
        :sys.replace_state(last, fn state ->
          send(owner, :blocked)

          receive do
            :release -> state
          end
        end)
      end)

    assert_receive :blocked, 1_000

    try do
      assert {:error, {:worker_unavailable, ^last}} = Upgrade.atomic_load([], 250)
      for pid <- List.delete(workers, last), do: assert(status(pid) == :running)
    after
      send(last, :release)
      Task.await(blocked)
    end

    assert :ok = Upgrade.atomic_load([])
    for pid <- workers, do: assert(status(pid) == :running)
  end

  defp status(pid) do
    {:status, ^pid, _, [_, status | _]} = :sys.get_status(pid)
    status
  end
end

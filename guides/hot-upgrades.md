# Hot upgrades from 0.1.1

This guide is for applications that replace running BEAM code without
restarting the node. If you deploy by starting a new release and draining
the old one, start the client normally under your [supervisor](getting-started.md).

## Atomic upgrade under traffic

Use `TypeSafe.Upgrade.atomic_load/2` when replacing the client, Mint, HPAX
and Telemetry together. A direct `:code.atomic_load/1` can replace HPAX
while a 0.1.1 worker is decoding HTTP/2 headers. The old callback can then
pass its compression table to incompatible code and crash the worker.

Run the upgrade from a separate release process on each node. Keep the
TypeSafe application running, serialize upgrades and avoid starting, stopping
or independently suspending clients during the swap. Requests can continue
to arrive. Coordinate other applications that use Mint or HPAX separately.

The 0.1.1 release predates the helper. Load the new `TypeSafe.Upgrade` module
first, leaving all existing client and dependency modules in place. In this
example, `modules` is the release loader's complete list of
`{module, filename_as_charlist, beam_binary}` tuples from the new builds of
`typesafe_ai`, `mint`, `hpax` and `telemetry`.

```elixir
{{TypeSafe.Upgrade, path, beam}, batch} = List.keytake(modules, TypeSafe.Upgrade, 0)
{:module, TypeSafe.Upgrade} = :code.load_binary(TypeSafe.Upgrade, path, beam)
:ok = TypeSafe.Upgrade.atomic_load(batch)
```

The helper prepares the batch, then waits for each registered worker to
finish its current callback and pause. It loads the batch atomically, prompts
each worker to check its connection and resumes the workers. Mailbox traffic
waits during the pause and request deadlines keep running.

The default wait for workers is 5,000 ms. Supply a different timeout as the
second argument. A timeout, an already suspended worker or a detected change
in the worker set aborts the swap. The helper returns `{:error, reason}` and
releases workers it paused. Resolve the cause before retrying with `batch`.

## Staged upgrade

Load TypeSafe first and let callbacks running the old client code finish
before replacing Mint or HPAX. Once the new client is running, workers can
continue accepting requests while dependencies change, even without a
`code_change/3` callback. If upgrading dependencies separately, load HPAX
1.1.1 before Mint 1.12.1. Mint 1.12 requires HPAX 1.1 or later in the 1.x series.

## Connections and requests

A single client and every pool worker keep their PIDs. The first call through
the new client registers a separate route with the worker's endpoint settings.
Callers still resolving a client name in 0.1.1 can finish using the original
route. Both routes share the same round-robin counter for a pool.

Compatible connections stay open. If the connection layout changes during
submission, upload or response decoding, the worker closes the affected
socket and reconnects as needed.

- Requests still in the queue and scheduled retries retain their original
  bytes, deadlines and retry policy.
- A request handed to Mint may already have reached the service, even if
  Mint has yet to return a stream reference. The client returns a
  `:transport` error for interrupted requests and never replays them, even
  with `retry_transport: true`.

To avoid interrupting requests, pause new submissions and let outstanding
calls finish before replacing the dependencies.

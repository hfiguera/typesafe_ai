# Telemetry

To see how long a request took, whether it succeeded and how many attempts
it made, listen for `[:typesafe, :request, :stop]`. Model discovery and
evaluation use the same events. Only successful evaluations report tokens.

## Attach a handler

Start with the [supervised application](getting-started.md) and add this
module in `lib/my_app/type_safe_telemetry.ex`. It uses Elixir’s Logger, so you can
start observing requests without setting up a metrics service.

```elixir
defmodule MyApp.TypeSafeTelemetry do
  require Logger

  def attach do
    # Clear a handler left behind if a previous startup failed.
    detach()

    :telemetry.attach(
      __MODULE__,
      [:typesafe, :request, :stop],
      &__MODULE__.handle_event/4,
      nil
    )
  end

  def detach, do: :telemetry.detach(__MODULE__)

  def handle_event([:typesafe, :request, :stop], measurements, metadata, _config) do
    Logger.info("TypeSafe request finished",
      typesafe_outcome: metadata.outcome,
      duration_ms: measurements.duration,
      attempts: measurements.attempts,
      input_tokens: Map.get(measurements, :input_tokens),
      output_tokens: Map.get(measurements, :output_tokens)
    )
  end
end
```

In `lib/my_app/application.ex`, add this line inside `start/2`, just before
`typesafe_children =`. This attaches the handler once before the client starts.

```elixir
:ok = MyApp.TypeSafeTelemetry.attach()
```

In the same module, add this callback **outside** `start/2`, before the
module's final `end`. If you already have a `stop/1` callback, add the
`MyApp.TypeSafeTelemetry.detach()` call there.

```elixir
@impl true
def stop(_state) do
  MyApp.TypeSafeTelemetry.detach()
  :ok
end
```

Handlers stay registered in the VM until removed. The example reserves
`MyApp.TypeSafeTelemetry` as its handler ID and removes it when the
application stops. Only this module should use that ID. If the handler
is already gone, `detach/0` returns `{:error, :not_found}`, which is safe
to ignore here.

## Show the measurements in the log

By default, you may see only the message. To include the values in the
example application, create `config/config.exs` with these settings. If the
file already exists, keep its `import Config` and add the fields to your
existing formatter. This configuration affects all default Logger output.

```elixir
import Config

config :logger, :default_formatter,
  format: "[$level] $metadata$message\n",
  metadata: [:typesafe_outcome, :duration_ms, :attempts, :input_tokens, :output_tokens]
```

Restart `iex -S mix` after making the change. Try the
[inbox example](getting-started.md#4-run-it) with a synthetic ticket.
This sends a live request and may incur a charge. A successful evaluation
produces a line like this. Timing and token counts vary.

```text
[info] typesafe_outcome=ok duration_ms=142 attempts=1 input_tokens=338 output_tokens=47 TypeSafe request finished
```

Token counts are available only for successful evaluations. A model lookup
or failed request still reports the outcome, duration and attempt count.

### Restart the example in IEx

In the example app only, try stopping and starting it in the same
`iex -S mix` session. This stops all of `:my_app`'s children, including
the client. Wait for pending requests to finish first.

```elixir
:ok = Application.stop(:my_app)
{:ok, _started} = Application.ensure_all_started(:my_app)
```

Restarting sends no request. The next inbox call should log one line
for the request, just as it did before the restart.

## Where handlers run

Start/retry events and transport-related stops run in the connection worker.
Stops after response decoding run in the caller. Use `request_id` to match
events from different processes. A caller killed during decoding may never
emit a stop event.

Handlers run synchronously. Keep them fast and avoid network calls or calls
back into the same client. Telemetry detaches a handler that fails.
Group metrics by outcome to keep the number of metric names manageable.

## Event reference

For example, a request that receives HTTP 429 and succeeds on the next
attempt normally emits three events.

1. `:start` identifies the accepted request.
2. `:retry` reports `attempt: 1`, the planned delay and `status: 429`.
3. `:stop` reports `attempts: 2`, total duration and `outcome: :ok`.

The client omits request state, questions, bodies, headers and credentials.

| Event | Measurements | Metadata |
| --- | --- | --- |
| `[:typesafe, :request, :start]` | `system_time` in native time units | `request_id` |
| `[:typesafe, :request, :retry]` | `delay` in milliseconds, `attempt` just completed | `request_id`, `status` (HTTP integer or `nil`) |
| `[:typesafe, :request, :stop]` | `duration` in milliseconds, `attempts`, `input_tokens` and `output_tokens` on evaluation success | `request_id`, `outcome` |

`:request_id` is an Erlang reference identifying a logical request, shared across
its attempts. It is not a service request ID or a serializable identifier.
`:outcome` is `:ok`, an error kind from `TypeSafe.Error`, or `:cancelled` when the
caller exits. Attempts may be zero when work ends before any HTTP submission.

Accepted requests normally emit one start and one stop, including handled caller
cancellation and orderly client shutdown. Abrupt process termination may prevent
a stop event. Invalid input and queue overflow produce no request lifecycle
events. A retry event is emitted only when another attempt is scheduled.

**Duration is already in milliseconds.** It includes queueing, connection
setup, upload, response collection, decoding, validation and retry waits.
Input validation and encoding happen before the timer starts. The start
event's `system_time` uses native time units.

Token counts cover only the successful attempt. Earlier attempts and failed
requests can also incur charges. Model names, image data and references
are omitted.

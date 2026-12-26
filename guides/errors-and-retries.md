# Errors and retries

First check **who rejected the request**. An `:overloaded` error means the
local client had no room to accept it. An `:http` error with status 429 means
the service received it and asked you to slow down. Adding connections can
make a rate limit worse.

Match on `error.kind` and, for HTTP errors, `error.status`. The wording of
`error.message` may change.

## Try the example

Use the client named `MyApp.TypeSafe` from [standalone IEx](getting-started.md#standalone-setup)
or [your Mix application](getting-started.md#4-run-it).
This call sends a ticket to the service and may incur a charge.

```elixir
result = TypeSafe.system_one(MyApp.TypeSafe,
  state: "Please refund the extra payment.",
  questions: %{"refund" => TypeSafe.noul("Is a refund requested?")}
)

case result do
  {:ok, response} -> {:ok, response.answers["refund"].noul}
  {:error, %{kind: :http, status: 401}} -> {:error, :invalid_credentials}
  {:error, %{kind: :http, status: 429}} -> {:error, :rate_limited}
  {:error, %{kind: :overloaded}} -> {:error, :client_full}
  {:error, %{kind: :timeout}} -> {:error, :deadline_exceeded}
  {:error, error} -> {:error, error}
end
```

The client has already applied its retry policy by the time you receive
the error. Before resubmitting a request, consider whether the original
could have been processed and billed.

## Troubleshooting

For an `:http` error, use the status to choose your next step. The client
omits the server response body, so start with the request you sent.

| Status | What to try |
| --- | --- |
| 400 Bad Request | Try a short text input and one question. If that works, check [token limits](models-and-images.md#longer-inputs), nested data and [image references](models-and-images.md#avoid-missing-or-repeated-images) before adding the rest back. |
| 401 Unauthorized | Check the client that made the request. For one client, [restart IEx with the correct key](getting-started.md#restart-after-changing-the-key). For two, [check both clients](configuration.md#check-both-clients) and replace the rejected key. In a release, follow [key rotation](configuration.md#rotate-an-api-key). |
| 413 Payload Too Large | Reduce the bytes you send. Split the input or resize images and use multipart uploads. Long context leaves the 32 MiB body limit in place. |
| 422 Unprocessable Entity | Check the [question types and criteria](questions.md). For example, supply a description for each Score level. |
| 429 Too Many Requests | Slow down new submissions. Check the organization's request and token limits. Reduce concurrency or spread work over time. |
| 529 Overloaded | The service is temporarily busy. Defer work until later if the client has exhausted its retry policy. |

See [TypeSafe's request rules](https://docs.typesafe.ai/api/errors) for
the full list of service errors. A local `:validation` error can also
indicate an oversized request. In that case no bytes were sent.

### The client is unavailable

Run `Process.whereis(MyApp.TypeSafe)` in the IEx session making the call.
If it returns `nil`, check the name and start the application with
`iex -S mix` from its project directory. In standalone IEx, run the
client setup first. If you started an unnamed client, pass its PID
directly. The [example application](getting-started.md) deliberately
skips the client in tests.

### The call times out

Check [request duration and attempts](telemetry.md). A timeout can include
time waiting in the local queue or for a retry. Try a single attempt with
`retry: [max_attempts: 1]` on a small synthetic input to isolate delays.
That check makes a live request and may incur a charge. If only bursts
time out, [limit concurrent work](configuration.md#bound-concurrent-work).
If individual requests need more time, increase `:timeout` within your
application's deadline. A timed-out request may already have been billed.

## Failure categories

| Kind | Meaning and handling |
| --- | --- |
| `:configuration` | Invalid client options or retry policy. Fix configuration before trying again. |
| `:validation` | Invalid request options, question schema, or JSON input. Correct the input. |
| `:transport` | Connection, TLS, or socket failure. A submitted evaluation may already have been processed. |
| `:timeout` | The deadline expired, or the next retry delay would exhaust it. Check load and timing before resubmitting. |
| `:overloaded` | The client's outstanding request limit is reached. Start fewer tasks or defer new work. |
| `:http` | A non-success HTTP status after applying the retry policy. Inspect `:status`. |
| `:invalid_response` | Malformed JSON, inconsistent answers, or an oversized response. Not retried automatically. |
| `:unavailable` | The client process could not serve the call, including shutdown. Check supervision and registration. |

An invalid retry policy produces `:configuration` even on an individual call.
Other invalid evaluation options usually produce `:validation`. The client
checks Box support after selecting the effective model and applies the
[request size limits](configuration.md#tls-and-endpoints) after encoding.
Validation failures never submit a network request.
See [image limits](models-and-images.md#limits-and-errors)
for server-side checks.

## Default policy

Both `TypeSafe.Client.start_link/1` and `TypeSafe.system_one/2` accept `:retry` as
a keyword list or a validated `TypeSafe.Retry` struct. The default policy allows
one initial attempt and up to two retries for HTTP 429 or 529.

```elixir
retry_policy = [
  max_attempts: 3,
  statuses: [429, 529],
  base_delay: 250,
  max_delay: 5_000,
  retry_transport: false
]
```

Pass it as `retry: retry_policy` in client or request options.
`:max_attempts` includes the initial submission and accepts 1–10. Use
`retry: [max_attempts: 1]` for a single attempt. Other non-success statuses are
returned immediately unless you explicitly add them to `:statuses`.

A per-request policy **replaces** the client policy. Omitted fields take the
library defaults. For example, overriding only
`max_attempts: 2` also selects the default statuses and disables transport replay,
even if the client was configured differently.

Backoff selects a random delay from zero to the smaller of `:max_delay` and
`:base_delay * 2 ** (attempt - 1)`. A valid `Retry-After` header, expressed as
integer seconds or an HTTP date, takes precedence even above `:max_delay`.
All attempts and waits share the original deadline. If the
delay cannot fit in the remaining time, the call returns `:timeout` immediately.

## Early HTTP/1 responses

A server can respond before the client finishes uploading a request.
`100 Continue` lets the upload proceed. A final response stops the upload
and the client reads the response before closing that connection. For
example, an early `413` returns an `:http` error with status 413. An early
`429` follows the configured retry policy. Retries and queued requests use a
fresh connection on the same worker, even when transport retries are disabled.

## Transport replay

Connection failures before submission return immediately. A connection
can also drop after the service has processed and billed an evaluation.
The default policy avoids replaying such requests. Enable
`retry_transport: true` only if you accept the risk of duplicate charges.
The SDK does not provide an idempotency key or exactly-once guarantee.

During a [hot upgrade](hot-upgrades.md), the client
never replays requests already sent on an incompatible connection. Those
requests return `:transport` even when transport retries are enabled.

Application-level retries create a **new** logical request with a new deadline.
Account for the client's own retry policy when adding retries around it. The
example application's interactive and evaluation commands use a single attempt.

## Diagnostics and privacy

Errors produced by the library exclude server bodies and low-level exception
details. They retain the HTTP status for HTTP errors. The library does not log
credentials, request state, or response bodies. Formatted GenServer status is
redacted. Privileged process inspection such as `:sys.get_state/1` can still
access the process's actual memory.

`TypeSafe.Error.new/3` stores its supplied message unchanged. It does not redact
arbitrary strings. Use fixed descriptions if constructing your own errors.
For request timing, attempts, and outcomes without recording prompts, use
[telemetry](telemetry.md).

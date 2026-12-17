# Performance and capacity

Start with one supervised client and the default pool size of one. Measure
how long requests take and how many succeed before you change a setting.
The most useful change depends on where requests spend their time.

## Choose what to try first

| What you see | What to try | Why |
| --- | --- | --- |
| Only the first call is slow | Reuse the client across calls. | The first call pays for DNS, TCP and TLS setup. |
| A single ticket needs several evaluations | [Ask independent questions together](questions.md#submit-all-three-questions). | You can send shared context once and avoid extra trips to the service. |
| Calls return `:overloaded` | Limit concurrent tasks and check the queue size. | All local workers have reached their limits. |
| HTTP 429 or 529 responses increase | Reduce the rate of new requests and check [retry waits](errors-and-retries.md#default-policy). | Opening more connections cannot raise your service quota. |
| Most calls are fast but some time out during bursts | Try a smaller `:max_queue` and decide how to handle rejected work. | Waiting in the queue consumes the same deadline as the request. |
| Memory grows during image uploads | Limit concurrent uploads and keep multipart encoding. | Each caller prepares the body in memory. Base64 adds roughly one third to its size. |

## Measure what matters

For example, suppose your application needs 99 out of 100 requests to
finish within two seconds. Measure the **99th percentile** (p99) at the
request rate you expect. An average of 300 ms can hide a slow group of
requests that misses that target. Count failures alongside latency so
rejecting more requests cannot make a change look faster.

Use the client named `MyApp.TypeSafe` from [standalone IEx](getting-started.md#standalone-setup)
or [your Mix application](getting-started.md#4-run-it).
Time the entire call in the caller to include validation and encoding.
This example makes a live request, which may incur a charge.

```elixir
{elapsed_us, result} =
  :timer.tc(fn ->
    TypeSafe.system_one(MyApp.TypeSafe,
      state: "Please refund the duplicate charge.",
      questions: %{"refund" => TypeSafe.noul("Is a refund requested?")}
    )
  end)

outcome = case result do
  {:ok, _response} -> :ok
  {:error, error} -> error.kind
end

%{duration_ms: elapsed_us / 1_000, outcome: outcome}
```

For ongoing measurements, [attach a telemetry handler](telemetry.md#attach-a-handler).
The stop event already reports milliseconds. It excludes the initial
validation and encoding. Count local rejections in your application too,
since those calls never emit a start or stop event.

Track successful requests per second, errors, retry counts, CPU and memory.
For requests with multiple questions, measure useful answers per second
and the time for the whole workflow. Keep cold connections separate from
calls that reuse a connection.

## Tune streams before adding connections

On HTTP/2, one connection can serve multiple requests at once. Start with
the default `max_concurrency: 10`. If your application has work waiting and
the server permits more streams, increase the setting gradually. Stop
when throughput stops improving or latency and errors exceed your target.

On HTTP/1 each connection handles one request at a time. To run two at once,
try `pool_size: 2`. A pool can also help when one worker spends all its time
handling HTTP/2 socket events. Each worker connects on demand, so a larger
pool can increase startup latency and memory use.

Keep [caller concurrency](configuration.md#bound-concurrent-work) bounded.
The client releases a network slot before the caller decodes the response.
A limit on network requests alone still leaves room for many callers to
encode and decode large bodies at the same time.

## Queueing and overload

A queue helps absorb short bursts when there is time to wait. If a ticket
becomes useless after its deadline, try `max_queue: 0` and handle
`:overloaded` immediately. If your application can defer work, a smaller
queue and a background job may serve it better than a long synchronous wait.

Each pool worker has a separate limit. Moving from one worker to four also
multiplies the available queue slots by four. See the
[capacity calculation](configuration.md#how-many-requests-can-run-at-once)
before changing both settings.

Leave time in your application deadline for encoding, scheduling and
processing the answer. Set `:connect_timeout` to bound connection setup.
To fall back after a single attempt, set
`retry: [max_attempts: 1]`.

## Validate your workload

Change one setting at a time. Use representative requests, including
the largest payloads you expect. Test steady traffic and bursts. A test
that waits for each response before sending the next request can hide
overload, so also test arrivals at a fixed rate. Record the protocol, pool
size, queue limits, caller concurrency, retries, and runtime versions.

The repository's [benchmark project](https://github.com/hfiguera/typesafe_ai/tree/main/bench)
uses offline HTTPS fixtures. You can measure client processing, TLS and
scheduling without spending service quota. For end-to-end latency and
routing quality, run the [support triage evaluation](examples.md) and
repeat it with representative labeled tickets before changing production
settings. Live evaluations may incur charges.

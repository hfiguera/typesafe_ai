# Configuration and concurrency

Set defaults once on the supervised client. Override them on an individual
evaluation when a particular request needs different behavior.

| What you want to change | Where to set it |
| --- | --- |
| API key, endpoint, TLS or client name | `TypeSafe.Client.start_link/1` |
| Pool size, queue capacity, connection timeout or response size | `TypeSafe.Client.start_link/1` |
| Model, overall timeout or retry policy | Client default or `TypeSafe.system_one/2` override |
| State, questions, images or long context | `TypeSafe.system_one/2` |

An override applies to one call. A retry override replaces the entire
[client policy](errors-and-retries.md#default-policy). Both functions reject
unknown options. For the first setup, follow [getting started](getting-started.md).

## Release runtime configuration

The [getting started guide](getting-started.md) reads the key at startup,
so building a release does not require a production credential. To set
defaults, replace the `config` call inside the `else` branch of
`config/runtime.exs` with these settings. Keep the `:disabled` branch for tests.

```elixir
config :my_app, :typesafe,
  api_key: System.fetch_env!("TYPESAFE_API_KEY"),
  model: "jev-latest",
  timeout: 30_000
```

The application's supervisor already passes these options to the named
client. Set `TYPESAFE_API_KEY` where the release runs.
The library only uses the options it receives.

## Rotate an API key

The supervisor keeps the options it received at startup. Restarting just
the child reuses the original key. To pick up a replacement key with the
configuration above, run `config/runtime.exs` again by starting a new VM.

- **In IEx**, exit and set the new key in your shell. Follow the
  [restart instructions](getting-started.md#restart-after-changing-the-key)
  for standalone IEx or your Mix application.
- **In a release**, update the deployment secret, then roll out fresh
  instances. Verify the new key with `TypeSafe.list_models(MyApp.TypeSafe)`.
  An `{:ok, models}` result confirms authentication. Drain old instances
  before revoking the old key.
- **If the VM must stay up**, use your application's supervision strategy
  to replace the child specification with one containing the new key.
  Allow in-flight calls to finish before replacing the client.

## Multiple clients

Use separate clients for different keys or endpoint configurations. Both the
registered name and supervisor child ID must be distinct. For this alternative
setup, set `SECONDARY_TYPESAFE_API_KEY` as well. In `config/runtime.exs`, replace
the single-client settings with the following block.

```elixir
import Config

if config_env() == :test do
  config :my_app, :typesafe, []
else
  config :my_app, :typesafe,
    primary: System.fetch_env!("TYPESAFE_API_KEY"),
    secondary: System.fetch_env!("SECONDARY_TYPESAFE_API_KEY")
end
```

In `MyApp.Application.start/2`, replace the single-client setup with this
list. It is empty during tests.

```elixir
names = %{primary: MyApp.TypeSafe, secondary: MyApp.SecondaryTypeSafe}

typesafe_children =
  for {id, key} <- Application.fetch_env!(:my_app, :typesafe) do
    Supervisor.child_spec({TypeSafe.Client, name: Map.fetch!(names, id), api_key: key},
      id: {:typesafe, id}
    )
  end

children = typesafe_children
```

Start these children under your application's supervisor. Existing calls
keep using `MyApp.TypeSafe`. Pass `MyApp.SecondaryTypeSafe` to use the
second key. Use a client on the same node as the caller.
Remote references return `:unavailable` because deadlines use the local clock.

## Bound concurrent work

Use the client named `MyApp.TypeSafe` from [standalone IEx](getting-started.md#standalone-setup)
or [your Mix application](getting-started.md#4-run-it).
The example sends two live requests and may incur charges.

Use one [multi-question request](questions.md#submit-all-three-questions)
when you have several questions about one ticket. For different tickets,
reuse the same client across a limited number of tasks.

```elixir
questions = %{"refund" => TypeSafe.noul("Is a refund requested?")}
tickets = ["Please refund the duplicate charge", "How do I update my address?"]

results = (
  tickets
  |> Task.async_stream(
    fn message ->
      TypeSafe.system_one(MyApp.TypeSafe,
        state: message,
        questions: questions,
        timeout: 15_000
      )
    end,
    max_concurrency: 4,
    timeout: 20_000,
    on_timeout: :kill_task
  )
  |> Enum.map(fn
    {:ok, {:ok, response}} -> {:ok, response.answers["refund"].noul}
    {:ok, {:error, error}} -> {:error, error.kind}
    {:exit, :timeout} -> {:error, :task_timeout}
  end)
)
```

Keep the parentheses when typing this pipeline in IEx. They tell IEx to
wait for the entire expression before assigning `results`.

You might see `[ok: 0.99, ok: 0.01]`. The first probability belongs to
the refund ticket and the second to the address question. Results follow
the input order. In the patterns passed to `Enum.map/2`, the outer tuple
describes the task and the inner tuple describes the API call. A completed
task can still return an API error.

The two timeouts have different jobs. The client has 15 seconds for the
request. The task has 20 seconds for the whole function, including input
encoding and scheduling. The default five-second task timeout could kill
a caller while its request still has time left.

### How many requests can run at once?

Start with one connection. HTTP/1 runs one request at a time per connection.
HTTP/2 can run several. The lower of the server's stream limit and the
client's `:max_concurrency` sets the limit on each HTTP/2 connection.
The `max_concurrency` option on `Task.async_stream/3` separately limits the
number of tasks your application starts.

To try a pool with the supervised client, update the settings in the
`else` branch of [runtime configuration](#release-runtime-configuration)
and restart the application. Keep the test branch disabled. Callers
continue to use `MyApp.TypeSafe`.

```elixir
config :my_app, :typesafe,
  api_key: System.fetch_env!("TYPESAFE_API_KEY"),
  pool_size: 4,
  max_concurrency: 10,
  max_queue: 25
```

| Connection state | Active per worker | Maximum accepted across four workers |
| --- | ---: | ---: |
| Before negotiation or over HTTP/1 | 1 | 4 × (1 + 25) = 104 |
| HTTP/2 with at least 10 streams available per connection | 10 | 4 × (10 + 25) = 140 |

Each worker has its own queue. Calls take turns starting with different
workers and skip any that are full. Once a worker accepts a request, it
keeps it through retries. Waiting for a retry counts toward capacity.
Requests can finish out of order. If a worker crashes, its supervisor
restarts it and affected callers receive `:unavailable`.

When every worker is full, the client returns `:overloaded`. Increasing
`:max_queue` lets more calls wait. It cannot speed up the service. Limit
callers too, since a worker's queue limit excludes caller memory and its
process mailbox. See [performance and capacity](performance.md) for tuning.

## Deadlines and cancellation

The request deadline starts after input validation and JSON encoding. It covers
queueing, connection setup, upload, response collection, and retry waits. A
per-request `:timeout` replaces the client's default. `:connect_timeout` bounds
connection establishment separately. Socket sends have a one-second upper
timeout, so a blocked send or scheduling delay can postpone delivery of the
timeout result.

When a caller exits, its pending request is cancelled and its slot is released.
HTTP/1 cancellation closes the connection. HTTP/2 cancellation resets the
affected stream. Cancellation cannot guarantee that the service has not already evaluated
the request. Subsequent calls reconnect as necessary.

Responses are buffered, with a default limit of 8 MiB per response. A body above
`:max_response_bytes` returns an `:invalid_response` error. There is no public
streaming response API.

## TLS and endpoints

HTTPS verifies certificates and hostnames using OTP's system CA store. To use a
custom CA bundle, supply its PEM path in the same `else` branch of
`config/runtime.exs`. Replace the sample path with your own file.

```elixir
config :my_app, :typesafe,
  api_key: System.fetch_env!("TYPESAFE_API_KEY"),
  transport_opts: [cacertfile: "/etc/my_app/typesafe-ca.pem"]
```

Only `:cacerts`, `:cacertfile`, and `:versions` are accepted in `:transport_opts`.
The API does not expose an option to disable verification. If you supply a CA
bundle, it replaces the default store for that client.

`:base_url` defaults to `https://api.typesafe.ai`. An optional path prefix is
preserved before `/v1/systemone` and `/v1/models`. The client rejects URLs
containing credentials, queries or fragments. Plain HTTP is supported for local fixtures or explicitly configured
endpoints. Authentication is always supplied through the client's `:api_key`.

The client checks the encoded request size against 32 MiB on `api.typesafe.ai`
and `api.us.typesafe.ai`. For other hosts, the endpoint sets its own text-only
request limit. [Image upload limits](models-and-images.md#limits-and-errors)
apply on every host.

For [US-only processing](https://docs.typesafe.ai/api/regional-endpoints),
start the client with `base_url: "https://api.us.typesafe.ai"`. TypeSafe
lists this endpoint at 1.1× the model rate. The default endpoint uses
automatic routing. Model selection is independent of region. See
[models and images](models-and-images.md) for version pins and discovery.

## Hot upgrades from 0.1.1

See the [hot upgrade guide](hot-upgrades.md) for replacing the client and
its dependencies while requests are running.

### Atomic upgrade under traffic

Follow the [atomic loading procedure](hot-upgrades.md#atomic-upgrade-under-traffic).

### Staged upgrade

Follow the [module loading order](hot-upgrades.md#staged-upgrade).

### Connections and requests

Check [which requests can be interrupted](hot-upgrades.md#connections-and-requests)
before scheduling the upgrade.

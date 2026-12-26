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
defaults, add this call **after** the key configuration in the `else` branch
of `config/runtime.exs`. Leave the test branch unchanged.

```elixir
config :my_app, :typesafe, model: "jev-latest", timeout: 30_000
```

Elixir merges successive `config` calls for the same keyword list. This
keeps the API key and lets you add [pooling](#how-many-requests-can-run-at-once)
and [TLS settings](#tls-and-endpoints) independently. The application's
supervisor passes the combined options to the named client. Set
`TYPESAFE_API_KEY` where the release runs.

## Rotate an API key

First identify the client that made the request. A successful model lookup
confirms authentication only for the client you checked.

| Client | Key to replace | Check after restarting |
| --- | --- | --- |
| `MyApp.TypeSafe` | `TYPESAFE_API_KEY` | `TypeSafe.list_models(MyApp.TypeSafe)` |
| `MyApp.SecondaryTypeSafe` | `SECONDARY_TYPESAFE_API_KEY` | `TypeSafe.list_models(MyApp.SecondaryTypeSafe)` |

The supervisor keeps the options it received at startup. Restarting just
the child reuses the original key. Start a new VM to read the updated
environment in `config/runtime.exs`.

- **In IEx**, exit first. For one client, follow the
  [restart instructions](getting-started.md#restart-after-changing-the-key).
  For two clients, [replace the affected key and check both clients](#check-both-clients).
- **In a release**, update the deployment secret, then roll out fresh
  instances. On a new instance, run the lookup above for the client whose
  key changed. Wait for `{:ok, models}` and drain the old instances before
  revoking the previous key.
- **If the VM must stay up**, use your application's supervision strategy
  to replace the child specification with one containing the new key.
  Allow in-flight calls to finish before replacing the client.

## Multiple clients

Use separate clients for different API keys. Each needs its own registered
name and supervisor child ID. If you only need more connections for one key,
keep the [single client](getting-started.md#2-start-one-client-with-your-application)
and skip to [pooling](#how-many-requests-can-run-at-once).

For two clients, set the [primary key](getting-started.md#4-run-it) if needed.
In the same Bash or Zsh shell, run this command, paste the **secondary**
key and press Enter. Your input stays hidden.

```sh
printf 'Secondary TypeSafe API key ' && read -rs SECONDARY_TYPESAFE_API_KEY && export SECONDARY_TYPESAFE_API_KEY
```

Update both files below before restarting. In `config/runtime.exs`, replace
the single-client key setup with this block. Keep shared settings such as
`model` and `timeout` under `:typesafe` after the keys in the `else` branch.

```elixir
import Config

if config_env() == :test do
  config :my_app, :typesafe_keys, []
else
  config :my_app, :typesafe_keys,
    primary: System.fetch_env!("TYPESAFE_API_KEY"),
    secondary: System.fetch_env!("SECONDARY_TYPESAFE_API_KEY")
end
```

In `MyApp.Application.start/2`, replace the single-client setup with the
following code. Only `:typesafe_keys` determines which clients start. An
empty list keeps both clients off during tests.

```elixir
names = %{primary: MyApp.TypeSafe, secondary: MyApp.SecondaryTypeSafe}
defaults = Application.get_env(:my_app, :typesafe, [])

typesafe_children =
  for {id, key} <- Application.fetch_env!(:my_app, :typesafe_keys) do
    options = Keyword.merge(defaults, name: Map.fetch!(names, id), api_key: key)
    Supervisor.child_spec({TypeSafe.Client, options}, id: {:typesafe, id})
  end

children = typesafe_children
```

Keep any other children and the call to `Supervisor.start_link/2`. Restart
the application. Existing calls keep using `MyApp.TypeSafe`. Pass
`MyApp.SecondaryTypeSafe` to use the second key. Use a client on the same
node as the caller.
Remote references return `:unavailable` because deadlines use the local clock.

### Check both clients

**If a request returns 401**, run this check in the same `iex -S mix`
session. It makes two authenticated model lookups without sending a ticket.
If the app won't start, skip to [checking the shell](#check-both-keys-in-the-shell).

```elixir
check_key = fn
  {:ok, _models} -> :ok
  {:error, error} -> {:error, error.kind, error.status}
end

[
  primary: check_key.(TypeSafe.list_models(MyApp.TypeSafe)),
  secondary: check_key.(TypeSafe.list_models(MyApp.SecondaryTypeSafe))
]
```

Expect `[primary: :ok, secondary: :ok]`. A result of
`[primary: :ok, secondary: {:error, :http, 401}]` means the service
rejected `SECONDARY_TYPESAFE_API_KEY`. A 401 for `primary` points to
`TYPESAFE_API_KEY`. For other errors, see [troubleshooting](errors-and-retries.md#troubleshooting).

### Check both keys in the shell

Both keys must be present and nonempty outside tests. Run this in the
shell that starts Mix. It checks what a new process receives without
printing either key or contacting the service.

```sh
elixir -e '
for name <- ~w(TYPESAFE_API_KEY SECONDARY_TYPESAFE_API_KEY) do
  status = case System.get_env(name) do
    nil -> "missing"
    "" -> "empty"
    _ -> "set"
  end
  IO.puts("#{name} is #{status}")
end'
```

`set` means a value is present. The service can still reject it.

To replace a key, exit IEx and run the [primary](getting-started.md#4-run-it)
or [secondary](#multiple-clients) input command for the affected client.
Leave the other key set. From the project directory in that shell, start
a fresh `iex -S mix` and [check both clients](#check-both-clients) before
retrying the ticket.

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

To enable pooling, add this call at the end of the `else` branch in
`config/runtime.exs`. Keep your existing defaults and key settings.

- **One client** — Keep `api_key` under `:typesafe`.
- **Two clients** — Keep `primary` and `secondary` under `:typesafe_keys`.
  If they're still under `:typesafe`, update both files in
  [Multiple clients](#multiple-clients) first.

```elixir
config :my_app, :typesafe, pool_size: 4, max_concurrency: 10, max_queue: 25
```

Restart the application and keep using the same client names. Each client
gets its own pool of four workers. With two keys, that's eight workers in
total. The limits below apply to **one pool**.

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

HTTPS verifies certificates and hostnames using OTP's system CA store.
If you need a custom CA bundle, add this call at the end of the `else`
branch in `config/runtime.exs`. Keep the key settings and any
[pool settings](#how-many-requests-can-run-at-once) in place. Replace the
sample path with your PEM file and restart the application.

```elixir
config :my_app, :typesafe, transport_opts: [cacertfile: "/etc/my_app/typesafe-ca.pem"]
```

With [multiple clients](#multiple-clients), keep the keys under
`:typesafe_keys`. The bundle applies to both clients and every worker in
each pool. If only one client needs the bundle, set `:transport_opts` on
that client's `options` inside the loop instead of sharing it.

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

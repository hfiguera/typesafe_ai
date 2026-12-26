# Getting started

Build a small support inbox that routes a ticket to a team and tells you
whether the customer is asking for a refund. You will send the message once
and read both answers from the same response.

You need Elixir 1.18+ and Erlang/OTP 27+. You can build and
[test the example](testing.md) without credentials. For the live request
in step 4, get a [TypeSafe API key](https://console.typesafe.ai/keys).

## 1. Install the client

If you already have a supervised Mix application, use it and replace `MyApp`
in the examples with your application's module name. Otherwise, create one.

```sh
mix new my_app --sup
cd my_app
```

In `mix.exs`, add the `typesafe_ai` entry to the list returned by `deps/0`.
Keep any dependencies you already have.

```elixir
defp deps do
  [{:typesafe_ai, "~> 0.2.0"}]
end
```

Run `mix deps.get` from the project directory.

## 2. Start one client with your application

Create `config/runtime.exs` in the project root, creating the `config`
directory if needed. If the file already exists, add the settings after
its `import Config` line. This reads the key when the app starts in development
or production. In tests the client stays off, even if a key is present.

```elixir
import Config

if config_env() == :test do
  config :my_app, :typesafe, :disabled
else
  config :my_app, :typesafe, api_key: System.fetch_env!("TYPESAFE_API_KEY")
end
```

In `lib/my_app/application.ex`, replace the empty `children` list inside
`start/2` with the following code. For an existing application, use its
OTP app name in place of `:my_app` in both files and keep its existing
children in the list.

```elixir
typesafe_children =
  case Application.fetch_env!(:my_app, :typesafe) do
    :disabled -> []
    options -> [{TypeSafe.Client, Keyword.put(options, :name, MyApp.TypeSafe)}]
  end

children = typesafe_children
```

Keep the existing call to `Supervisor.start_link/2`. In a project with other
children, use `children = typesafe_children ++ existing_children`. Start the
client before any worker that needs it during startup.

Run `mix test` now. The generated tests should pass without a key.
The client connects on the first request, so a successful application
startup alone cannot tell you whether the service accepts the key.

## 3. Ask two questions about one ticket

Create `lib/my_app/inbox.ex`. The `state` is the information both questions
can use. The keys in `questions` are how you find each answer later.

```elixir
defmodule MyApp.Inbox do
  def classify(message) do
    questions = %{
      "team" =>
        TypeSafe.choice("Which team should handle this ticket?", %{
          "billing" => "Charges, invoices and refunds",
          "technical" => "Problems using the product"
        }),
      "refund" => TypeSafe.noul("Does the customer ask for a refund?")
    }

    case TypeSafe.system_one(MyApp.TypeSafe,
           state: %{message: message},
           questions: questions,
           retry: [max_attempts: 1]
         ) do
      {:ok, response} ->
        {:ok,
         %{
           team: response.answers["team"].choice,
           refund_probability: response.answers["refund"].noul,
           model: response.model
         }}

      {:error, error} ->
        {:error, error}
    end
  end
end
```

`classify/1` asks the model to select one of the team labels with `choice/2`.
The yes/no question built by `noul/1` returns the probability of yes.
The example allows one attempt so you can see the first error directly.
The [default policy](errors-and-retries.md#default-policy) allows up to
three attempts for HTTP 429 and 529.

## 4. Run it

If you want to stay offline, continue with [the tests](testing.md#test-the-inbox).
For a live request, set `TYPESAFE_API_KEY` in the shell that will launch IEx.
In Bash or Zsh, run this command, paste your key and press Enter. Your input
stays hidden. Keep the key out of source control.

```sh
printf 'TypeSafe API key ' && read -rs TYPESAFE_API_KEY && export TYPESAFE_API_KEY
```

If you pressed Enter without pasting a key, run the command again.
You can [check the key without printing it](#check-the-key-without-printing-it).

From the project directory in that shell, start `iex -S mix`. Your application
starts the named client automatically. The following call sends the ticket
to TypeSafe AI and may incur a charge.

```elixir
MyApp.Inbox.classify("I was charged twice. Please refund the extra payment.")
```

The client uses `jev-latest` by default. This example shows the version
that answered, which can change as the alias moves. Probabilities can vary.

```elixir
{:ok, %{team: "billing", refund_probability: 0.99, model: "jev-1.14.0"}}
```

`MyApp.Inbox.classify/1` returns a summary for your application. It keeps
the team, refund probability and model. To see token usage or the full
probability distribution, use `response.usage` or
`response.answers["team"].probabilities` inside the success branch of
`classify/1`. You can also [explore a complete response](responses.md#read-the-whole-result)
without sending another ticket.

Use the team to route the ticket. A high refund probability tells you what
the customer wants. It says nothing about whether they qualify for a refund.
Keep eligibility checks and any action that transfers money in your application.

## Use the other guides in IEx

The request examples use a client named `MyApp.TypeSafe`. If you completed
step 4, keep that session open and skip the setup below. In your own app,
substitute the registered name you chose. Run `Process.whereis(MyApp.TypeSafe)`
to check for a running client. A PID means you can start asking questions.

### Standalone setup

If you tried the offline example, exit IEx first so your new session can
inherit the key. Get an [API key](https://console.typesafe.ai/keys), set
`TYPESAFE_API_KEY` using the [shell command in step 4](#4-run-it), then
start plain `iex` outside a Mix project. Run this block once.

```elixir
Mix.install([{:typesafe_ai, "~> 0.2.0"}])

{:ok, _pid} =
  TypeSafe.Client.start_link(name: MyApp.TypeSafe, api_key: System.fetch_env!("TYPESAFE_API_KEY"))
```

You can now [ask three questions about a ticket](questions.md). This
standalone session has the client but no `MyApp.Inbox` module. Use the
Mix application for examples that call `MyApp.Inbox.classify/1`.

## If the first call fails

| What you see | What to check |
| --- | --- |
| `{:error, {:already_started, pid}}` | Reuse the existing client. If you changed the key, restart IEx from the updated shell. |
| `System.EnvError` for `TYPESAFE_API_KEY` | The variable is missing. [Set it in your shell](#4-run-it) and [restart](#restart-after-changing-the-key). |
| `MatchError` in standalone IEx or `failed to start child: TypeSafe.Client` in Mix, with `kind: :configuration` | An empty key can cause this before any request is sent. [Check the key](#check-the-key-without-printing-it) first, then check the other [client options](configuration.md). |
| `%TypeSafe.Error{kind: :unavailable}` | Check that `Process.whereis(MyApp.TypeSafe)` returns a PID on this node. |
| `{:error, :http, 401}` or `%TypeSafe.Error{kind: :http, status: 401}` | The service rejected the credentials. [Restart with the correct key](#restart-after-changing-the-key). |
| `%TypeSafe.Error{kind: :validation}` | Use nonempty string question IDs and JSON-compatible input. |

For other failures, see [errors and retries](errors-and-retries.md).

### Check the key without printing it

Run this in the Bash or Zsh shell you use to launch IEx. It checks what
a new Elixir process receives, without contacting TypeSafe AI.

```sh
elixir -e '
case System.get_env("TYPESAFE_API_KEY") do
  nil -> IO.puts("Key is missing")
  "" -> IO.puts("Key is empty")
  _ -> IO.puts("Key is set")
end'
```

`Key is set` means the variable has a value. Only an authenticated
request can confirm that the service accepts it.

### Restart after changing the key

These steps use `MyApp.TypeSafe` and `TYPESAFE_API_KEY`. If you configured
a second client, [check both clients](configuration.md#check-both-clients)
to identify which key needs replacing.

Exit IEx if it is running. Use the [shell command in step 4](#4-run-it)
to enter the correct key, then choose **one** of these paths in that shell.

- **Standalone IEx** — Run `iex` outside a Mix project and repeat the
  [standalone setup](#standalone-setup), including `Mix.install/1`.
- **Mix application** — Run `iex -S mix` in the directory containing
  `mix.exs`. The application starts the client for you.

In either session, check authentication without sending a ticket.

```elixir
TypeSafe.list_models(MyApp.TypeSafe)
```

`{:ok, models}` confirms that the service accepted the key. If you still
get a 401, check which [API key](https://console.typesafe.ai/keys) you
entered. For a deployed application, see [key rotation](configuration.md#rotate-an-api-key).

## Next steps

To build on this example, [inspect a complete response](responses.md),
[add an urgency score](questions.md#rank-urgency-with-score),
[send a photo](models-and-images.md#send-images), or
[process multiple tickets concurrently](configuration.md#bound-concurrent-work).

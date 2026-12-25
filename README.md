# TypeSafe for Elixir

[Hex](https://hex.pm/packages/typesafe_ai) · [API reference](https://hexdocs.pm/typesafe_ai/TypeSafe.html) · [Changelog](https://github.com/hfiguera/typesafe_ai/blob/main/CHANGELOG.md) · [GitHub](https://github.com/hfiguera/typesafe_ai)

Use [TypeSafe AI](https://docs.typesafe.ai) to turn text, structured data or
images into decisions your Elixir application can use. Its System One API
lets you ask several questions about the same input in one request. Jev is
the family of models that answers those questions.

For example, a support inbox can choose a team for a ticket and estimate
whether the customer wants a refund. Each answer comes back as an Elixir
struct under the question ID you chose.

[Try it without a key](guides/testing.md#try-a-question-in-iex) ·
[Build a Mix application](guides/getting-started.md)

## Try it in IEx

You need Elixir 1.18+, Erlang/OTP 27+ and a
[TypeSafe API key](https://console.typesafe.ai/keys).
If you haven't set `TYPESAFE_API_KEY`, run this command in Bash or Zsh.
Paste the key when prompted and press Enter. The input stays hidden.

```sh
printf 'TypeSafe API key ' && read -rs TYPESAFE_API_KEY && export TYPESAFE_API_KEY
```

If you pressed Enter without pasting a key, run the command again. You
can [check the key without printing it](guides/getting-started.md#check-the-key-without-printing-it).

Start `iex` in the same shell, outside a Mix project. Run this setup once
per session. It registers a client named `MyApp.TypeSafe`.

```elixir
Mix.install([{:typesafe_ai, "~> 0.2.0"}])

{:ok, _pid} =
  TypeSafe.Client.start_link(name: MyApp.TypeSafe, api_key: System.fetch_env!("TYPESAFE_API_KEY"))
```

If a `MatchError` contains `:configuration`, check for an empty key.
If it contains `{:already_started, pid}`, the client is already running.
Reuse it by running just the request below.

## Ask about a ticket

The `state` is the ticket both questions will read. Each key in `questions`
is a string ID you choose to look up the answer. Here `"team"` asks for
one label and `"refund"` uses Noul, a yes/no question that returns the
probability of yes. This example sends **one potentially billable request**.

```elixir
result = TypeSafe.system_one(MyApp.TypeSafe,
  state: "I was charged twice. Please refund the extra payment.",
  questions: %{
    "team" => TypeSafe.choice("Who should handle this?", %{
      "billing" => "Charges and refunds",
      "technical" => "Problems using the product"
    }),
    "refund" => TypeSafe.noul("Is the customer asking for a refund?")
  },
  retry: [max_attempts: 1]
)

case result do
  {:ok, response} ->
    {response.answers["team"].choice, response.answers["refund"].noul}

  {:error, error} ->
    {:error, error.kind, error.status}
end
```

A result like `{"billing", 0.99}` means the model chose the billing team and
estimated a 99% probability that the customer asked for a refund. Your app
decides what to do next. The evaluation itself never issues a refund.

To [inspect the full response](guides/responses.md#handle-a-live-result), enter
`result` in IEx. The `response` variable is local to the success branch.

Keep this session open to try the other guides. They use the same client
name, `MyApp.TypeSafe`. If you get `{:error, :http, 401}`, exit IEx, set the
correct key in your shell and [restart in the same mode](guides/getting-started.md#restart-after-changing-the-key).
See [troubleshooting](guides/errors-and-retries.md#troubleshooting) for other failures.

## Add it to an application

Add `{:typesafe_ai, "~> 0.2.0"}` to the dependencies in `mix.exs` and run
`mix deps.get`. Follow the [getting started guide](guides/getting-started.md)
to start one supervised client with your application and keep tests offline.
In the project, use `iex -S mix` and go straight to
[the request](#ask-about-a-ticket). Your application starts the client for you.

## Choose a question

In the table, `answer` is the result for one question. For example, inside
the success branch above, `answer = response.answers["team"]` gives you
the Choice answer and `answer.choice` gives you the selected team.

| What you want to know | Helper | What you read |
| --- | --- | --- |
| Which team should handle this? | `TypeSafe.choice/2` | `answer.choice` gives one of your labels |
| How urgent is it? | `TypeSafe.score/2` | `answer.score` gives a number on your scale, starting at 0 |
| Does the customer want a refund? | `TypeSafe.noul/1` | `answer.noul` gives the probability of yes, from 0 to 1 |
| Where is the item in the photo? | `TypeSafe.box/1` | `answer.box` gives four edges relative to the image size |

See [how to write questions and read answers](guides/questions.md) for
examples, including how to check that an item is present before using a Box.

## Where to go next

- [Choose a Jev version, send a photo, or use long context](guides/models-and-images.md).
  Jev 1.13, 1.14 and 1.16 support images. Box requires 1.14 or 1.16.
- [Configure a client](guides/configuration.md) for timeouts, connection pools,
  multiple API keys or a [hot upgrade from 0.1.1](guides/hot-upgrades.md).
- [Measure requests](guides/telemetry.md) and [tune performance](guides/performance.md).
- [Run the support triage example](guides/examples.md) to see how an application
  uses answers to route tickets and decide when a person should review them.

This independently maintained client uses Mint and Elixir's built-in `JSON`.
[MIT license](https://github.com/hfiguera/typesafe_ai/blob/main/LICENSE) · [Contributing](https://github.com/hfiguera/typesafe_ai/blob/main/CONTRIBUTING.md) · [Report an issue](https://github.com/hfiguera/typesafe_ai/issues)

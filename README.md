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
[TypeSafe API key](https://console.typesafe.ai/settings/keys).
If you haven't set `TYPESAFE_API_KEY`, run this command in Bash or Zsh.
Paste the key when prompted and press Enter. The input stays hidden.

```sh
printf 'TypeSafe API key ' && read -rs TYPESAFE_API_KEY && export TYPESAFE_API_KEY
```

Start a fresh `iex` session outside a Mix project. Paste the following code
into IEx. It sends **one potentially billable request**.

```elixir
Mix.install([{:typesafe_ai, "~> 0.2.0"}])

{:ok, _pid} =
  TypeSafe.Client.start_link(name: MyApp.TypeSafe, api_key: System.fetch_env!("TYPESAFE_API_KEY"))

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

To [inspect the full response](guides/responses.md), enter `result` in IEx.
Keep this session open to try the other guides. They use the same client
name, `MyApp.TypeSafe`. If you get `{:error, :http, 401}`, set the correct key
in your shell and start a fresh IEx session. See [troubleshooting](guides/errors-and-retries.md#troubleshooting)
for other failures.

## Add it to an application

Add `{:typesafe_ai, "~> 0.2.0"}` to the dependencies in `mix.exs` and run
`mix deps.get`. Follow the [getting started guide](guides/getting-started.md)
to start one supervised client with your application and keep tests offline.
In the project, use `iex -S mix` and start at `result =` in the example above.
Your application has already installed the dependency and started the client.

## Choose a question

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

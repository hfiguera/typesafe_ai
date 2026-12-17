# Testing without API calls

You can build questions, read sample answers and test your application
without a TypeSafe account. The examples here send nothing to TypeSafe AI.

## Try a question in IEx

Start `iex` outside a Mix project. Install the client once in this session.
The first install may download packages from Hex. If you're already in a
session with the library loaded, skip this line.

```elixir
Mix.install([{:typesafe_ai, "~> 0.2.0"}])
```

Paste these lines to build a yes/no question and read a simulated answer.
The sample JSON stands in for the service. The decoder checks that the
answer matches the question you asked.

```elixir
questions = %{"refund" => TypeSafe.noul("Is a refund requested?")}
{:ok, schema} = TypeSafe.Question.to_wire(questions)

body = JSON.encode!(%{
  model: "example",
  answers: %{refund: %{type: "noul", noul: 0.99}},
  usage: %{input_tokens: 20, output_tokens: 2}
})

{:ok, response} = TypeSafe.Response.decode(body, schema)
response.answers["refund"].noul
```

You should see `0.99`. Change `0.99` to `0.2` and run the block again.
You control the value, so you can test both sides of a decision threshold.
For live requests, `TypeSafe.system_one/2` handles encoding and decoding.

You can also check invalid input locally. For example, using the atom
`:refund` as a question ID instead of the string `"refund"` fails
validation before the client looks for a connection.

```iex
iex> questions = %{refund: TypeSafe.noul("Is a refund requested?")}
iex> {:error, error} = TypeSafe.system_one(:unused, state: "Hello", questions: questions)
iex> error.kind
:validation
```

## Test the inbox

Complete steps 1–3 of [Getting started](getting-started.md) first.
The example sets `:typesafe` to `:disabled` in the test environment, so
the supervisor skips the client and startup never reads an API key.

The inbox normally calls `TypeSafe.system_one/2`. Pass a function as the
second argument to `classify/2` to control the result in a test. The
function receives the client name and the request options. It can inspect
them before returning a response or an error.

Create `test/inbox_test.exs` in the example application.

```elixir
defmodule MyApp.InboxTest do
  use ExUnit.Case, async: true

  test "returns the selected team and refund probability" do
    evaluate = fn MyApp.TypeSafe, options ->
      assert options[:state] == %{message: "Please refund the extra charge."}
      assert %{"team" => %{type: :choice}, "refund" => %{type: :noul}} = options[:questions]

      {:ok,
       %TypeSafe.Response{
         model: "example",
         answers: %{
           "team" => %TypeSafe.Answer.Choice{
             choice: "billing",
             probabilities: %{"billing" => 1.0, "technical" => 0.0},
             confidence: 1.0
           },
           "refund" => %TypeSafe.Answer.Noul{noul: 0.99}
         },
         usage: %{input_tokens: 20, output_tokens: 2}
       }}
    end

    assert MyApp.Inbox.classify("Please refund the extra charge.", evaluate) ==
             {:ok, %{team: "billing", refund_probability: 0.99, model: "example"}}
  end

  test "passes a rate limit error back to the caller" do
    error = TypeSafe.Error.new(:http, "Rate limited", 429)
    evaluate = fn _client, _options -> {:error, error} end

    assert MyApp.Inbox.classify("Please help", evaluate) == {:error, error}
  end
end
```

Run `mix test test/inbox_test.exs`. Both tests should pass with or without
`TYPESAFE_API_KEY`. Each test supplies its own function, so they can run
concurrently without changing any shared settings.

These tests check how your code builds a request and handles its result.
To measure how accurately the model routes tickets, use a
[labeled evaluation](examples.md#measure-the-same-workflow). Live evaluations
use your account and may incur charges.

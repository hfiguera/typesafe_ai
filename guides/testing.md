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

A Noul answer gives the probability of yes. Suppose the question was
“Is the customer asking for a refund?” and the model returned `0.99`.
Try the decision your code would make with that answer.

```elixir
answer = %TypeSafe.Answer.Noul{noul: 0.99}

if answer.noul >= 0.9 do
  :review_refund_request
else
  :general_support
end
```

You should see `:review_refund_request`. Change `0.99` to `0.2` and run the
block again to see `:general_support`. The threshold is illustrative.
Use labeled tickets to pick one for your application.

To try a [live question](questions.md), first [start the named client](getting-started.md#standalone-setup).
Installing the library alone leaves the client stopped. To stay offline,
continue below.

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

To simulate a successful request or an error, let the test supply the
function that sends the request. In `lib/my_app/inbox.ex`, change the
following two lines.

1. Replace `def classify(message) do` with
   `def classify(message, evaluate \\ &TypeSafe.system_one/2) do`.
2. Replace `case TypeSafe.system_one(MyApp.TypeSafe,` with
   `case evaluate.(MyApp.TypeSafe,`.

Leave the request options and both response branches unchanged.
The dot in `evaluate.(...)` calls the function you passed in.
Calling `classify/1` still uses the real client. Tests call `classify/2`
with a function that checks the client name and options and returns
a controlled result.

### Complete testable inbox

If you prefer to copy the whole module, replace `lib/my_app/inbox.ex`
with this version. It includes both edits above.

```elixir
defmodule MyApp.Inbox do
  def classify(message, evaluate \\ &TypeSafe.system_one/2) do
    questions = %{
      "team" =>
        TypeSafe.choice("Which team should handle this ticket?", %{
          "billing" => "Charges, invoices and refunds",
          "technical" => "Problems using the product"
        }),
      "refund" => TypeSafe.noul("Does the customer ask for a refund?")
    }

    case evaluate.(MyApp.TypeSafe,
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

### Check success and failure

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

## Advanced integration with JSON

Skip this step for normal requests. `TypeSafe.system_one/2` handles encoding
and decoding for you. If you have a recorded JSON body, you can also
check it against your questions without a client. In the IEx session
from the [first example](#try-a-question-in-iex), try this sample body.

```elixir
questions = %{"refund" => TypeSafe.noul("Is a refund requested?")}
{:ok, schema} = TypeSafe.Question.to_wire(questions)

body = JSON.encode!(%{
  model: "example",
  answers: %{refund: %{type: "noul", noul: 0.99}},
  usage: %{input_tokens: 20, output_tokens: 2}
})

{:ok, decoded} = TypeSafe.Response.decode(body, schema)
decoded.answers["refund"].noul
```

The result is `0.99`. The decoder checks that each answer matches its
question ID and type.

## Ready for a live request?

The next guide builds three questions locally. To submit them, use
[standalone IEx](getting-started.md#standalone-setup) or
[start your Mix application](getting-started.md#4-run-it). Both paths
register `MyApp.TypeSafe`. Evaluations may incur charges.

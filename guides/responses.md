# Understanding responses

`TypeSafe.system_one/2` returns `{:ok, response}` or `{:error, error}`.
In the quick start and question guide, `result` holds the most recent
return value. Type `result` in the same IEx session to inspect it without
sending another request.

## Read the whole result

This sample comes from a real evaluation of the duplicate charge in the
README. After [installing the library](testing.md#try-a-question-in-iex),
paste the whole block into IEx to explore it without another request.
It sets both `result` and `response`, replacing any earlier values.

If you want to keep your own live result, skip to
[handling a live result](#handle-a-live-result).

```elixir
result =
  {:ok,
   %TypeSafe.Response{
     model: "jev-1.14.0",
     answers: %{
       "refund" => %TypeSafe.Answer.Noul{noul: 0.99},
       "team" => %TypeSafe.Answer.Choice{
         choice: "billing",
         probabilities: %{"billing" => 1.0, "technical" => 0.0},
         confidence: 1.0
       }
     },
     usage: %{input_tokens: 338, output_tokens: 47}
   }}

{:ok, response} = result
```

The sample is a known success, so the last line safely extracts the
`TypeSafe.Response` struct. Try these expressions one at a time in IEx.

```elixir
response.model
response.usage.input_tokens
response.answers["team"].choice
response.answers["refund"].noul
```

You should see `"jev-1.14.0"`, `338`, `"billing"` and `0.99` in that order.
The examples in `TypeSafe.Response`, `TypeSafe.Answer.Choice` and
`TypeSafe.Answer.Noul` use this same `response`.

## Handle a live result

Use the `result` from `TypeSafe.system_one/2` or the sample above. The
[quick start](https://hexdocs.pm/typesafe_ai/readme.html#ask-about-a-ticket)
and [three-question guide](questions.md#submit-all-three-questions)
both ask about `"team"` and `"refund"`. The first example in `TypeSafe` and
the [error guide](errors-and-retries.md#try-the-example) ask only about
`"refund"`. Each response contains just the **string IDs** you sent.

Looking up a missing ID returns `nil`. Check the answer types before
reading their fields. The last branch of the inner `case` lists the IDs
when neither example fits your request.

```elixir
case result do
  {:ok, current} ->
    case {current.answers["team"], current.answers["refund"]} do
      {%TypeSafe.Answer.Choice{} = team, %TypeSafe.Answer.Noul{} = refund} ->
        {team.choice, team.probabilities[team.choice], refund.noul}

      {_, %TypeSafe.Answer.Noul{} = refund} ->
        {:refund_probability, refund.noul}

      _ ->
        Map.keys(current.answers)
    end

  {:error, error} ->
    {:error, error.kind, error.status}
end
```

For a refund question alone you might see `{:refund_probability, 0.98}`.
To see just the IDs, replace the inner `case` with `Map.keys(current.answers)`.
Keep reads of `current` inside the success branch. An older `response`
in IEx still refers to the earlier request.

The sample gives `{"billing", 1.0, 0.99}`. The first number belongs to
the billing label. The second answers a different question, whether
the customer wants a refund. See [questions and answers](questions.md)
for the fields on each type.

## Probability and confidence

A Choice gives a probability for **each label**. Confidence summarizes
how concentrated those probabilities are across **all labels**.

For example, consider a ticket that mentions a return and a charge.
In [TypeSafe's Choice example](https://docs.typesafe.ai/primitives/choice),
billing leads with `0.54`, returns has `0.35` and shipping has `0.11`.
The reported confidence is `0.31`. Billing wins, but returns is also
plausible. This might be a good ticket to send to a person for review.

A confidence of `0.31` does not tell you that 31% of those decisions will
be correct. To choose a review threshold, try it on tickets with known
teams and count both the incorrect routes and the tickets sent for review.
Repeat the check after changing the model or the options.

## Check model and usage

For the [sample response](#read-the-whole-result) above, inspect these fields.

- `response.model` records the version that answered. The example requested
  the default alias `jev-latest`. [Aliases can move](models-and-images.md#choose-a-model).
- `response.usage.input_tokens` and `response.usage.output_tokens` count tokens
  for the successful attempt. Earlier attempts and failures may also consume
  quota. Use your account's billing records to check total charges.

If the service omits an answer or sends one of the wrong type, the client
returns an [error](errors-and-retries.md#failure-categories) with kind
`:invalid_response`. A successful response includes every question you sent.

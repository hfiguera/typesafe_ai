# Write questions and read answers

Choose a question by the kind of answer your application needs. For a support
ticket, you might need a department, a position on an urgency scale, or the
probability that the customer wants a refund.

| You need | Ask with | Read from the answer |
| --- | --- | --- |
| One label from a set | `TypeSafe.choice/2` | `.choice` |
| A value on an ordered scale | `TypeSafe.score/2` | `.score` |
| The probability of yes | `TypeSafe.noul/1` or `TypeSafe.noul/2` | `.noul` |
| A rectangle in an image | `TypeSafe.box/1` | `.box` |

## Before you start

Use the client named `MyApp.TypeSafe` from [standalone IEx](getting-started.md#standalone-setup)
or [your Mix application](getting-started.md#4-run-it).
If you came from the offline guide, start the client before continuing.
Run the next three examples in order in the same session. They build
questions locally. Only the final call to `TypeSafe.system_one/2` sends them.

## Choose a team with Choice

Give each option a stable string label that your code can use. Use the
description to explain how to distinguish similar options.

```elixir
team = TypeSafe.choice("Who should handle this?", %{
  "billing" => "Payments already made, including duplicate charges",
  "sales" => "Prices, quotes and plans before purchase",
  "technical" => "Problems using the product"
})
```

Supply 1–255 options. A description can be `nil` if the label is clear by
itself. The selected label will be one of these exact strings. The answer
also includes a probability for each label and a separate confidence value.

## Rank urgency with Score

Write 2–10 levels from lowest to highest. Use concrete differences that
would change how your team responds.

```elixir
urgency = TypeSafe.score("How quickly does this need attention?", [
  "Routine question that can wait",
  "Needs a reply today",
  "Work is blocked and needs immediate help"
])
```

These levels have indices 0, 1 and 2. A score of `1.4` falls between
“today” and “immediate”. It is a weighted average. For example, probabilities
of 0.1, 0.4 and 0.5 give `0 * 0.1 + 1 * 0.4 + 2 * 0.5 = 1.4`.

Adding a level changes the scale, so recheck any thresholds when you
change the question.

## Estimate a yes answer with Noul

Use `TypeSafe.noul("Does the customer ask for a refund?")` for a simple
question. If “yes” could mean several things, define both outcomes explicitly.

```elixir
refund = TypeSafe.noul("Does the customer ask for a refund?", %{
  "true" => "They ask for money back or a charge to be reversed.",
  "false" => "They only ask what a charge was for."
})
```

The optional map must contain exactly `"true"` and `"false"`. A value of
`0.98` means the model estimates a 98% probability of yes.
There is no separate confidence field. In Elixir even `0.0` is truthy, so
compare the value with a threshold before using it in an `if`.

## Submit all three questions

First define `team`, `urgency` and `refund` in the [preceding examples](#choose-a-team-with-choice).
The state can be a string, map or list. This call uses service quota
and may be billable.

```elixir
result = TypeSafe.system_one(MyApp.TypeSafe,
  state: %{
    subject: "Duplicate charge",
    message: "I paid twice. Please refund the extra payment today."
  },
  questions: %{"team" => team, "urgency" => urgency, "refund" => refund}
)

case result do
  {:ok, %{answers: answers}} ->
    team_answer = answers["team"]
    urgency_answer = answers["urgency"]
    refund_answer = answers["refund"]

    {team_answer.choice, urgency_answer.score, refund_answer.noul}

  {:error, error} ->
    {:error, error.kind, error.status}
end
```

A possible result is `{"billing", 1.4, 0.98}`. The variables ending in
`_answer` belong to the success branch. The original `team`, `urgency`
and `refund` variables still hold the questions.

### Inspect the answers in IEx

Run this block with the same `result` to see how close the decision was.
It makes no new request. It looks for a Choice named `"team"` and a Score
named `"urgency"`. If either is missing or has a different type, it lists
the question IDs you received.

```elixir
case result do
  {:ok, %{answers: answers}} ->
    case {answers["team"], answers["urgency"]} do
      {%TypeSafe.Answer.Choice{} = team_answer, %TypeSafe.Answer.Score{} = urgency_answer} ->
        %{
          team_probability: team_answer.probabilities[team_answer.choice],
          team_confidence: team_answer.confidence,
          middle_level: urgency_answer.legend["1"],
          middle_probability: urgency_answer.probabilities["1"]
        }

      _ ->
        {:available_questions, Enum.sort(Map.keys(answers))}
    end

  {:error, error} ->
    {:error, error.kind, error.status}
end
```

With the quick start's `result`, expect `{:available_questions, ["refund", "team"]}`.
To include urgency, [submit all three questions](#submit-all-three-questions).

The legend and probability maps use string keys. For the scale above,
`"1"` refers to the second level, “Needs a reply today”. [Compare
probability and confidence](responses.md#probability-and-confidence)
and use labeled tickets to decide when to ask for human review.

If one question depends on the answer to another, make a second request
with that answer in the new state. For independent tickets, use
[bounded concurrency](configuration.md#bound-concurrent-work).

## Locate an item with Box

On Jev 1.14 and 1.16, ask a Noul and a Box about the same image. A Box
always returns a rectangle, even when the item is absent. Check the Noul
answer first. See the [complete image example](models-and-images.md#locate-a-target-with-box)
for the upload and both questions.

For the 320 × 320 sample image, a left edge of `0.25` is 80 pixels from
the left. Multiply horizontal edges by width and vertical edges by height.

## Supply structured input

Instructions and descriptions can also be maps or lists. Use values that
Elixir's built-in `JSON` can encode. For a custom struct, select the fields
you intend to send or implement `JSON.Encoder`. A `Jason.Encoder`
implementation alone does not apply.

```elixir
TypeSafe.choice(
  %{task: "Choose a team", priority: "Prefer billing for payment issues"},
  %{"billing" => %{handles: ["payments", "refunds"]}, "technical" => nil}
)
```

The client validates your questions and encodes the input when you submit
the request. A local [validation error](errors-and-retries.md#failure-categories)
leaves the request unsent.

defmodule TypeSafe.Answer.Choice do
  @moduledoc """
  The label selected from the options you passed to `TypeSafe.choice/2`.

  * `:choice` is the selected string label from the question's criteria.
  * `:probabilities` maps every criterion label to a number from 0 to 1.
  * `:confidence` is a number from 0 to 1 supplied by the service and derived
    from the distribution. It is distinct from the selected label's probability.

  See [probability and confidence](guides/responses.md#probability-and-confidence)
  for an example of deciding when to ask for human review.

  In IEx, first bind `response` using the [sample result](guides/responses.md#read-the-whole-result).
  Then look up the probability of the chosen team.

  ```elixir
  %TypeSafe.Answer.Choice{choice: selected_team, probabilities: probabilities} =
    response.answers["team"]

  selected_probability = Map.fetch!(probabilities, selected_team)
  ```
  """
  @typedoc "A string label and its complete probability distribution and confidence."
  @type t :: %__MODULE__{
          choice: String.t(),
          probabilities: %{String.t() => number()},
          confidence: number()
        }
  @enforce_keys [:choice, :probabilities, :confidence]
  defstruct [:choice, :probabilities, :confidence]
end

defmodule TypeSafe.Answer.Score do
  @moduledoc """
  A rating on the scale you defined with `TypeSafe.score/2`.

  * `:score` is the probability-weighted level index. For `n` levels it ranges
    from 0 through `n - 1`, and may fall between levels.
  * `:probabilities` maps string indices such as `"0"` and `"1"` to probabilities.
  * `:legend` maps those same string indices to the service's level descriptions.
  * `:confidence` is a number from 0 to 1 derived by the service from the
    distribution, not an application-specific accuracy measurement.

  To try a simulated answer in IEx, [install the library](guides/testing.md#try-a-question-in-iex)
  and run this block. It sends no request.

  ```elixir
  sample_score = %TypeSafe.Answer.Score{
    score: 1.4,
    legend: %{"0" => "Routine", "1" => "Today", "2" => "Immediately"},
    probabilities: %{"0" => 0.1, "1" => 0.4, "2" => 0.5},
    confidence: 0.5
  }

  {sample_score.legend["1"], sample_score.probabilities["1"]}
  ```

  The result is `{"Today", 0.4}`. The key `"1"` selects the second level.
  The [weighted score](guides/questions.md#rank-urgency-with-score) of `1.4`
  falls between “Today” and “Immediately”. To inspect a live answer, use
  [the result from the questions guide](guides/questions.md#inspect-the-answers-in-iex).
  """
  @typedoc "A score, string-indexed probabilities and legend, and confidence."
  @type t :: %__MODULE__{
          score: number(),
          probabilities: map(),
          legend: map(),
          confidence: number()
        }
  @enforce_keys [:score, :probabilities, :legend, :confidence]
  defstruct [:score, :probabilities, :legend, :confidence]
end

defmodule TypeSafe.Answer.Noul do
  @moduledoc """
  The estimated probability of yes for a question built with `TypeSafe.noul/2`.

  The `:noul` field ranges from 0 to 1. There is no separate confidence
  field. Compare the value with a threshold before acting on it. Even
  `0.0` is truthy in Elixir.

  In IEx, first bind `response` using the [sample result](guides/responses.md#read-the-whole-result).

  ```elixir
  %TypeSafe.Answer.Noul{noul: probability} = response.answers["refund"]

  # Pick a threshold using your own labeled examples.
  refund_requested? = probability >= 0.8
  ```
  """
  @typedoc "The service's probability of yes."
  @type t :: %__MODULE__{noul: number()}
  @enforce_keys [:noul]
  defstruct [:noul]
end

defmodule TypeSafe.Answer.Box do
  @moduledoc """
  One rectangle returned for a `TypeSafe.box/1` question.

  `:box` contains normalized edges measured from the top-left. Multiply
  `:left` and `:right` by image width, and `:top` and `:bottom` by height.
  `:confidence` ranges from 0 to 1 or is `nil` when unavailable.
  A Box always contains a rectangle. Ask a separate Noul about presence
  before using these edges. See the [photo example](guides/models-and-images.md#locate-a-target-with-box).

  These edges mark the middle 50% of each dimension in a 640 × 480 image.

      iex> edges = %{left: 0.25, top: 0.25, right: 0.75, bottom: 0.75}
      iex> {width, height} = {640, 480}
      iex> {edges.left * width, edges.top * height, edges.right * width, edges.bottom * height}
      {160.0, 120.0, 480.0, 360.0}
  """
  @type t :: %__MODULE__{
          box: %{top: number(), bottom: number(), left: number(), right: number()},
          confidence: number() | nil
        }
  @enforce_keys [:box, :confidence]
  defstruct [:box, :confidence]
end

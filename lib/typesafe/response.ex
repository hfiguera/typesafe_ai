defmodule TypeSafe.Response do
  @moduledoc """
  The successful result of `TypeSafe.system_one/2`.

  To try these examples in IEx, paste the [sample result](guides/responses.md#read-the-whole-result)
  first. It binds `response` to a complete `TypeSafe.Response` struct.

  ## Read an answer by its question ID

  If the request included a question called `"team"`, look it up with
  `response.answers["team"]`. The question ID is a string. The answer
  itself is a struct with atom fields.

  ```elixir
  %TypeSafe.Answer.Choice{choice: selected_team} = response.answers["team"]
  ```

  In the sample, `selected_team` is `"billing"`. You can still reuse the
  `team` question from the [questions guide](guides/questions.md#choose-a-team-with-choice).

  | Question | Answer struct | Main field |
  | --- | --- | --- |
  | Choice | `TypeSafe.Answer.Choice` | `choice` |
  | Score | `TypeSafe.Answer.Score` | `score` |
  | Noul | `TypeSafe.Answer.Noul` | `noul` |
  | Box | `TypeSafe.Answer.Box` | `box` |

  The client checks that each question has exactly one answer of the
  expected type. Missing or extra answers, invalid values and inconsistent
  probability keys produce an `:invalid_response` error.

  ## Check the model and token usage

  - `response.model` identifies the model that answered. It may differ
    from an alias such as `"jev-latest"`.
  - `response.usage.input_tokens` and `response.usage.output_tokens` count
    tokens for the successful attempt only. Earlier attempts and failed
    requests are excluded. Use the service's billing records for totals.
  """
  alias TypeSafe.Answer.{Box, Choice, Noul, Score}
  alias TypeSafe.Error

  @typedoc "Model, typed answers, and token usage for one successful attempt."
  @type t :: %__MODULE__{
          model: String.t(),
          answers: %{String.t() => Box.t() | Choice.t() | Score.t() | Noul.t()},
          usage: %{input_tokens: non_neg_integer(), output_tokens: non_neg_integer()}
        }
  @enforce_keys [:model, :answers, :usage]
  defstruct [:model, :answers, :usage]

  @doc """
  Decodes a complete JSON response against a validated question schema.

  Obtain `schema` from `TypeSafe.Question.to_wire/1`; it uses atom field keys,
  not the string field keys produced by decoding a request's JSON. Normal client
  calls handle decoding automatically.

  Validates required fields, answer types, value ranges, and distribution keys.
  Probability sums tolerate rounding within 0.02 of 1. Returns a typed response
  or `{:error, %TypeSafe.Error{kind: :invalid_response}}`, omitting the raw body.

  ## Examples

      iex> {:ok, schema} = TypeSafe.Question.to_wire(%{"refund" => TypeSafe.noul("Refund requested?")})
      iex> body = ~s({"model":"jev-example","answers":{"refund":{"type":"noul","noul":0.9}},"usage":{"input_tokens":10,"output_tokens":2}})
      iex> {:ok, response} = TypeSafe.Response.decode(body, schema)
      iex> response.answers["refund"].noul
      0.9
      iex> response.usage
      %{input_tokens: 10, output_tokens: 2}
  """
  @doc group: "Advanced integration"
  @spec decode(binary(), map()) :: {:ok, t()} | {:error, Error.t()}
  def decode(body, schema) do
    with {:ok, %{"model" => model, "answers" => answers, "usage" => usage}} <- JSON.decode(body),
         true <- is_binary(model) and is_map(answers) and valid_usage?(usage),
         true <- Enum.sort(Map.keys(answers)) == Enum.sort(Map.keys(schema)),
         true <- Enum.all?(answers, fn {id, value} -> valid_answer?(value, schema[id]) end) do
      {:ok,
       %__MODULE__{
         model: model,
         answers: Map.new(answers, fn {id, a} -> {id, answer(a)} end),
         usage: %{input_tokens: usage["input_tokens"], output_tokens: usage["output_tokens"]}
       }}
    else
      _invalid -> {:error, Error.new(:invalid_response, "Invalid System One response")}
    end
  end

  defp valid_usage?(%{"input_tokens" => input, "output_tokens" => output}),
    do: is_integer(input) and input >= 0 and is_integer(output) and output >= 0

  defp valid_usage?(_usage), do: false

  defp valid_answer?(%{"type" => "noul", "noul" => value}, %{type: "noul"}),
    do: probability?(value)

  defp valid_answer?(
         %{
           "type" => "choice",
           "choice" => selected,
           "probabilities" => probs,
           "confidence" => confidence
         },
         %{type: "choice", criteria: criteria}
       ) do
    is_binary(selected) and Map.has_key?(criteria, selected) and probability?(confidence) and
      distribution?(probs, Map.keys(criteria))
  end

  defp valid_answer?(
         %{
           "type" => "score",
           "score" => score,
           "legend" => legend,
           "probabilities" => probs,
           "confidence" => confidence
         },
         %{type: "score", criteria: levels}
       ) do
    keys = Enum.map(0..(length(levels) - 1), &Integer.to_string/1)

    is_number(score) and score >= 0 and score <= length(levels) - 1 and
      probability?(confidence) and is_map(legend) and
      Enum.sort(Map.keys(legend)) == Enum.sort(keys) and
      distribution?(probs, keys)
  end

  defp valid_answer?(
         %{
           "type" => "box",
           "box" => %{"left" => left, "right" => right, "top" => top, "bottom" => bottom},
           "confidence" => confidence
         },
         %{type: "box"}
       ) do
    Enum.all?([left, right, top, bottom], &probability?/1) and left < right and top < bottom and
      (is_nil(confidence) or probability?(confidence))
  end

  defp valid_answer?(_answer, _schema), do: false

  defp distribution?(probs, keys) when is_map(probs) do
    values = Map.values(probs)

    Enum.sort(Map.keys(probs)) == Enum.sort(keys) and Enum.all?(values, &probability?/1) and
      abs(Enum.sum(values) - 1) < 0.02
  end

  defp distribution?(_probs, _keys), do: false
  defp probability?(value), do: is_number(value) and value >= 0 and value <= 1

  defp answer(%{"type" => "box", "box" => edges, "confidence" => confidence}) do
    %Box{
      box: %{
        left: edges["left"],
        right: edges["right"],
        top: edges["top"],
        bottom: edges["bottom"]
      },
      confidence: confidence
    }
  end

  defp answer(%{"type" => "noul"} = a), do: %Noul{noul: a["noul"]}

  defp answer(%{"type" => "choice"} = a),
    do: %Choice{
      choice: a["choice"],
      probabilities: a["probabilities"],
      confidence: a["confidence"]
    }

  defp answer(%{"type" => "score"} = a),
    do: %Score{
      score: a["score"],
      probabilities: a["probabilities"],
      confidence: a["confidence"],
      legend: a["legend"]
    }
end

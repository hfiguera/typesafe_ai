defmodule TypeSafe do
  @moduledoc """
  Ask questions about text, structured data or images using TypeSafe AI.

  Start a `TypeSafe.Client` once, then reuse it for calls to `system_one/2`.
  These examples use `MyApp.TypeSafe`. Start it in
  [standalone IEx](guides/getting-started.md#standalone-setup) or
  [your application](guides/getting-started.md#4-run-it).

  ## From a message to an answer

  A request has two parts. The **state** is the data you want the model to
  read. The **questions** map tells it what to decide. You choose a string
  ID for each question and use that same ID to retrieve its answer.
  This example asks a yes/no question (Noul) and may incur a charge.

  ```elixir
  result = TypeSafe.system_one(MyApp.TypeSafe,
    state: "I was charged twice. Please refund the extra payment.",
    questions: %{"refund" => TypeSafe.noul("Does the customer ask for a refund?")}
  )

  case result do
    {:ok, response} -> {:ok, response.answers["refund"].noul}
    {:error, error} -> {:error, error.kind, error.status}
  end
  ```

  Here `{:ok, 0.98}` would mean a 98% estimated probability of yes.
  Add more questions to the map to evaluate the same message in one request.
  You can also [try a simulated answer](guides/testing.md#try-a-question-in-iex)
  without an API key.

  ## Pick an answer type

  | Goal | Build a question | Read the result |
  | --- | --- | --- |
  | Select a label | `choice/2` | `TypeSafe.Answer.Choice` |
  | Rate on a scale | `score/2` | `TypeSafe.Answer.Score` |
  | Estimate the probability of yes | `noul/1` or `noul/2` | `TypeSafe.Answer.Noul` |
  | Locate an item in an image | `box/1` with `image/2` | `TypeSafe.Answer.Box` |

  [Compare all four question types](guides/questions.md) or
  [choose a model and send an image](guides/models-and-images.md).
  """
  alias TypeSafe.{Client, Error, Image, Model, Question, Request, Response}

  @doc """
  Asks the model to pick one of 1–255 labels you supply.

  Use Choice when the answer needs to be a known value, such as a team name.
  Read the selected label with `response.answers["team"].choice`.

  `instructions` can be a string, JSON-compatible map, or list. `criteria` is a
  map of non-empty string labels to descriptions; a description may be a string,
  map, list, or `nil` when the label needs no explanation.

  Construction performs no network I/O or validation. `system_one/2` validates
  the question before submitting it. Answers use `TypeSafe.Answer.Choice`.

  ## Examples

      iex> question = TypeSafe.choice("Which team?", %{"billing" => "Payments", "technical" => nil})
      iex> question.type
      :choice
      iex> question.criteria["billing"]
      "Payments"
  """
  @doc group: "Question helpers"
  @spec choice(Question.entry(), map()) :: Question.t()
  def choice(instructions, criteria),
    do: %Question{type: :choice, instructions: instructions, criteria: criteria}

  @doc """
  Rates the input on a scale of 2–10 levels that you define.

  List the levels from lowest to highest. The first level is 0. With three
  levels, `response.answers["urgency"].score` ranges from 0 to 2 and can
  fall between levels. See [how the score is calculated](guides/questions.md#rank-urgency-with-score).
  Instructions and level descriptions can contain structured JSON values.

  Questions are validated by `system_one/2`. Answers use `TypeSafe.Answer.Score`.

  ## Examples

      iex> question = TypeSafe.score("How urgent?", ["Routine", "Today", "Immediately"])
      iex> question.type
      :score
      iex> Enum.at(question.criteria, 2)
      "Immediately"
  """
  @doc group: "Question helpers"
  @spec score(Question.entry(), [Question.entry()]) :: Question.t()
  def score(instructions, criteria),
    do: %Question{type: :score, instructions: instructions, criteria: criteria}

  @doc """
  Builds a yes/no question for `system_one/2`.

  Read the probability of yes with `response.answers["refund"].noul`.
  Use a numeric comparison when branching on this value. Elixir treats
  every number, including `0.0`, as truthy.

  Optional criteria must contain exactly the string keys `"true"` and `"false"`.
  Omit criteria when the instructions alone explain the decision. The returned
  `TypeSafe.Answer.Noul` contains a value from 0 to 1, without a separate confidence.
  The caller chooses any threshold used to turn that probability into a decision.

  ## Examples

      iex> question = TypeSafe.noul("Is a refund requested?")
      iex> {question.type, question.criteria}
      {:noul, nil}

      iex> question = TypeSafe.noul("Urgent?", %{"true" => "Work is blocked", "false" => "Can wait"})
      iex> question.criteria["true"]
      "Work is blocked"
  """
  @doc group: "Question helpers"
  @spec noul(Question.entry(), map() | nil) :: Question.t()
  def noul(instructions, criteria \\ nil),
    do: %Question{type: :noul, instructions: instructions, criteria: criteria}

  @doc """
  Asks where a target appears in an image.

  See the [Box example](guides/models-and-images.md#locate-a-target-with-box)
  for a complete request including the image reference.

  Requires an image in `:assets` and Jev 1.14 or later. The answer is a
  `TypeSafe.Answer.Box`. Ask a separate Noul to check for presence, as a Box
  always returns a rectangle even if the target is absent.

      iex> TypeSafe.box("Locate the red square").type
      :box
  """
  @doc group: "Question helpers"
  @spec box(String.t() | map() | list()) :: Question.t()
  def box(instructions), do: %Question{type: :box, instructions: instructions}

  @doc """
  Wraps raw PNG or JPEG file bytes for the `:assets` option.

  Supply a format of `:png`, `:jpg` or `:jpeg`. Validation occurs on submission.
  For example, use `TypeSafe.image(File.read!("red-square.png"), :png)`. See the
  [sample image and upload example](guides/models-and-images.md#send-images).
  """
  @doc group: "Image inputs"
  @spec image(binary(), Image.format()) :: Image.t()
  def image(data, format), do: %Image{data: data, format: format}

  @doc """
  Returns the model names and aliases the service lists for your account.

  Success returns `{:ok, models}`, where each entry is a `TypeSafe.Model`.
  For failures, see `TypeSafe.Error`.

  Uses the client's endpoint, deadline and retry policy. An alias list can
  omit usable versioned IDs. Evaluations never require a discovery call.

  ```elixir
  case TypeSafe.list_models(MyApp.TypeSafe) do
    {:ok, models} -> Enum.map(models, & &1.name)
    {:error, error} -> {:error, error.kind, error.status}
  end
  ```
  """
  @doc group: "Evaluation"
  @spec list_models(GenServer.server()) :: {:ok, [Model.t()]} | {:error, Error.t()}
  def list_models(client), do: Client.evaluate(client, Request.list_models())

  @doc """
  Sends one or more questions about the same input to TypeSafe AI.

  Success returns `{:ok, %TypeSafe.Response{}}`. Use the string ID you sent
  to look up each answer, for example `response.answers["team"].choice`.
  Failures return `{:error, %TypeSafe.Error{}}`. See the
  [error handling examples](guides/errors-and-retries.md).

  `client` is a PID or registered name on the calling node. Requests use local
  monotonic deadlines; remote-node client references return `:unavailable`.

  ## Options

  * `:state` (required) — a string, map, or list of JSON-compatible values.
  * `:questions` (required) — a non-empty map from non-empty string IDs to
    `TypeSafe.Question` structs built with the question helpers.
  * `:model` — a non-empty model identifier overriding the client default.
  * `:long_context` — set to `true` to request the experimental 262k token
    limits for this request. Defaults to `false`.
  * `:assets` — nonempty map of reference strings to `TypeSafe.Image` values.
    Enables experimental image inputs. Reference each key in a string value
    in state, instructions or criteria.
  * `:asset_encoding` — `:multipart` (default) or `:json` (base64), with assets only.
  * `:timeout` — a positive overall deadline in milliseconds, overriding the
    client default. It starts after input encoding and includes queueing,
    connecting, uploads, response collection, and retry waits.
  * `:retry` — a `TypeSafe.Retry` struct or keyword policy. An override replaces
    the client policy; omitted fields use the retry defaults. Set
    `retry: [max_attempts: 1]` to disable retries.

  Unknown options are rejected. API keys are configured per client, never per
  request. Invalid questions or unencodable inputs produce validation errors
  before contacting the client. Custom structs require a native `JSON.Encoder`
  implementation or conversion to plain JSON-compatible data.

  ## Examples

  With a supervised client, this call asks for a single label. It can incur
  a charge. The retry setting limits it to one attempt.

  ```elixir
  TypeSafe.system_one(MyApp.TypeSafe,
    state: %{message: "Please reverse the duplicate charge."},
    questions: %{
      "team" => TypeSafe.choice("Which team?", %{"billing" => nil, "technical" => nil})
    },
    retry: [max_attempts: 1]
  )
  ```

  An empty question map fails locally, before the client opens a connection.

      iex> {:error, error} = TypeSafe.system_one(:unused_client, state: "Hello", questions: %{})
      iex> error.kind
      :validation
  """
  @doc group: "Evaluation"
  @spec system_one(GenServer.server(), keyword()) :: {:ok, Response.t()} | {:error, Error.t()}
  def system_one(client, opts) do
    with {:ok, request} <- Request.prepare(opts) do
      Client.evaluate(client, request)
    end
  end
end

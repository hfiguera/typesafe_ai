defmodule TypeSafe.Question do
  @moduledoc """
  A question to include in the `:questions` map of `TypeSafe.system_one/2`.

  Use the helper that matches the result your code needs. Each one builds a
  struct locally. You can reuse a question across many evaluations.

  | Helper | What to supply |
  | --- | --- |
  | `TypeSafe.choice/2` | A map of 1–255 string labels to descriptions. Use `nil` for a self-explanatory label. |
  | `TypeSafe.score/2` | A list of 2–10 levels in ascending order. |
  | `TypeSafe.noul/1` or `TypeSafe.noul/2` | A yes/no question, optionally with descriptions for both `"true"` and `"false"`. |
  | `TypeSafe.box/1` | A description of the target. Supply the image through `:assets` when you submit the request. |

  Put the meaning of the question in its instructions. The string ID you
  choose, such as `"refund"`, connects the answer to your code. The model
  does not use that ID to decide what you mean.

  Instructions and descriptions accept JSON-compatible strings, maps and
  lists. The client validates them at submission. See
  [write questions and read answers](guides/questions.md) for examples.
  """
  alias TypeSafe.Error

  @typedoc "An instruction or criterion value; `nil` is allowed only as a criterion."
  @type entry :: String.t() | map() | list() | nil
  @typedoc "Question data constructed by the public helpers."
  @type t :: %__MODULE__{
          type: :choice | :score | :noul | :box,
          instructions: entry(),
          criteria: term()
        }
  @enforce_keys [:type, :instructions]
  defstruct [:type, :instructions, :criteria]

  @doc """
  Validates question shapes and converts them to their wire representation.

  This is useful for integrations that also call `TypeSafe.Response.decode/2`.
  Normal callers use `TypeSafe.system_one/2`, which performs this step and JSON
  validation automatically. This function alone does not validate every nested
  value's JSON encoding.

  Returns `{:ok, schema}` with string question IDs and atom field keys, or
  `{:error, %TypeSafe.Error{kind: :validation}}`.

  ## Examples

      iex> TypeSafe.Question.to_wire(%{"refund" => TypeSafe.noul("Refund requested?")})
      {:ok, %{"refund" => %{type: "noul", instructions: "Refund requested?"}}}
  """
  @doc group: "Advanced integration"
  @spec to_wire(term()) :: {:ok, map()} | {:error, Error.t()}
  def to_wire(questions) when is_map(questions) and map_size(questions) > 0 do
    if Enum.all?(questions, &valid_pair?/1) do
      {:ok, Map.new(questions, fn {id, q} -> {id, wire(q)} end)}
    else
      invalid()
    end
  end

  def to_wire(_questions), do: invalid()

  defp valid_pair?({id, %__MODULE__{} = q}) when is_binary(id) and byte_size(id) > 0,
    do: not is_nil(q.instructions) and entry?(q.instructions) and criteria?(q.type, q.criteria)

  defp valid_pair?(_pair), do: false

  defp criteria?(:choice, criteria) when is_map(criteria) and map_size(criteria) in 1..255 do
    Enum.all?(criteria, fn {key, value} -> is_binary(key) and key != "" and entry?(value) end)
  end

  defp criteria?(:score, criteria) when is_list(criteria),
    do: length(criteria) in 2..10 and Enum.all?(criteria, &entry?/1)

  defp criteria?(:box, nil), do: true
  defp criteria?(:noul, nil), do: true

  defp criteria?(:noul, criteria) when is_map(criteria) do
    Map.keys(criteria) |> Enum.sort() == ["false", "true"] and
      Enum.all?(criteria, fn {_key, value} -> entry?(value) end)
  end

  defp criteria?(_type, _criteria), do: false
  defp entry?(entry), do: is_nil(entry) or is_binary(entry) or is_map(entry) or is_list(entry)

  defp wire(%__MODULE__{criteria: nil} = q),
    do: %{type: Atom.to_string(q.type), instructions: q.instructions}

  defp wire(q),
    do: %{type: Atom.to_string(q.type), instructions: q.instructions, criteria: q.criteria}

  defp invalid,
    do: {:error, Error.new(:validation, "Invalid questions, instructions, or criteria")}
end

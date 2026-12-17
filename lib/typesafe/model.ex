defmodule TypeSafe.Model do
  @moduledoc """
  A model or alias returned by `TypeSafe.list_models/1`.

  Use `model.name` as the `:model` option on a client or an evaluation.
  An alias can point to a different version over time. For repeatable
  comparisons, [choose an exact version](guides/models-and-images.md#choose-a-model)
  even if discovery lists only aliases.

  The service also returns a `description` and a `release_date`. The client
  preserves that date as a string, which can be an ISO 8601 date or a
  timestamp including its UTC offset.
  """
  alias TypeSafe.Error

  @enforce_keys [:name, :description, :release_date]
  defstruct [:name, :description, :release_date]

  @type t :: %__MODULE__{name: String.t(), description: String.t(), release_date: String.t()}

  @doc false
  @spec decode(binary()) :: {:ok, [t()]} | {:error, Error.t()}
  def decode(body) do
    with {:ok, %{"models" => models}} when is_list(models) <- JSON.decode(body),
         true <- Enum.all?(models, &valid?/1) do
      {:ok, Enum.map(models, &model/1)}
    else
      _invalid -> {:error, Error.new(:invalid_response, "Invalid model list")}
    end
  end

  defp valid?(%{"name" => name, "description" => description, "release_date" => date})
       when is_binary(name) and name != "" and is_binary(description) and is_binary(date),
       do:
         match?({:ok, _}, Date.from_iso8601(date)) or
           match?({:ok, _, _}, DateTime.from_iso8601(date))

  defp valid?(_entry), do: false

  defp model(entry) do
    %__MODULE__{
      name: entry["name"],
      description: entry["description"],
      release_date: entry["release_date"]
    }
  end
end

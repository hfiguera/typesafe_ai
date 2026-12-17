defmodule TypeSafe.Model do
  @moduledoc """
  A model or alias returned by `TypeSafe.list_models/1`.
  The service's `release_date` string is preserved as an ISO 8601 date or
  timestamp with a UTC offset. A list of aliases can omit supported versioned IDs.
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

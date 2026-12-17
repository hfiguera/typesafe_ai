unless System.argv() == ["--live"] do
  Mix.raise("Usage: mix run scripts/jev_smoke.exs --live (nine billable evaluations)")
end

{:ok, client} =
  TypeSafe.Client.start_link(
    api_key: System.fetch_env!("TYPESAFE_API_KEY"),
    retry: [max_attempts: 1]
  )

try do
  for {label, opts} <- TypeSafe.JevSmoke.cases() do
    case TypeSafe.system_one(client, opts) do
      {:ok, response} ->
        IO.inspect(%{
          requested: opts[:model],
          returned: response.model,
          case: label,
          answers: response.answers,
          usage: response.usage
        })

        if response.model != opts[:model], do: Mix.raise("Unexpected model for #{label}")

      {:error, error} ->
        Mix.raise("#{opts[:model]} #{label} failed: #{error.kind}, HTTP #{inspect(error.status)}")
    end
  end
after
  GenServer.stop(client)
end

defmodule TypeSafe.Guide do
  @moduledoc false

  # Read the actual examples so edits to a guide are exercised by mix test.
  def blocks(source, language \\ "elixir") do
    ~r/^```#{language}\n(.*?)^```/ms
    |> Regex.scan(source, capture: :all_but_first)
    |> List.flatten()
  end

  def examples(guide), do: blocks(File.read!("guides/#{guide}.md"))

  def example(guide, prefix) do
    [code] = Enum.filter(examples(guide), &String.starts_with?(&1, prefix))
    code
  end

  def module_examples(module) do
    {:docs_v1, _, _, _, %{"en" => docs}, _, _} = Code.fetch_docs(module)
    blocks(docs)
  end

  def module_example(module) do
    [code] = module_examples(module)
    code
  end

  def handle_ticket(%{
        line: "GET /v1/models " <> _,
        headers: %{"authorization" => "Bearer fixture"}
      }) do
    model = %{name: "jev-latest", description: "Stable", release_date: "2026-01-01"}
    {:reply, 200, JSON.encode!(%{models: [model]}), []}
  end

  def handle_ticket(%{headers: %{"authorization" => "Bearer fixture"}} = request) do
    body = JSON.decode!(request.body)

    case body["questions"] do
      %{"urgency" => %{"criteria" => [low, middle, high]}} ->
        score = %{
          type: "score",
          score: 1.4,
          confidence: 0.5,
          probabilities: %{"0" => 0.1, "1" => 0.4, "2" => 0.5},
          legend: %{"0" => low, "1" => middle, "2" => high}
        }

        ticket()
        |> put_in(["refund", :noul], 0.98)
        |> put_in(["team", :probabilities], %{
          "billing" => 0.8,
          "sales" => 0.2,
          "technical" => 0.0
        })
        |> put_in(["team", :confidence], 0.6)
        |> Map.put("urgency", score)
        |> reply()

      %{"team" => _} ->
        reply(ticket())

      %{"refund" => _} ->
        probability = if body["state"] == "How do I update my address?", do: 0.01, else: 0.99
        reply(%{refund: %{type: "noul", noul: probability}})
    end
  end

  def handle_ticket(_request), do: {:reply, 401, "", []}

  def ticket do
    %{
      "team" => %{
        type: "choice",
        choice: "billing",
        probabilities: %{"billing" => 1.0, "technical" => 0.0},
        confidence: 1.0
      },
      "refund" => %{type: "noul", noul: 0.99}
    }
  end

  def reply(answers, model \\ "jev-1.14.0") do
    body = %{model: model, answers: answers, usage: %{input_tokens: 338, output_tokens: 47}}
    {:reply, 200, JSON.encode!(body), []}
  end
end

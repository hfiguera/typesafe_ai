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

defmodule TypeSafe.JevSmoke do
  @moduledoc false

  @models ~w(jev-1.13.0 jev-1.14.0 jev-1.16.0)

  def cases do
    for model <- @models, {label, opts} <- [text: text(), image: image(model), long: long()] do
      {label, [model: model] ++ opts}
    end
  end

  defp text do
    [
      state: "Me cobraron dos veces. Por favor, devuelvan el pago duplicado.",
      questions: %{
        "team" => TypeSafe.choice("Which team?", %{"billing" => nil, "technical" => nil}),
        "urgency" => TypeSafe.score("How urgent?", ["Routine", "Urgent"]),
        "refund" => TypeSafe.noul("Is a refund requested?")
      }
    ]
  end

  defp image(model) do
    questions = %{"present" => TypeSafe.noul("Is there a red square?")}

    questions =
      if model == "jev-1.13.0",
        do: questions,
        else: Map.put(questions, "square", TypeSafe.box("Locate the red square."))

    [
      state: "sample-image-8cd1",
      assets: %{"sample-image-8cd1" => TypeSafe.image(square_png(), :png)},
      questions: questions
    ]
  end

  defp square_png, do: File.read!(Path.expand("../guides/assets/red-square.png", __DIR__))

  defp long do
    entries = String.duplicate("Status: pending.\n", 6_000)

    [
      long_context: true,
      state: entries <> "Status: approved.\n" <> entries,
      questions: %{"approved" => TypeSafe.noul("Is any entry approved?")}
    ]
  end
end

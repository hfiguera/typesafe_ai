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

  # A 160x160 red square centered on a 320x320 white RGB canvas.
  defp square_png do
    white = :binary.copy(<<255, 255, 255>>, 80)
    red = :binary.copy(<<255, 0, 0>>, 160)
    margin = :binary.copy(<<0>> <> :binary.copy(white, 4), 80)
    center = :binary.copy(<<0>> <> white <> red <> white, 160)

    IO.iodata_to_binary([
      <<137, 80, 78, 71, 13, 10, 26, 10>>,
      chunk("IHDR", <<320::32, 320::32, 8, 2, 0, 0, 0>>),
      chunk("IDAT", :zlib.compress([margin, center, margin])),
      chunk("IEND", "")
    ])
  end

  defp chunk(type, data),
    do: <<byte_size(data)::32, type::binary, data::binary, :erlang.crc32([type, data])::32>>

  defp long do
    entries = String.duplicate("Status: pending.\n", 6_000)

    [
      long_context: true,
      state: entries <> "Status: approved.\n" <> entries,
      questions: %{"approved" => TypeSafe.noul("Is any entry approved?")}
    ]
  end
end

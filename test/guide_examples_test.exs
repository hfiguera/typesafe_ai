defmodule TypeSafe.GuideExamplesTest do
  use ExUnit.Case, async: false

  alias TypeSafe.{Answer, Client, Guide, Response, TestServer}

  defp client(handler) do
    server = start_supervised!({TestServer, handler: handler})

    start_supervised!(
      {Client, name: MyApp.TypeSafe, api_key: "fixture", base_url: TestServer.url(server)}
    )
  end

  defp module_examples(module) do
    {:docs_v1, _, _, _, %{"en" => docs}, _, _} = Code.fetch_docs(module)
    Guide.blocks(docs)
  end

  defp module_example(module) do
    [code] = module_examples(module)
    code
  end

  test "the error reference handles the current result even after an offline validation error" do
    [simulate, handle] = module_examples(TypeSafe.Error)
    {_, simulated} = Code.eval_string(simulate)
    assert {:check_credentials, _} = Code.eval_string(handle, simulated)

    client(fn _ -> {:reply, 401, "", []} end)
    [_setup, request] = Guide.blocks(File.read!("README.md"))
    {{:error, :http, 401}, fresh} = Code.eval_string(request)
    assert {:check_credentials, _} = Code.eval_string(handle, fresh)

    [validation] = Guide.blocks(File.read!("guides/testing.md"), "iex")
    commands = for "iex> " <> line <- String.split(validation, "\n"), do: line
    {:validation, stale} = Code.eval_string(Enum.join(commands, "\n"))

    {{:error, :invalid_credentials}, latest} =
      Code.eval_string(Guide.example("errors-and-retries", "result ="), stale)

    assert latest[:error].kind == :validation
    assert {:check_credentials, _} = Code.eval_string(handle, latest)
  end

  test "the API and error guides pass refund-only results to the response guide" do
    client(fn _ -> Guide.reply(%{refund: %{type: "noul", noul: 0.98}}) end)
    {_, stale} = Code.eval_string(Guide.example("responses", "result ="))
    inspect_result = Guide.example("responses", "case result")
    [_simulate, handle] = module_examples(TypeSafe.Error)

    for request <- [module_example(TypeSafe), Guide.example("errors-and-retries", "result =")] do
      {{:ok, 0.98}, vars} = Code.eval_string(request, stale)
      assert {{:refund_probability, 0.98}, _} = Code.eval_string(inspect_result, vars)
      assert {result, _} = Code.eval_string(handle, vars)
      assert result == vars[:result]
    end

    {:ok, response} = stale[:result]
    team_only = %{response | answers: Map.take(response.answers, ["team"])}
    assert {["team"], _} = Code.eval_string(inspect_result, result: {:ok, team_only})
  end

  test "the sample replaces an earlier response and feeds the answer reference examples" do
    [sample, fields, handle] = Guide.examples("responses")
    {0.99, offline} = Code.eval_string(Guide.example("testing", "questions ="))
    stale = Keyword.put(offline, :response, offline[:decoded])

    for initial <- [[], stale] do
      {{:ok, response}, vars} = Code.eval_string(sample, initial)
      assert vars[:response] == response
      assert response.usage.input_tokens == 338
      expressions = String.split(fields, "\n", trim: true)

      assert {["jev-1.14.0", 338, "billing", 0.99], _} =
               Enum.map_reduce(expressions, vars, &Code.eval_string/2)

      assert {{"billing", 1.0, 0.99}, _} = Code.eval_string(handle, vars)

      assert {%Answer.Choice{choice: "billing"}, _} =
               Code.eval_string(module_example(Response), vars)

      assert {1.0, _} = Code.eval_string(module_example(Answer.Choice), vars)
      assert {true, _} = Code.eval_string(module_example(Answer.Noul), vars)
    end
  end

  test "the quick start and questions share a client and inspect the latest result" do
    client(fn request ->
      case JSON.decode!(request.body)["questions"] do
        %{"urgency" => %{"criteria" => [low, middle, high]}} ->
          score = %{
            type: "score",
            score: 1.4,
            confidence: 0.5,
            probabilities: %{"0" => 0.1, "1" => 0.4, "2" => 0.5},
            legend: %{"0" => low, "1" => middle, "2" => high}
          }

          Guide.ticket()
          |> put_in(["refund", :noul], 0.98)
          |> put_in(["team", :probabilities], %{
            "billing" => 0.8,
            "sales" => 0.2,
            "technical" => 0.0
          })
          |> put_in(["team", :confidence], 0.6)
          |> Map.put("urgency", score)
          |> Guide.reply()

        _ ->
          Guide.reply(Guide.ticket())
      end
    end)

    [_setup, request] = Guide.blocks(File.read!("README.md"))
    {{"billing", 0.99}, vars} = Code.eval_string(request)
    inspect_result = Guide.example("responses", "case result")
    assert {{"billing", 1.0, 0.99}, _} = Code.eval_string(inspect_result, vars)
    [team, urgency, refund, submit, inspect_answers, _structured] = Guide.examples("questions")
    {_, vars} = Code.eval_string(Enum.join([team, urgency, refund], "\n"), vars)
    {{"billing", 1.4, 0.98}, vars} = Code.eval_string(submit, vars)
    assert {{"billing", 0.8, 0.98}, _} = Code.eval_string(inspect_result, vars)
    {details, _} = Code.eval_string(inspect_answers, vars)
    assert details.middle_level == "Needs a reply today"
    assert details.middle_probability == 0.4
    assert details.team_probability == 0.8
    assert details.team_confidence == 0.6
  end

  test "a failed request cannot display stale answers or models" do
    client(fn _ -> {:reply, 401, "", []} end)
    {_, vars} = Code.eval_string(Guide.example("responses", "result ="))

    vars =
      Keyword.put(vars, :models, [
        %TypeSafe.Model{name: "stale", description: "", release_date: "2026-01-01"}
      ])

    for code <- [discovery_example() | model_examples()] do
      assert {{:error, :http, 401}, _} = Code.eval_string(code, vars)
    end

    {_, vars} = Code.eval_string(Guide.example("questions", "team ="), vars)
    {_, vars} = Code.eval_string(Guide.example("questions", "urgency ="), vars)
    {_, vars} = Code.eval_string(Guide.example("questions", "refund ="), vars)
    {{:error, :http, 401}, vars} = Code.eval_string(Guide.example("questions", "result ="), vars)

    for guide <- ["responses", "questions"] do
      assert {{:error, :http, 401}, _} =
               Code.eval_string(Guide.example(guide, "case result"), vars)
    end
  end

  defp discovery_example do
    {:docs_v1, _, _, _, _, _, docs} = Code.fetch_docs(TypeSafe)
    {_, _, _, %{"en" => doc}, _} = List.keyfind(docs, {:function, :list_models, 1}, 0)
    [code] = Guide.blocks(doc)
    code
  end

  defp model_examples do
    # Run from the repository root with the same PNG a reader downloads.
    Enum.map(Guide.examples("models-and-images"), fn code ->
      String.replace(code, ~s("red-square.png"), ~s("guides/assets/red-square.png"))
    end)
  end

  test "model discovery, the inline transcript and both image examples work in one session" do
    client(fn
      %{line: "GET " <> _} ->
        model = %{name: "jev-latest", description: "Stable", release_date: "2026-01-01"}
        {:reply, 200, JSON.encode!(%{models: [model]}), []}

      %{headers: %{"typesafe-danger-zone-long-context" => "true"}} ->
        Guide.reply(%{deadline: %{type: "noul", noul: 0.98}})

      %{headers: %{"typesafe-danger-zone-images" => "true"}, body: body} ->
        present = %{type: "noul", noul: 0.99}

        if String.contains?(body, "jev-1.13.0") do
          Guide.reply(%{present: present}, "jev-1.13.0")
        else
          box_reply(present.noul)
        end

      _ ->
        Guide.reply(%{refund: %{type: "noul", noul: 0.99}}, "jev-1.16.0")
    end)

    {results, _} = Enum.map_reduce(model_examples(), [], &Code.eval_string/2)

    assert [
             "jev-1.16.0",
             [{"jev-latest", _, "Stable"}],
             0.98,
             0.99,
             %{box: %{left: 0.25, bottom: 0.75}, confidence: 0.9}
           ] = results

    assert {["jev-latest"], _} = Code.eval_string(discovery_example())
  end

  test "the Box example ignores coordinates when presence is unlikely" do
    client(fn _ -> box_reply(0.1) end)
    assert {:needs_review, _} = Code.eval_string(List.last(model_examples()))
  end

  defp box_reply(probability) do
    edges = %{left: 0.25, top: 0.25, right: 0.75, bottom: 0.75}
    location = %{type: "box", box: edges, confidence: 0.9}
    present = %{type: "noul", noul: probability}
    Guide.reply(%{present: present, location: location}, "jev-1.16.0")
  end
end

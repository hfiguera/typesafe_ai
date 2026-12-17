defmodule TypeSafe.JevTest do
  use ExUnit.Case, async: true

  alias TypeSafe.Answer.{Box, Choice, Noul, Score}
  alias TypeSafe.{Client, Config, Error, Model, Question, Request, Response, TestServer}

  @pins ~w(jev-1.13.0 jev-1.14.0 jev-1.16.0)
  @names @pins ++ ~w(jev-latest jev-preview custom-next)
  @images "typesafe-danger-zone-images"
  @long "typesafe-danger-zone-long-context"
  @body_limit 32 * 1024 * 1024
  @edges %{left: 0, right: 1, top: 0.3, bottom: 0.9}
  @box %{type: "box", box: @edges, confidence: nil}
  @usage %{input_tokens: 7, output_tokens: 1}
  @model %{name: "jev-preview", description: "Preview", release_date: "2026-12-16"}

  defp client(handler, opts \\ []) do
    owner = self()

    server =
      start_supervised!(
        {TestServer,
         handler: fn req ->
           send(owner, {:request, req})
           handler.(req)
         end}
      )

    config = [base_url: TestServer.url(server) <> "/proxy/", api_key: "secret"]
    start_supervised!({Client, Keyword.merge(config, opts)})
  end

  defp evaluate(client, opts \\ []) do
    defaults = [state: "photo", questions: %{"check" => TypeSafe.noul("Is there a mug?")}]
    TypeSafe.system_one(client, Keyword.merge(defaults, opts))
  end

  defp success(_req), do: {:reply, 200, TestServer.success(), []}

  for size <- [1, 2] do
    @size size
    test "pool_size #{@size} sends text over 32 MiB to a custom endpoint" do
      client = client(&success/1, pool_size: @size)
      state = :binary.copy("x", @body_limit)

      assert {:ok, _} = evaluate(client, state: state)
      assert_receive {:request, request}
      assert request.line == "POST /proxy/v1/systemone HTTP/1.1"
      assert byte_size(request.body) > @body_limit
      assert request.headers["content-length"] == Integer.to_string(byte_size(request.body))
      assert JSON.decode!(request.body)["state"] == state
    end

    test "pool_size #{@size} sends each model unchanged and preserves the returned ID" do
      client = client(&success/1, pool_size: @size, model: "jev-1.14.0")

      for model <- @names do
        assert {:ok, %{model: "test-model"}} = evaluate(client, model: model)
        assert_receive {:request, request}
        assert request.line == "POST /proxy/v1/systemone HTTP/1.1"
        assert JSON.decode!(request.body)["model"] == model
        refute Map.has_key?(request.headers, @long)
        refute Map.has_key?(request.headers, @images)
      end

      assert {:ok, _} = evaluate(client, long_context: false)
      assert_receive {:request, next}
      assert JSON.decode!(next.body)["model"] == "jev-1.14.0"
      refute Map.has_key?(next.headers, @long)
    end

    test "pool_size #{@size} checks Box against the effective pin and decodes mixed batches" do
      answers = %{
        locate: @box,
        present: %{type: "noul", noul: 1},
        color: %{type: "choice", choice: "red", confidence: 1, probabilities: %{red: 1}},
        size: %{
          type: "score",
          score: 0,
          confidence: 1,
          probabilities: %{"0" => 1, "1" => 0},
          legend: %{"0" => "small", "1" => "big"}
        }
      }

      handler = fn _ ->
        {:reply, 200, JSON.encode!(%{model: "resolved", answers: answers, usage: @usage}), []}
      end

      client = client(handler, pool_size: @size, model: "jev-1.13.0")

      opts = [
        assets: %{"photo" => TypeSafe.image("bytes", :png)},
        asset_encoding: :json,
        questions: %{
          "locate" => TypeSafe.box("Find the mug"),
          "present" => TypeSafe.noul("Mug?"),
          "color" => TypeSafe.choice("Color?", %{"red" => nil}),
          "size" => TypeSafe.score("Size?", ["small", "big"])
        }
      ]

      assert {:error, %Error{kind: :validation}} = evaluate(client, opts)
      refute_received {:request, _}

      for model <- @names -- ["jev-1.13.0"] do
        assert {:ok,
                %{
                  answers: %{
                    "locate" => %Box{box: @edges, confidence: nil},
                    "present" => %Noul{},
                    "color" => %Choice{},
                    "size" => %Score{}
                  }
                }} =
                 evaluate(client, [model: model] ++ opts)

        assert_receive {:request, req}
        parsed = JSON.decode!(req.body)
        assert parsed["model"] == model

        assert parsed["questions"]["locate"] == %{
                 "type" => "box",
                 "instructions" => "Find the mug"
               }

        assert req.headers[@images] == "true"
        refute Map.has_key?(req.headers, @long)
      end
    end
  end

  test "Box rejects a 1.13 override, missing images and criteria" do
    client = client(&success/1, model: "jev-1.16.0")
    questions = %{"locate" => TypeSafe.box("Mug")}
    assert {:error, %Error{kind: :validation}} = evaluate(client, questions: questions)

    assert {:error, %Error{kind: :validation}} =
             evaluate(client,
               questions: questions,
               model: "jev-1.13.0",
               assets: %{"photo" => TypeSafe.image("bytes", :jpeg)}
             )

    assert {:error, %Error{kind: :validation}} =
             Question.to_wire(%{"q" => %{TypeSafe.box("Mug") | criteria: []}})

    refute_received {:request, _}
  end

  test "Box checks confidence and edge ranges, order and required fields" do
    {:ok, schema} = Question.to_wire(%{"target" => TypeSafe.box("mug")})

    decode = fn answer ->
      body = JSON.encode!(%{model: "jev-1.16.0", usage: @usage, answers: %{target: answer}})
      Response.decode(body, schema)
    end

    for confidence <- [nil, 0, 0.75, 1] do
      assert {:ok, %{answers: %{"target" => %Box{box: @edges, confidence: ^confidence}}}} =
               decode.(%{@box | confidence: confidence})
    end

    for bad <- [
          Map.delete(@box, :confidence),
          %{@box | confidence: -0.1},
          %{@box | confidence: 1.2},
          %{@box | confidence: "none"},
          %{@box | type: "noul"},
          %{@box | box: nil},
          %{@box | box: Map.delete(@edges, :top)},
          %{@box | box: %{@edges | top: 0.9}},
          %{@box | box: %{@edges | bottom: 0.1}},
          %{@box | box: %{@edges | left: 1}},
          %{@box | box: %{@edges | left: -1}},
          %{@box | box: %{@edges | right: 1.1}},
          %{@box | box: %{@edges | top: "0"}}
        ] do
      assert {:error, %Error{kind: :invalid_response}} = decode.(bad)
    end
  end

  test "JSON images and long context work on each pin, including references in nested values" do
    client = client(&success/1)
    image = TypeSafe.image(<<0, 255, 1>>, :jpg)
    assets = %{"photo" => image, "badge" => image, "ref-目" => image}

    questions = %{
      "check" =>
        TypeSafe.noul(
          %{examples: ["like badge here"]},
          %{"true" => [%{ref: "ref-目"}], "false" => "other"}
        )
    }

    for model <- @pins do
      assert {:ok, _} =
               evaluate(client,
                 model: model,
                 state: [%{a: "photo photo"}],
                 questions: questions,
                 assets: assets,
                 asset_encoding: :json,
                 long_context: true
               )

      assert_receive {:request, req}
      assert req.headers[@long] == "true"
      assert req.headers[@images] == "true"
      assert req.headers["content-type"] == "application/json"
      assert req.headers["content-length"] == to_string(byte_size(req.body))
      parsed = JSON.decode!(req.body)
      assert parsed["model"] == model
      assert parsed["state"] == [%{"a" => "photo photo"}]

      assert parsed["assets"] ==
               Map.new(assets, fn {key, _} ->
                 {key, %{"type" => "image", "format" => "jpg", "data_base64" => "AP8B"}}
               end)
    end
  end

  test "multipart preserves file bytes and request headers through retries" do
    client =
      client(fn
        %{index: 1} -> {:reply, 429, "{}", [{"retry-after", "0"}]}
        req -> success(req)
      end)

    png = <<137, "PNG\r\n", 26, 10, 0, 255>>
    jpg = <<255, 216, 255, 224, 0, 255, 217>>
    assets = %{"photo" => TypeSafe.image(png, :png), "ref" => TypeSafe.image(jpg, :jpeg)}

    assert {:ok, _} =
             evaluate(client, assets: assets, state: ["photo", "ref"], long_context: true)

    assert_receive {:request, first}
    assert_receive {:request, second}
    assert first.body == second.body
    assert first.headers == second.headers
    assert first.headers[@images] == "true"
    assert first.headers[@long] == "true"
    assert first.headers["content-length"] == to_string(byte_size(first.body))
    assert "multipart/form-data; boundary=" <> boundary = first.headers["content-type"]

    assert ["", request, part1, part2, "--\r\n"] =
             :binary.split(first.body, "--" <> boundary, [:global])

    [headers, json] = :binary.split(request, "\r\n\r\n")
    assert headers =~ ~s(name="request")
    assert headers =~ "Content-Type: application/json"
    parsed = JSON.decode!(json)
    assert parsed["state"] == ["photo", "ref"]
    names = Enum.map(parsed["assets"], fn {_, entry} -> entry["part"] end)
    assert Enum.sort(names) == ["image-0", "image-1"]

    for {key, mime, data} <- [{"photo", "image/png", png}, {"ref", "image/jpeg", jpg}] do
      name = parsed["assets"][key]["part"]
      part = Enum.find([part1, part2], &String.contains?(&1, ~s(name="#{name}")))
      [head, content] = :binary.split(part, "\r\n\r\n")
      assert head =~ "Content-Type: #{mime}"
      assert content == data <> "\r\n"
    end

    assert {:ok, _} = evaluate(client)
    assert_receive {:request, plain}
    refute Map.has_key?(plain.headers, @long)
    refute Map.has_key?(plain.headers, @images)
    refute Map.has_key?(JSON.decode!(plain.body), "assets")
  end

  test "raw image bytes outside assets fail safely and legacy text validation is preserved" do
    for bytes <- [<<255>>, <<231, 144>>] do
      assert {:error, %Error{kind: :validation}} = evaluate(:absent, state: %{photo: bytes})
    end

    assert {:ok, _} = Question.to_wire(%{"q" => TypeSafe.score("?", [nil, "high"])})

    for invalid <- [TypeSafe.noul("?", %{"true" => "yes"}), TypeSafe.score(nil, ["a", "b"])] do
      assert {:error, %Error{kind: :validation}} = Question.to_wire(%{"q" => invalid})
    end
  end

  test "rejects invalid options and references without revealing data or submitting" do
    image = TypeSafe.image("private-bytes", :png)
    refute inspect(image) =~ "private-bytes"

    for opts <- [
          [long_context: nil],
          [long_context: 1],
          [asset_encoding: :json],
          [assets: %{}],
          [assets: nil],
          [assets: %{"photo" => image}, asset_encoding: :raw],
          [assets: %{"photo" => TypeSafe.image("", :jpeg)}],
          [assets: %{"photo" => TypeSafe.image("private-bytes", :gif)}],
          [assets: %{"photo" => "private-bytes"}],
          [assets: %{photo: image}],
          [assets: %{" " => image}],
          [assets: %{<<255>> => image}],
          [assets: %{"photo" => image, "unused" => image}],
          [assets: %{"photo" => image, "hot" => image}],
          [assets: %{"photo" => image}, state: %{"photo" => "text"}],
          [assets: %{"check" => image}],
          [assets: %{"noul" => image}],
          [
            assets: %{"photo" => image},
            state: "",
            questions: %{"q" => TypeSafe.choice("?", %{"photo" => nil})}
          ]
        ] do
      assert {:error, %Error{kind: :validation} = error} = evaluate(:absent, opts)
      refute inspect(error) =~ "private-bytes"
    end
  end

  test "the live smoke cases encode offline with only supported features on each pin" do
    cases = TypeSafe.JevSmoke.cases()
    expected = for model <- @pins, label <- [:text, :image, :long], do: {model, label}
    assert Enum.map(cases, fn {label, opts} -> {opts[:model], label} end) == expected

    for {label, opts} <- cases do
      assert opts[:model] in @pins
      assert {:ok, prepared} = Request.prepare(opts)
      assert {:ok, request} = Request.encode_body(prepared, "other")
      assert {@long, "true"} in request.headers == (label == :long)
      assert {@images, "true"} in request.headers == (label == :image)
      assert prepared.box == (label == :image and opts[:model] != "jev-1.13.0")

      if label == :image do
        assert <<137, "PNG", 13, 10, 26, 10, 13::32, "IHDR", 320::32, 320::32, _::binary>> =
                 opts[:assets]["sample-image-8cd1"].data
      end
    end
  end

  test "the default and US API hosts enforce the inclusive 32 MiB text body limit" do
    opts = [state: "", questions: %{"check" => TypeSafe.noul("?")}]
    {:ok, empty} = Request.prepare(opts)
    {:ok, default} = Config.new(api_key: "secret")
    {:ok, us} = Config.new(api_key: "secret", base_url: "https://API.US.TypeSafe.ai:443/")
    overhead = IO.iodata_length(Request.body(empty, default.model))
    state = :binary.copy("x", @body_limit - overhead)
    {:ok, exact} = Request.prepare(Keyword.put(opts, :state, state))
    {:ok, over} = Request.prepare(Keyword.put(opts, :state, state <> "x"))

    for config <- [default, us] do
      endpoint = Config.endpoint_type(config)
      assert {:ok, encoded} = Request.encode_body(exact, config.model, endpoint)
      assert byte_size(encoded.body) == @body_limit

      assert {:error, %Error{kind: :validation}} =
               Request.encode_body(over, config.model, endpoint)
    end
  end

  test "custom endpoints still limit image files and bodies including framing and base64 expansion" do
    size = 16 * 1024 * 1024
    bytes = :binary.copy("a", size)
    image = TypeSafe.image(bytes, :png)
    opts = [state: ["photo", "ref"], questions: %{"q" => TypeSafe.noul("?")}]
    assert {:ok, _} = Request.prepare([assets: %{"photo" => image}] ++ opts)

    assert {:error, %Error{kind: :validation}} =
             Request.prepare([assets: %{"photo" => TypeSafe.image(bytes <> "a", :png)}] ++ opts)

    assets = %{"photo" => image, "ref" => TypeSafe.image(binary_part(bytes, 0, size - 1), :jpg)}

    assert {:error, %Error{kind: :validation}} =
             Request.prepare([assets: assets, asset_encoding: :json] ++ opts)

    client = client(&success/1)

    assert {:error, %Error{kind: :validation}} =
             TypeSafe.system_one(client, [assets: assets] ++ opts)

    refute_received {:request, _}
  end

  test "reference limits count UTF-8 bytes for individual keys and the entire map" do
    image = TypeSafe.image("data", :png)
    key = String.duplicate("é", 512)
    assert {:ok, _} = evaluate(client(&success/1), state: key, assets: %{key => image})
    too_long = key <> "a"

    assert {:error, %Error{kind: :validation}} =
             evaluate(:absent, state: too_long, assets: %{too_long => image})

    assets =
      Map.new(1..65, fn index ->
        {String.pad_leading(to_string(index), 1024, "a"), image}
      end)

    assert {:error, %Error{kind: :validation}} =
             evaluate(:absent, state: Map.keys(assets), assets: assets)
  end

  test "model listing applies the client's deadline to retries" do
    client = client(fn _ -> {:reply, 429, "", [{"retry-after", "60"}]} end, timeout: 5_000)
    assert {:error, %Error{kind: :timeout}} = TypeSafe.list_models(client)
    assert_receive {:request, _}
    refute_received {:request, _}
  end

  test "model discovery reuses client path, authorization, pool and retry policy" do
    client =
      client(
        fn
          %{index: 1} -> {:reply, 529, "{}", [{"retry-after", "0"}]}
          _ -> {:reply, 200, JSON.encode!(%{models: [@model]}), []}
        end,
        pool_size: 2
      )

    assert {:ok,
            [%Model{name: "jev-preview", description: "Preview", release_date: "2026-12-16"}]} =
             TypeSafe.list_models(client)

    for _ <- 1..2 do
      assert_receive {:request, req}
      assert req.line == "GET /proxy/v1/models HTTP/1.1"
      assert req.headers["authorization"] == "Bearer secret"
      assert req.body == ""
      refute Map.has_key?(req.headers, "content-type")
    end
  end

  test "discovery preserves ISO timestamps from the live API alongside date-only releases" do
    timestamp = "2026-10-22T02:00:00+00:00"
    latest = %{@model | name: "jev-latest", release_date: timestamp}
    client = client(fn _ -> {:reply, 200, JSON.encode!(%{models: [latest, @model]}), []} end)

    assert {:ok, [%Model{release_date: ^timestamp}, %Model{release_date: "2026-12-16"}]} =
             TypeSafe.list_models(client)
  end

  test "model listing respects the response limit and redacts invalid payloads" do
    client = client(fn _ -> {:reply, 200, "secret body", []} end, max_response_bytes: 5)
    assert {:error, %Error{kind: :invalid_response} = error} = TypeSafe.list_models(client)
    refute inspect(error) =~ "secret"
  end

  test "model discovery rejects incomplete or malformed entries and accepts an empty list" do
    assert {:ok, []} = Model.decode(~s({"models":[]}))

    for body <- [
          "invalid",
          "{}",
          ~s({"models":{}}),
          ~s({"models":[null]}),
          JSON.encode!(%{models: [Map.delete(@model, :name)]}),
          JSON.encode!(%{models: [@model, %{@model | release_date: "2026-02-30"}]}),
          JSON.encode!(%{models: [%{@model | release_date: "2026-10-22T25:00:00+00:00"}]}),
          JSON.encode!(%{models: [%{@model | description: 123}]})
        ] do
      assert {:error, %Error{kind: :invalid_response}} = Model.decode(body)
    end
  end
end

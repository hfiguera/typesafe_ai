# Jev models, images and long context

Jev is the family of models that answers your System One questions.
Use the default `jev-latest` for your first request. If you need the same
version across runs, choose an exact model ID. If you need to locate an
object, choose a version that supports Box.

## Before you start

Use the client named `MyApp.TypeSafe` from [standalone IEx](getting-started.md#standalone-setup)
or [your Mix application](getting-started.md#4-run-it).
Each call to `TypeSafe.system_one/2` sends the supplied input to TypeSafe AI
and may incur a charge. Use files you have permission to share.
If a call fails, the examples return a tuple such as `{:error, :http, 401}`.
Check [troubleshooting](errors-and-retries.md#troubleshooting) before retrying.

## Choose a model

| If you want to… | Use | Why |
| --- | --- | --- |
| Try the service and follow stable updates | Omit `:model` | The client uses `jev-latest`. |
| Keep behavior tied to a tested release | Pin an ID such as `"jev-1.14.0"` | You control when to change versions and recheck thresholds. |
| Evaluate an upcoming release | Set `model: "jev-preview"` on a trial call | You can compare it with the default without changing other calls. |

### Features by version

| Public ID | Choice, Score, Noul | Images and long context | Box |
| --- | --- | --- | --- |
| `jev-1.13.0` | Yes | Opt in | No |
| `jev-1.14.0` | Yes | Opt in | Opt in with images |
| `jev-1.16.0` | Yes | Opt in | Opt in with images |

As of December 16, 2026, [TypeSafe's model catalog](https://docs.typesafe.ai/models)
lists `jev-latest` (the client default) as 1.14 and `jev-preview` as 1.16.
Aliases can move. The first LTSafe model, `jev-1.16.0`, has a guaranteed
lifespan through at least December 16, 2028. Images, Box and long context
remain experimental even on LTSafe.

Pin a version on the supervised client with `model: "jev-1.16.0"` or override
the model for a single call. The next call uses the client default again.

```elixir
case TypeSafe.system_one(MyApp.TypeSafe,
       model: "jev-1.16.0",
       state: "Please reverse the duplicate payment.",
       questions: %{"refund" => TypeSafe.noul("Is a refund requested?")}
     ) do
  {:ok, response} -> response.model
  {:error, error} -> {:error, error.kind, error.status}
end
```

The example returns the model ID on success. Record it alongside the
requested name when comparing results. A model change can shift probabilities
and confidence even when the result types stay the same. Check existing
thresholds against labeled examples before switching a production pin.

### Discover names

```elixir
case TypeSafe.list_models(MyApp.TypeSafe) do
  {:ok, models} ->
    for model <- models, do: {model.name, model.release_date, model.description}

  {:error, error} ->
    {:error, error.kind, error.status}
end
```

This authenticated `GET /v1/models` uses the client's endpoint, pool, timeout,
response limit and retry policy. It returns `{:ok, models}` with a list of `TypeSafe.Model` structs or
`{:error, %TypeSafe.Error{}}`. The client preserves `release_date`
as supplied, either an ISO 8601 date or a timestamp with a UTC offset.
The list may contain only aliases.
You can still pass an exact ID, a custom model or a future release directly.
The client never calls discovery implicitly or falls back to another model.

## Longer inputs

If a transcript exceeds the usual token limits, set `long_context: true`
on that call. The client sends `TypeSafe-Danger-Zone-Long-Context: true`
for that request only. Try a short sample first to keep token usage low.
This example builds the transcript in memory.

```elixir
transcript = """
Customer: Can you finish the migration by Friday?
Support: Yes, we'll finish by Friday at noon.
Customer: Thanks for confirming.
"""

case TypeSafe.system_one(MyApp.TypeSafe,
       state: transcript,
       questions: %{"deadline" => TypeSafe.noul("Was a deadline agreed?")},
       long_context: true,
       timeout: 60_000
     ) do
  {:ok, response} -> response.answers["deadline"].noul
  {:error, error} -> {:error, error.kind, error.status}
end
```

A number close to 1 means the model found an agreement. To try a longer
transcript, replace the sample assignment with
`transcript = File.read!("transcript.txt")` using your own file path.

The default limits are 64k tokens for state plus all questions and 32k
for state plus any one question. Opting in raises both to 262k. The server
counts tokens. This option leaves the TypeSafe API's 32 MiB request body
limit in place. [Custom hosts](configuration.md#tls-and-endpoints) set their
own limits for text-only requests.

## Send images

[Download the sample PNG](assets/red-square.png) and save it as
`red-square.png` in your working directory. It shows a red square in the
center of a 320 × 320 white canvas. In IEx, `File.cwd!()` tells you where
to save the file. Check that `File.exists?("red-square.png")` returns `true`.

Give the image a reference and use it in two places.

1. Put the reference in the state where you want the model to see the image.
2. Use the same reference as a key in `:assets`. Its value is the image
   built from the raw file bytes and format.

The client sends the file and the question together. The service never
needs access to your local path.

```elixir
ref = Base.url_encode64(:crypto.strong_rand_bytes(18))

case TypeSafe.system_one(MyApp.TypeSafe,
       model: "jev-1.13.0",
       state: %{photo: ref},
       assets: %{ref => TypeSafe.image(File.read!("red-square.png"), :png)},
       questions: %{"present" => TypeSafe.noul("Is there a red square?")}
     ) do
  {:ok, response} -> response.answers["present"].noul
  {:error, error} -> {:error, error.kind, error.status}
end
```

A number close to 1 means the model sees the square.
To use your own JPEG, pass `TypeSafe.image(File.read!("photo.jpg"), :jpeg)`
and adjust the question.

The client sends multipart data by default and adds the
`TypeSafe-Danger-Zone-Images: true` header when you supply assets. To send
base64 JSON instead, add `asset_encoding: :json` to the call. Pass the
same raw bytes either way. The client handles encoding. You can also
combine images with `long_context: true`.

### Avoid missing or repeated images

- Use fresh, distinct references. Matching happens inside string values,
  even in the middle of a word. Nested state, instructions and criteria
  can contain references. Object keys, question IDs and Choice labels
  do not count. Every image needs at least one match.
- For a reference image used only in one question, use an instruction
  like `"Does the product match #{ref}?"` or a Choice description like
  `%{"match" => ref, "other" => "Different product"}`. Put a shared image
  in state once. Each repeated match adds to the expanded request size.
- Base64 adds roughly one third to the file size. If you approach the
  request limit, keep the default multipart format. The client buffers
  the body for retries, so limit concurrent uploads.

### Locate a target with Box

Use the [same PNG](#send-images) to ask whether the square is present
and where it is. The example uses the coordinates only if the first answer
meets an illustrative threshold.

```elixir
ref = Base.url_encode64(:crypto.strong_rand_bytes(18))

case TypeSafe.system_one(MyApp.TypeSafe,
       model: "jev-1.16.0",
       state: %{photo: ref},
       assets: %{ref => TypeSafe.image(File.read!("red-square.png"), :png)},
       questions: %{
         "present" => TypeSafe.noul("Is a red square visible?"),
         "location" => TypeSafe.box("Locate the red square.")
       }
     ) do
  {:ok, response} ->
    if response.answers["present"].noul >= 0.9 do
      location = response.answers["location"]
      %{box: location.box, confidence: location.confidence}
    else
      :needs_review
    end

  {:error, error} ->
    {:error, error.kind, error.status}
end
```

The `0.9` threshold is illustrative. Calibrate it on your own images.

The sample square starts 80 pixels from the left and top and ends at
240 pixels on both axes. Its exact edges are `0.25` and `0.75`. The model
estimates the location, so its numbers can differ slightly.

A [Box](https://docs.typesafe.ai/primitives/box) always returns one rectangle,
even when the target is absent. Use the companion Noul to decide whether
to act. Edges are fractions from the top-left corner. Multiply horizontal
edges by width and vertical edges by height to get pixel coordinates.
Confidence is a number in 0–1 or `nil` when unavailable. The client rejects
missing, reversed, equal or out-of-range edges.

Box requires an image and takes no criteria. The client rejects an effective
`jev-1.13.0` pin before submission. For aliases and unknown IDs, the server
decides whether the model supports Box.

## Limits and errors

The client checks these [image limits](https://docs.typesafe.ai/images#limits)
and returns `:validation` for invalid inputs before network submission.

- Use `:png`, `:jpg` or `:jpeg` and 1 byte through 16 MiB per file.
- Each reference must be nonblank UTF-8, up to 1,024 bytes. Together the
  reference keys can use up to 65,536 bytes.
- On every host, an encoded request with images must fit 32 MiB, including
  JSON and multipart framing.

The service validates the actual image format and dimensions. Use still
PNG or JPEG images, 280–1568 pixels on each side. The service also limits
processed images together to 32 MiB and the expanded request to 32 MiB.
It can reject a request that fits the local byte limits. The client preserves
HTTP status, including 400 for invalid images or context overflow and 413 for
oversized requests. Errors and telemetry omit image data and server bodies.

Existing text validation remains unchanged. Supply instructions, both keys
when using Noul criteria, and 2–10 ordered Score descriptions. Use non-null
Score levels for service compatibility. The client still accepts legacy
`nil` entries locally, but the current API schema excludes them.

# Jev models, images and long context

Version 0.2.0 introduces image inputs, Box questions, long context and
model discovery. Existing text evaluations keep their defaults.

## Choose a model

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
{:ok, response} =
  TypeSafe.system_one(MyApp.TypeSafe,
    model: "jev-1.16.0",
    state: "Please reverse the duplicate payment.",
    questions: %{"refund" => TypeSafe.noul("Is a refund requested?")}
  )

response.model
```

Record the returned `response.model` alongside the requested name when
comparing results. A model change can shift probabilities and confidence
even when the result types stay the same. Check existing thresholds against
labeled examples before switching a production pin.

### Discover names

```elixir
{:ok, models} = TypeSafe.list_models(MyApp.TypeSafe)

for %TypeSafe.Model{name: name, release_date: date, description: description} <- models do
  {name, date, description}
end
```

This authenticated `GET /v1/models` uses the client's endpoint, pool, timeout,
response limit and retry policy. It returns a list of structs with string
fields or `{:error, %TypeSafe.Error{}}`. The client preserves `release_date`
as supplied, either an ISO 8601 date or a timestamp with a UTC offset.
The list may contain only aliases.
You can still pass an exact ID, a custom model or a future release directly.
The client never calls discovery implicitly or falls back to another model.

## Longer inputs

Set `long_context: true` on individual evaluations to send
`TypeSafe-Danger-Zone-Long-Context: true`. Omission and `false` leave it off.

```elixir
TypeSafe.system_one(MyApp.TypeSafe,
  state: File.read!("transcript.txt"),
  questions: %{"deadline" => TypeSafe.noul("Was a deadline agreed?")},
  long_context: true,
  timeout: 60_000
)
```

The default limits are 64k tokens for state plus all questions and 32k
for state plus any one question. Opting in raises both to 262k. The server
counts tokens. This option leaves the TypeSafe API's 32 MiB request body
limit in place. [Custom hosts](configuration.md#tls-and-endpoints) set their own limits for
text-only requests.

## Send images

Wrap raw file bytes with `TypeSafe.image/2` and pass a nonempty `:assets`
map. Its presence enables `TypeSafe-Danger-Zone-Images: true` for that
request. Images work with the original three question types on every
public release. You can combine images and `:long_context`.

```elixir
ref = Base.url_encode64(:crypto.strong_rand_bytes(18))

TypeSafe.system_one(MyApp.TypeSafe,
  model: "jev-1.13.0",
  state: %{photo: ref},
  assets: %{ref => TypeSafe.image(File.read!("shelf.jpg"), :jpeg)},
  questions: %{"mug" => TypeSafe.noul("Is there a mug on the shelf?")}
)
```

- Use fresh, distinct references. Matching happens inside string values,
  even in the middle of a word. Nested state, instructions and criteria
  can contain references. Object keys, question IDs and Choice labels
  do not count. Every image needs at least one match.
- For a reference image used only in one question, use an instruction
  like `"Does the product match #{ref}?"` or a Choice description like
  `%{"match" => ref, "other" => "Different product"}`. Put a shared image
  in state once. Each repeated match adds to the expanded request size.
- The default `asset_encoding: :multipart` sends the JSON request first,
  then one binary part per image. Set `asset_encoding: :json` to let the
  client base64-encode the bytes. This adds roughly one third to their size.
  Pass raw bytes in both modes. The client buffers the encoded body and
  reuses it on retries, so bound concurrency for large uploads.

### Locate a target with Box

```elixir
ref = Base.url_encode64(:crypto.strong_rand_bytes(18))

{:ok, response} =
  TypeSafe.system_one(MyApp.TypeSafe,
    model: "jev-1.16.0",
    state: %{photo: ref},
    assets: %{ref => TypeSafe.image(File.read!("shelf.png"), :png)},
    questions: %{
      "present" => TypeSafe.noul("Is a red mug visible?"),
      "location" => TypeSafe.box("Locate the red mug.")
    }
  )

# Example threshold only. Calibrate on your own images.
if response.answers["present"].noul >= 0.9 do
  %TypeSafe.Answer.Box{box: edges, confidence: confidence} = response.answers["location"]
  {edges.left, edges.top, edges.right, edges.bottom, confidence}
end
```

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

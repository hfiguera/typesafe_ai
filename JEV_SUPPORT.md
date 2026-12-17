# Jev compatibility and verification

Audited 2026-12-16 against Elixir client 0.1.1 and TypeSafe's
[model catalog](https://docs.typesafe.ai/models) and
[model changelog](https://docs.typesafe.ai/changelog).

The development client implements the documented features of all three
public releases. See [models and images](guides/models-and-images.md) for
examples. No model selection implicitly enables experimental features.

## Release history and coverage

| Release | What changed | Development client support |
| --- | --- | --- |
| [1.13.0](https://typesafe.ai/blog/introducing-system-one-models-and-jev) · Sep 15 | Public launch baseline. Shared state, parallel Choice, Score and Noul questions, typed results and usage. The October release also enabled images and longer context on this model. | Text and both opt-ins. Box rejected. The [September captures](bench/fixtures/system_one/README.md) identify the model as `jev-1.13.0`. |
| [1.14.0](https://typesafe.ai/blog/jev-1-14) · Oct 14 | Improved multilingual performance. Introduced image inputs, long context and Box for locating a target in an image. | Both opt-ins and Box. Evaluate multilingual quality with labeled examples in each target language. |
| [1.15.0](https://typesafe.ai/blog/jev-1-16) | Internal only. TypeSafe skipped a public deployment to avoid splitting serving capacity. | No public pin to advertise or test against. |
| [1.16.0](https://typesafe.ai/blog/jev-1-16) · Dec 16 | First LTSafe release, guaranteed through at least Dec 16, 2028 with at least 12 months' retirement notice. Improved image and long-context quality. Both remain experimental. | Same request and answer shapes as 1.14. Pin and recheck thresholds before migration. |

Older [downloaded examples](docs/cookbooks/citation_check.md) mention
`jev-1.12`. The current catalog lists no such public target. Keep arbitrary
model IDs working for custom endpoints and future releases. TypeSafe anticipated
retirement notices for 1.13 and 1.14 in the 1.16 announcement. Both remain
available as of this audit.

## Selecting a model today

The [alias table](https://docs.typesafe.ai/models#aliases) currently maps
`jev-latest` to `jev-1.14.0` and `jev-preview` to `jev-1.16.0`. Both can move.
Keep the SDK default `jev-latest` for compatibility. For a reproducible workload,
set `model: "jev-1.16.0"` on the supervised client or override it for one call.

```elixir
{:ok, response} =
  TypeSafe.system_one(MyApp.TypeSafe,
    model: "jev-1.16.0",
    state: "Please reverse the duplicate charge.",
    questions: %{"refund" => TypeSafe.noul("Is a refund requested?")}
  )

response.model
```

[Config](lib/typesafe/config.ex) and [Request](lib/typesafe/request.ex) accept
nonempty UTF-8 IDs. [Pool](lib/typesafe/pool.ex) supplies the client default,
and [Response](lib/typesafe/response.ex) preserves the server's actual model.
The checked-in [API snapshot](docs/api.md) predates the new features. Use the
[current System One schema](https://docs.typesafe.ai/api/system-one) for implementation.

## Implementation and test coverage

- [Request](lib/typesafe/request.ex) scopes the two opt-in headers to each
  call. The [connection worker](lib/typesafe/client.ex) reuses the encoded
  body across retries. The [HTTP/2 tests](test/tls_test.exs) check independent
  streams, flow control, and cancellation during large uploads.
- [Assets](lib/typesafe/assets.ex) checks string references after JSON
  encoding and implements both [image formats for transport](https://docs.typesafe.ai/images).
  The service validates actual image contents, dimensions, expanded size
  and token counts.
- [Question](lib/typesafe/question.ex) omits criteria for Box. The client
  checks the effective model before dispatch. Response validates normalized
  edges and permits null confidence per [OpenAPI](https://api.typesafe.ai/openapi.json).
- [Model discovery](lib/typesafe/model.ex) decodes the authenticated
  [GET /v1/models](https://docs.typesafe.ai/api/list-models) response.
  [Telemetry tests](test/telemetry_test.exs) check that discovery emits no
  token counts and failed uploads omit private data.
- [Compatibility tests](test/jev_test.exs) exercise pins and aliases,
  custom IDs, single and pooled clients, both encodings, retry identity,
  size limits, mixed answers and malformed responses.
- The [Score guide](https://docs.typesafe.ai/primitives/score) recommends
  at least two levels while OpenAPI allows one. Keep the existing 2–10
  range, required instructions, complete Noul criteria when supplied, and
  local acceptance of nil Score levels for compatibility. Use non-null
  levels in service requests.
- [US-only routing](guides/configuration.md) uses the existing base URL
  option. Workspace budgets, SSO and enterprise agreements are independent
  of the evaluation payload.

## Verification before migration

CI uses local fixtures. An offline pass verifies wire compatibility and
decoding, not account access or prediction quality. From a development
checkout with `TYPESAFE_API_KEY` set, run the following only when ready
for **nine billable evaluations**. The script disables retries.

```sh
mix run scripts/jev_smoke.exs --live
```

The [synthetic cases](dev/jev_smoke.ex) exercise each pin with three requests.
The script prints requested and returned IDs, answers and usage. It stops on
an API failure or a mismatched ID. Check these expected labels separately
from transport success.

| Case | Expected behavior |
| --- | --- |
| Spanish support ticket | Billing team, refund requested, and a valid urgency Score |
| Generated PNG | A red square is present. On 1.14 and 1.16 its expected edges are 0.25 and 0.75 on both axes. |
| Long status log | One approved entry among 12,000 pending entries. Check input token usage to confirm the default per-question limit was exceeded. |

For a production switch, run the existing
[triage evaluation](examples/support_triage/EVALUATION.md) with `--model` set
to each exact pin on the same labeled data. Compare routing errors, deferrals,
latency and usage. Tune thresholds on development data, freeze them, and verify
on held-out data before switching. Retain the previous pin for rollback while
available. For example, to compare the development split, run the following
from `examples/support_triage`. Each message incurs a billable evaluation.

```sh
for model in jev-1.13.0 jev-1.14.0 jev-1.16.0; do
  mix triage.eval --model "$model" --output "results/$model.json"
done
```

The triage data only measures text decisions. Evaluate representative
images and long inputs separately before adopting those features.

## Live verification on December 16, 2026

All nine evaluations returned the requested version and decoded successfully
on the default endpoint with retries disabled. Every model chose billing and
assigned 0.99 probability to a refund request. Each long input used 48,275
input tokens, above the default per-question limit. The nine calls used
147,587 input and 338 output tokens in total.

| Model | Urgency Score | Red square probability | Box overlap (IoU) | Approval probability |
| --- | ---: | ---: | ---: | ---: |
| `jev-1.13.0` | 0.72 | 1.00 | Unsupported | 0.98 |
| `jev-1.14.0` | 0.73 | 0.98 | 69.7% | 0.97 |
| `jev-1.16.0` | 0.39 | 0.96 | 90.7% | 0.99 |

Overlap is the area of intersection divided by the union of the predicted
and known squares. These are single synthetic examples. The urgency shift
illustrates why applications should retest thresholds. The initial live
image cases used multipart PNG.

Discovery returned only `jev-latest` and `jev-preview`, both with timestamps
in `release_date`. The first discovery call failed date-only validation.
After adding support for timestamps, the live client decoded both entries.

### Additional live image checks

Nine further calls used the same 320×320 geometry with a centered 160×160
red square. The multipart and base64 JSON JPEG cases used identical JPEG
bytes (quality 95, 4:4:4). The base64 JSON PNG cases used the original PNG.
All nine returned the requested pin and decoded successfully with retries
disabled. They used 5,190 input and 276 output tokens in total.

Each cell gives the red square probability followed by Box overlap (IoU)
where supported. Jev 1.13 received only the presence question.

| Model | JPEG multipart | JPEG base64 JSON | PNG base64 JSON |
| --- | ---: | ---: | ---: |
| `jev-1.13.0` | 1.00 | 1.00 | 1.00 |
| `jev-1.14.0` | 0.98 / 73.7% | 0.98 / 73.7% | 0.97 / 72.5% |
| `jev-1.16.0` | 0.96 / 90.7% | 0.96 / 90.7% | 0.96 / 89.0% |

# Changelog

## 0.2.0 — 2026-12-16

### Jev models and inputs

- Discover model names with `TypeSafe.list_models/1` and `TypeSafe.Model`.
- Enable long context per call and attach PNG/JPEG images as multipart or
  base64 JSON on Jev 1.13, 1.14 and 1.16.
- Locate image targets with `TypeSafe.box/1` and `TypeSafe.Answer.Box` on
  Jev 1.14 and 1.16. Reject Box on an effective `jev-1.13.0` pin.

### Upgrading from 0.1.1

- Change the dependency requirement to `{:typesafe_ai, "~> 0.2.0"}` and run
  `mix deps.update typesafe_ai`. Elixir 1.18 and OTP 27 remain supported.
- Enforce the 32 MiB request limit on the default and US API hosts and on
  image uploads to any host. Custom hosts retain their own text request limits.
- Preserve the `jev-latest` default, free-form model names, text question
  validation and the existing connection, retry and telemetry settings.
- Keep single clients, pools, queued requests and scheduled retries across
  a hot upgrade from 0.1.1, including staged upgrades that load TypeSafe
  first. Handle Mint and HPAX upgrades during concurrent requests, reconnect
  affected sockets and report interrupted evaluations without replaying them.
- For [atomic upgrades under traffic](guides/configuration.md#hot-upgrades-from-0-1-1),
  load `TypeSafe.Upgrade` first and use `TypeSafe.Upgrade.atomic_load/2`.
  It lets each worker finish its current callback before swapping the client
  and transport dependencies together.
- Preserve 0.1.1 routing for calls already resolving a client name during an
  upgrade. Honor early HTTP/1 responses and reconnect before the next request
  when the server ends an upload early.

## 0.1.1 — 2026-09-17

The existing evaluation API and default single-connection configuration are
preserved. Connection pooling is opt-in.

- Optional `pool_size` behind the existing client API, with supervised connection
  workers, per-connection limits, and HTTP/2 multiplexing on every connection.
- Skip full workers without replaying accepted requests; preserve deadlines,
  caller cancellation, response limits, and retry policies.
- Decode and validate responses in callers to avoid blocking other streams;
  retain deadline checks and emit correlated stop telemetry from the caller.
- Explicitly reject remote-node client references; deadlines use local monotonic time.
- Assemble request bodies in the caller and reuse the encoded body across retries.
- Keep validation schemas in the caller and transfer complete request bodies as
  binaries to reduce copying between caller and connection worker.
- Track only unfinished uploads and avoid queue scans on normal completion.
- Reduce upload scheduling for encoded request bodies up to 128 KiB with at most
  64 KiB steps, respecting flow-control credit and retaining 16 KiB steps for larger uploads.
- Enable TCP_NODELAY for latency-sensitive request writes.
- Separate offline benchmark project with fixed-arrival load tests, serialization
  timings, and Linux/macOS measurements.
- Reproducible latency-versus-load sweeps with per-repetition budget checks,
  driver diagnostics, bounded opt-in live measurements, and evidence rules for
  performance claims.
- Keep benchmark samples outside the arrival driver's heap, record per-second
  outcomes and latency, and measure fresh client VMs with host thermal observations.
- Document client capabilities, capacity limits, and workload tuning.

## 0.1.0 — 2026-09-16

- MIT license and Hex package metadata with repository links.
- System One evaluations with Choice, Score, and Noul helpers and typed answers.
- Supervised Mint HTTP/1 and HTTP/2 connection reuse, bounded work, deadlines,
  caller cancellation, and explicit retry policies.
- Native JSON, verified TLS, redacted errors/status, and request telemetry.
- Offline TCP/TLS/HTTP/2 integration tests, opt-in live smoke, and quality checks.
- Consumer guides, grouped API reference, and executable documentation examples.
- Jido support triage example with interactive tickets and labeled workflow
  evaluations, including separate development and held-out datasets.

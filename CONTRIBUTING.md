# Contributing to TypeSafe for Elixir

## Set up a checkout

Clone the repository to work on the library or run the example.

```sh
git clone https://github.com/hfiguera/typesafe_ai.git
cd typesafe_ai
```

Local development and CI use the same pinned runtime in `.tool-versions`.
Install it with `asdf install` or `mise install` in the repository root.
Run these commands one at a time because they share a build directory.

```sh
mix deps.get
mix test
mix quality
mix docs --warnings-as-errors
```

`mix quality` runs formatting, compilation with warnings as errors, Credo with
ExSlop, ExDNA, Credence with strict Unicode assumptions, and Dialyzer. All tests
are offline, using local TCP/TLS and HTTP/2 fixtures. CI tests the minimum
runtime on Linux and the development runtime on
Linux and macOS. Quality checks run on the development runtime.

To check documentation changes, run
`mix test test/guide_examples_test.exs test/guide_application_test.exs`.
These tests feed the guide and API reference examples to standalone IEx and
`iex -S mix` one line at a time. Each session keeps its bindings as it moves
between guides. The tests also create a temporary supervised Mix application
using this checkout and its fetched dependencies, run the inbox tests and
check the request log against a local server. No API key is needed.

## Try your changes in another application

For an application next to this checkout, use `{:typesafe_ai, path: "../typesafe_ai"}`
in its `mix.exs`. Adjust the path to your checkout and run `mix deps.get` in the
application directory. Restore the Hex dependency before shipping the app.

## Check hot upgrades

Run `scripts/test_hot_upgrade.sh` from a checkout with the `v0.1.1` tag to
test [hot upgrades](guides/hot-upgrades.md). The
script builds that release and the current source using their respective
production lockfiles in temporary directories. It may download Hex packages.
Each scenario uses a separate VM and local fixtures. Tests cover single
clients and pools during atomic and staged upgrades, including calls that
span a client name lookup, early HTTP/1 responses on both versions of Mint,
and dependency changes during HTTP/2 sends and header decoding. The atomic
tests also verify that queued and newly arriving requests survive the swap.
Hex may flag advisories in the historical build.

## Run optional live checks

The smoke script makes **one real, billable evaluation** with the three
text question types and no retries.

```sh
# macOS Keychain generic password: service typesafe_ai, account api_key
mix run scripts/smoke.exs --keychain

# Or a key provided by the environment
mix run scripts/smoke.exs --env
```

The Keychain command's complete stdout is captured in memory and only its final
newline is removed, so long keys are not truncated. The script prints counts,
never the key. Do not run the retrieval command on its own in a recorded terminal.

To check the three public pins, `mix run scripts/jev_smoke.exs --live` uses
`TYPESAFE_API_KEY` for **nine billable evaluations** with retries disabled.
It prints model IDs, usage and typed answers for synthetic inputs. See the
[Jev verification notes](https://github.com/hfiguera/typesafe_ai/blob/main/JEV_SUPPORT.md)
for expected results and migration checks.

## Report a problem

The source checkout contains
[design decisions](https://github.com/hfiguera/typesafe_ai/blob/main/DESIGN.md) and the
[current upstream API reference](https://docs.typesafe.ai/api/system-one).
The checked-in `docs/api.md` is a historical snapshot. See
[reference provenance](https://github.com/hfiguera/typesafe_ai/blob/main/docs/README.md).

Report bugs and request features through
[GitHub Issues](https://github.com/hfiguera/typesafe_ai/issues). Include the Elixir
and OTP versions, a minimal reproduction, and the error kind/status when relevant.
Omit API keys and private request data.

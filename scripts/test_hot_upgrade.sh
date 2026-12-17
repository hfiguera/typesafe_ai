#!/usr/bin/env bash
# Compile both production dependency graphs without changing the checkout's builds.
set -euo pipefail
cd "$(dirname "$0")/.."
unset MIX_BUILD_ROOT MIX_BUILD_PATH MIX_DEPS_PATH TYPESAFE_API_KEY
export MIX_ENV=prod
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P)
mkdir "$tmp/old" "$tmp/new"
git archive v0.1.1 mix.exs mix.lock config lib | tar -xf - -C "$tmp/old"
cp -R mix.exs mix.lock config lib "$tmp/new/"
for build in old new; do
  cp .tool-versions "$tmp/$build/"
  (
    cd "$tmp/$build"
    mix deps.get --only prod --check-locked
    mix compile
  )
done

# Each scenario replaces the loaded modules in its own disposable VM.
for scenario in client_only idle busy response staged staged_busy staged_response staged_full staged_split \
                staged_dispatch staged_send staged_decode atomic_busy atomic_decode lookup_client lookup_full \
                early_old early_new; do
  echo "Hot upgrade scenario: $scenario"
  elixir -pa "$tmp/old/_build/prod/lib/*/ebin" \
    -r test/support/server.ex -r test/support/h2_server.ex \
    scripts/hot_upgrade.exs "$tmp/new/_build/prod/lib" "$scenario"
done

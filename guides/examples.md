# Support triage and evaluation

Try a support ticket, add a follow-up and see whether the suggested team
changes. The example application uses TypeSafe to evaluate each ticket,
Jido to track the conversation and Elixir rules to decide whether a person
should review it. The example simulates routing and never issues a refund.

The example lives in the [source repository](https://github.com/hfiguera/typesafe_ai)
under `examples/support_triage`. You need the repository checkout even if
you have installed the Hex package. The example's
[README](https://github.com/hfiguera/typesafe_ai/blob/v0.2.0/examples/support_triage/README.md)
and [evaluation guide](https://github.com/hfiguera/typesafe_ai/blob/v0.2.0/examples/support_triage/EVALUATION.md)
contain the full workflow and metric definitions.

## Run an interactive ticket

Use the [key setup command](getting-started.md#4-run-it) to set
`TYPESAFE_API_KEY` in your shell. The interactive commands send
ticket text to TypeSafe AI and may incur charges. To try the app offline,
skip to [local tests](#validate-locally-without-credentials).

If you already have the repository, open `examples/support_triage` and
start with `mix deps.get`.

```sh
git clone https://github.com/hfiguera/typesafe_ai.git
cd typesafe_ai/examples/support_triage
mix deps.get
mix deps.compile
mix triage
```

Pick a sample or enter a ticket. The application batches eleven Choice, Score,
and Noul questions into one evaluation. It shows the department, urgency, refund
probability, selected route, policy rule, model, latency, and token usage.

Use the menu to add customer information, inspect probability distributions and
score legends, view history, or start another ticket. A follow-up evaluates all
messages together and shows how the answers and route changed.

You can also run scripted demonstrations from the same directory.

```sh
mix triage --sample duplicate
mix triage --sample duplicate --follow-up
mix triage --batch
mix triage --help
```

The TypeSafe calls and Jido command disable retries. Ticket text and
results appear in your terminal. Use synthetic tickets when sharing a demo.

## Measure the same workflow

**These commands send live requests and may incur charges.** Run them in
`examples/support_triage` with [your key set](getting-started.md#4-run-it).
For a local check without a key, use the [offline tests](#validate-locally-without-credentials).

Start with the first development ticket. It has one message, so this run
makes one request and saves a report under `results/`.

```sh
mix triage.eval --limit 1
```

`--limit` counts tickets. Each message in a ticket triggers a separate
evaluation with the conversation so far. The agent uses the same routing
policy as the interactive demo and never sees the expected answers.

| Bundled dataset | Tickets | Maximum requests |
| --- | ---: | ---: |
| Development | 10 | 12 |
| Held-out | 8 | 9 |

Running both full datasets can send **21 requests** in addition to the
one-ticket trial. Each run starts from the beginning.

```sh
mix triage.eval --dataset datasets/support.jsonl --output results/development.json
mix triage.eval --dataset datasets/support_held_out.jsonl --output results/held-out.json
```

To compare a specific Jev release with the default, use a separate output file
for each run. For example, pin Jev 1.16 with
`mix triage.eval --model jev-1.16.0 --output results/jev-1.16.0.json`.

The report shows department correctness separately from final route correctness,
automatic routing coverage and mistakes, required human review recall, failures,
latency percentiles, and observed input/output tokens. A correct department can
still result in an incorrect final route if the policy defers unnecessarily or
another evaluated signal changes the decision.

Saved JSON includes per-ticket outcomes, model identifiers, dataset and question
fingerprints, policy fingerprint, thresholds, and runtime information. It does
not contain the API key or customer message text. Existing result files are not
overwritten. Use a fresh output path for each run or omit `--output` to generate
one automatically. Results are ignored by Git.

Use development data to choose prompts and thresholds, then freeze those choices
before evaluating held-out data. These small synthetic sets help catch
regressions. To estimate real-world accuracy, review labels and use tickets
that represent your workload. Latency includes queueing and connection setup.
Usage counts can omit failed or interrupted evaluations.

## Validate locally without credentials

Run these commands in `examples/support_triage`. You can leave the API key unset.

```sh
mix deps.get
mix test
mix quality
```

After dependencies are installed, tests run offline against local protocol
fixtures. They exercise the real Jido action, TypeSafe client, routing rules,
evaluation arithmetic, and failure behavior. CI never runs the live labeled
evaluations automatically.

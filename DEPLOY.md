# deploy branch

This branch is what we run. It is upstream `main` plus a fixed list of pull requests, each
merged with `--no-ff` at a pinned head (no rebase, the authors' commits are unchanged), plus
this file and the rebuild tooling. The list lives in `tools/deploy-merges.txt`; the branch is
rebuilt from it with `tools/rebuild-deploy.sh`. Our own upstream PRs stay open upstream as they
are; this branch does not replace them.

What is rolled out carries a tag `deploy-YYYY-MM-DD-<n>` on this branch.

## Base

| | |
|---|---|
| upstream | `Aldrise/aldrise-qwen4-spark` `main` at `4879161` (ALDRISE Engine V8.2) |
| front end | `server/server_ipc.py` (the Python IPC server), not the native `build/q4_http` |
| engine flags | our own env file and command line; `unified_decode.env` is not read |

## Included

| PR | head | what it does | switch | way back |
|---|---|---|---|---|
| #28 | `83bc823` | OpenAI chat: logprobs for every generated token from the decode path | `Q4_TOK_LP_EVERY` (default 2) | a request without `logprobs` does not use it |
| #31 | `14e5247` | KV reclaim under memory pressure (the largest context pays, 429 + `Retry-After` to the client); a large prompt waits for the engine instead of failing after 30 s; a non-streaming request stops when its client leaves | `Q4_KV_RECLAIM_MIN_AVAIL_MB` (0 = off), `Q4_KV_RECLAIM_FILE` (mark changed at run time, `0` = off), `Q4_EVICT_RETRY_AFTER_S`, `Q4_IPC_SEND_TIMEOUT_S` (0 = no limit) | mark `0` turns the reclaimer off without a restart |
| #32 | `833ecf0` | short prompts start between two chunks of a long prefill; a request that ends beside a long prefill gets its end at once | `Q4_SHORT_BESIDE_PREFILL=0` restores the old behaviour | env and restart |

#28, #31 and #32 are stacked (#32 contains #31, #31 contains #28), so the second and third merge
bring only their own commits.

## Not included (reviewed 2026-12-20)

| PR | head | reason |
|---|---|---|
| #24 cache salt per conversation | `7a47684` | Merges cleanly. Our clients send neither `cache_salt` nor `metadata.user_id`, so the salt would come from the system text. The engine uses the salt only as a filter when it matches a prefix, so requests with the same system text share exactly as today, and requests with different system texts share only the template head today. The one change for us is a loss: a conversation whose system text changes in place (a date line, a memory block) no longer reuses the part before the change. No gain for our traffic. |
| #29 prefix archive | `4f519b0` | Conflicts with #31 in `src/q4_elastic_vmm_kv.h` and `src/q4_engine.cu` (3 hunks: its `release_slot` against our `trim_slot`, and the finish path). The server part (clear the socket timeout before `sendall`) is already covered by #31 (`51db866`, with `Q4_IPC_SEND_TIMEOUT_S` and a cancel check). The engine part adds a host archive entry at the end of every request on the active slot; that copy is the step our reclaimer does not check in advance, and it holds prefill and streams while it runs. The release of finished non-active slots is already done on demand by the reclaimer's first tier. Its gain grows with the archive size (measured upstream with 24 GiB); we run 2 GiB because memory is budgeted for 1M-token contexts. Needs the conflict resolved and a memory and hit-rate measurement before it can go in. |
| #33 think budget 25 % tier | `5b2f748` | The new tier sits inside the block that `Q4_THINK_BUDGET_CAP` switches; we run with it off, and the `unified_decode.env` change is not read by our setup. Of 33 933 recorded requests from our main client, 17 had thinking on, all with `max_tokens` >= 2048; none fall in the 64..2047 band with thinking on. Inert for us; turning it on changes model output. |
| #34 batch expert cap for top-12 decode, L2 pin MoE | `15c3f0c` | The new path runs only with `--batch-ecap` in 8..255, which we do not pass; `Q4_L2_PIN_MOE` stays 0 in our env. Turning it on masks experts per batch, which changes outputs and logprobs at batch size >= 2, and we rely on logprobs; no before/after measurement exists for our prompts. Also carries #33's commit. |
| #35 tool calls in the native stream | `494d71a` | Touches only `src/aldrise_q4_http.cpp`, the native front end we do not run; the Python server has its own `delta.tool_calls` streamer. Conflicts with #28 in the same file, so it is not carried here either. |

## Rebuild on a new upstream main

```bash
git remote add upstream https://github.com/Aldrise/aldrise-qwen4-spark.git   # once
tools/rebuild-deploy.sh                       # builds local branch deploy-rebuild
git diff origin/deploy deploy-rebuild --stat  # what the new upstream main brings
```

The script fetches upstream `main` and `refs/pull/<n>/head` for every listed PR, merges each at
its pinned SHA in list order, reports a PR whose head moved on, stops on a conflict, and puts
`DEPLOY.md` and `tools/` on top. It never pushes. After the build and the checks below pass:
push it as `deploy`, tag the commit that gets rolled out.

To take a PR in or out, or a newer head of one: edit `tools/deploy-merges.txt`, rebuild, test.

## Build and checks before a rollout

- Build the engine on a test host from the tagged commit (`make`), never on the serving host.
- Acceptance as for #32: no mixed or wrong answers under concurrent load, long prompts give the
  same text with and without neighbours, logprobs of first and all tokens unchanged for the
  same prompts, the reclaimer never lets available memory fall below its mark.
- Roll out the tested binaries byte for byte (checksums), not a fresh build.

# deploy branch

This branch is what we run. Since 2026-12-22 it is upstream `main` with nothing merged on top:
the three pull requests we carried (#28, #31, #32) are in upstream `main`. The branch adds only
this file and the rebuild tooling. When a pull request has to be carried again, it goes into
`tools/deploy-merges.txt` and is merged with `--no-ff` at a pinned head (no rebase, the authors'
commits are unchanged); `tools/rebuild-deploy.sh` rebuilds the branch from that list.

What is rolled out carries a tag `deploy-YYYY-MM-DD-<n>` on this branch. The branch is rebuilt,
not continued: its history starts at the upstream base each time, older states stay reachable
through their tags.

## Base

| | |
|---|---|
| upstream | `Aldrise/aldrise-qwen4-spark` `main` at `d7a6f75` |
| front end | `server/server_ipc.py` (the Python IPC server), not the native `build/q4_http` |
| engine flags | our own env file and command line; `unified_decode.env` is not read |

## What changed since `deploy-2026-12-20-1`

That tag was upstream `4879161` plus #28, #31 and #32 as merges. Upstream took them over as single
commits. After each one the tree is byte for byte the head we ran:

| PR | our head | upstream commit | difference |
|---|---|---|---|
| #28 logprobs from the decode path | `83bc823` | `0bdea98` | none |
| #31 KV reclaim under memory pressure | `14e5247` | `6f7e2e9` | none |
| #32 short prompts beside a long prefill | `833ecf0` | `589995f` | none |

Two more commits came with them:

| commit | PR | what it means for us |
|---|---|---|
| `f112a6a` | #29 prefix archive | **Changes the engine we run, without a switch being set.** The hot slot is copied to the host archive when its request ends, so a conversation survives an unrelated request that takes the slot (before: always a full prefill). The KV pages of any other slot go back to the system when its request ends. An archive entry that is a prefix of the new one is folded into it. |
| `d7a6f75` | #35 tool calls in the native stream | Only `src/aldrise_q4_http.cpp`, the native front end. We do not run it. |

`server/server_ipc.py` is unchanged (`a442df80...`).

### Why #29 is taken now

On 2026-12-20 it was left out: it conflicted with #31, it added a copy at the end of every request,
and its gain was only measured with a 24 GiB archive. Upstream resolved the conflict the way we
would have (`release_slot()` is `trim_slot(slot, 0)`, an evicted request is not archived). The rest
was measured on a test host with our own env (archive 2 GiB, 8 slots, 1M context) against the
build that was running:

| | running build | upstream `d7a6f75` | plus `Q4_ARCHIVE_SNAPS_KEEP=4` (what we run) |
|---|---|---|---|
| first-token logprobs of 293 recorded requests, one at a time, same algorithm table | reference | all bit-identical | all bit-identical |
| 98 recorded requests with sampling and a fixed seed | reference | same text | same text |
| conversation of 60k tokens, 25 turns, unrelated short requests in between: turns that read the whole prompt again | 24 of 24 | 3 of 24 | 0 of 24 |
| the same with 90k tokens, 20 turns | 19 of 19 | 2 of 19 | 0 of 19 |
| the same while another stream holds the hot slot (60k / 90k) | 0 of 24 / 0 of 19 | 1 of 24 / 1 of 19 | 0 of 24 / 0 of 19 |
| first token of a follow-up after unrelated requests, 60k / 150k | 4.1 s / 10.4 s | 0.09 s / 0.15 s | 0.10 s / 0.15 s |
| 12 min of mixed load: lowest available memory | 28.8 GB | 38.0 GB | 38.8 GB |
| one-token request of 1.1k tokens, one at a time, mean | 204 to 206 ms | 211 to 213 ms | 208 ms |
| largest gap in a stream when a 185k context on the hot slot ends beside it | 0.04 s | 0.44 s | 0.45 s |
| largest drop of available memory in one go (two 185k contexts end together, empty archive) | 1.9 GB | 3.8 GB | 3.3 GB |

The price is the copy at the end of a request on the hot slot: a few milliseconds for the next
request that comes at once, up to half a second for everything that runs beside a context near the
archive cap. The drop of available memory is not checked in advance by the reclaimer. Its bound is
twice `Q4_ARCHIVE_MAX_MB` (one full archive plus one copy in flight), so the reclaimer's mark has to
stay above the emergency threshold by more than that.

**`Q4_ARCHIVE_SNAPS_KEEP=4` is needed with a small archive.** When a new entry absorbs an older one,
it takes over its state snapshots (72 MB each, up to 32). If the sum goes over `Q4_ARCHIVE_MAX_MB`,
the new entry is dropped after the old one is already gone, and the conversation is lost. With a
2 GiB archive that happened every 7 to 17 turns.

### Switches that came with it

| variable | default | we set | meaning |
|---|---|---|---|
| `Q4_VMM_RELEASE_ON_FINISH` | 1 | not set | `0` keeps a finished slot's pages mapped, as before |
| `Q4_ARCHIVE_MAX_SLOTS` | 8 | not set | cap on archive entries |
| `Q4_ARCHIVE_SNAPS_KEEP` | 0 (all) | **4** | keep only the newest N state snapshots per entry (see above) |

There is no switch for the copy at the end of the hot slot alone. `Q4_ARCHIVE_MAX_MB=0` turns the
whole archive off, including the entries of the other slots that existed before.

The switches of our three PRs are unchanged: `Q4_TOK_LP_EVERY`, `Q4_KV_RECLAIM_MIN_AVAIL_MB`,
`Q4_KV_RECLAIM_FILE`, `Q4_EVICT_RETRY_AFTER_S`, `Q4_IPC_SEND_TIMEOUT_S`, `Q4_SHORT_BESIDE_PREFILL`.

## Not included

| PR | head | reason |
|---|---|---|
| #24 cache salt per conversation | `7a47684` | Open upstream. Our clients send neither `cache_salt` nor `metadata.user_id`, so the salt would come from the system text. The engine uses it only as a filter when it matches a prefix: it can take hits away, never add one. |
| #33 think budget 25 % tier | `5b2f748` | Open upstream. The tier sits inside the block that `Q4_THINK_BUDGET_CAP` switches; we run with it off. |
| #34 batch expert cap for top-12 decode, L2 pin MoE | `15c3f0c` | Open upstream. Runs only with `--batch-ecap` 8..255, which we do not pass; `Q4_L2_PIN_MOE` stays 0. Turned on, it masks experts per batch and changes outputs and logprobs at batch size >= 2. Also carries #33. |

All three still merge cleanly on `d7a6f75` (checked 2026-12-22, same heads as on 2026-12-20).

## Rebuild on a new upstream main

```bash
git remote add upstream https://github.com/Aldrise/aldrise-qwen4-spark.git   # once
tools/rebuild-deploy.sh                       # builds local branch deploy-rebuild
git diff origin/deploy deploy-rebuild --stat  # what the new upstream main brings
```

The script fetches upstream `main` and `refs/pull/<n>/head` for every listed PR, merges each at
its pinned SHA in list order, reports a PR whose head moved on, stops on a conflict, and puts
`DEPLOY.md` and `tools/` on top. An empty list is fine. It never pushes. After the build and the
checks below pass: push it as `deploy` (`--force-with-lease`), tag the commit that gets rolled out.

To take a PR in or out, or a newer head of one: edit `tools/deploy-merges.txt`, rebuild, test.

## Build and checks before a rollout

- Build the engine on a test host from the tagged commit (`make`), never on the serving host.
  The build is reproducible except for four bytes: compiler temp names with a process id.
- `make test` (three allocator tests, needs a GPU), `eval/aldrise_quickgate.py` (G1 to G9),
  `tests/test_short_beside_long_prefill.py`.
- Same prompts, same answers and same logprobs as the running build. **Start both engines with the
  same `q4_lt_algos_sm121.bin`** (it lies in `--cache-dir`): the engine times several cuBLASLt
  algorithms the first time it sees a matrix size and keeps the fastest, so two starts of the same
  binary can pick differently and give different first-token logprobs for some prompt lengths.
- Long prompts give the same text with and without neighbours; the reclaimer never lets available
  memory fall below its mark.
- Roll out the tested binaries byte for byte (checksums), not a fresh build.

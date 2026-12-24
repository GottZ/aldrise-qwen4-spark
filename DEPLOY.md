# deploy branch

This branch is what we run. Since 2026-12-24 it is upstream `main` with **one own patch** (see
"Own patch"), no pull request merged on top, this file and the rebuild tooling. When a pull request
has to be carried again, it goes into `tools/deploy-merges.txt` and is merged with `--no-ff` at a
pinned head (no rebase, the authors' commits are unchanged). Own patches lie in `tools/patches/`.
`tools/rebuild-deploy.sh` rebuilds the branch from both.

What is rolled out carries a tag `deploy-YYYY-MM-DD-<n>` on this branch. The branch is rebuilt,
not continued: its history starts at the upstream base each time, older states stay reachable
through their tags.

## Base

| | |
|---|---|
| upstream | `Aldrise/aldrise-qwen4-spark` `main` at `c0c445e` (tag `v8.3.1` = `4fb6cde`, plus #24, #41 and the fixes for #39, #40, #42) |
| front end | `server/server_ipc.py` (the Python IPC server), not the native `build/q4_http` |
| engine flags | our own env file and command line; `unified_decode.env` is not read |

## What changed since `deploy-2026-12-24-2` (upstream `ad632ed`)

| commit | what it means for us |
|---|---|
| `4fb6cde` V8.3.1 (#38) | Images and video without Python, in the engine and the native `q4_http`. We run `server_ipc.py`, which keeps its own image path. The engine opens a second socket (`engine.sock.vis`) and loads nothing until something connects to it. |
| `c3242e2` (#24) | Cache salt per conversation, derived by the server. Off unless `ALDRISE_CACHE_SALT_NS=1`. We leave it off. |
| `640f331` (#41) | The thresholds of the loop guard are settings now. Their defaults are the values that were fixed before. |
| `c0c445e` (#39, #42) | Bare JSON as a tool call, repeated tool calls across turns: only in `q4_http`, so not in what we run. |
| `c0c445e` (#40) | `repetition_penalty` per request, in the engine and in `server_ipc.py`. It was ignored before. It only acts when a client sends it. |

**No new line in our env file is needed.** The six new switches in the engine and `server_ipc.py`
(`Q4_ANTI_LOOP_LOCK`, `Q4_SOFT_LOOP_LOCK`, `Q4_POST_ESCAPE_PP`, `Q4_POST_ESCAPE_TOPK`, `Q4_VISION_PRELOAD`,
`ALDRISE_CACHE_SALT_NS`) default to the old behaviour. The four lines for V8.3 below stay necessary.

**Device code.** Of the 1,863 device functions both builds have, all are identical instruction by instruction
(`cuobjdump -sass`, one hash per function). Two functions were replaced, both only take one more argument for the penalty
(`gpu_build_dist_top96_k`, `w81_full::prepare`), eight are new (images).

Measured on a test host, `deploy-2026-12-24-2` against this build, same env file, same algorithm table:

| | `deploy-2026-12-24-2` | this build |
|---|---|---|
| first-token logprobs of 293 recorded requests, one at a time | reference | all bit-identical, at two starts, also after the trigger runs |
| 98 recorded requests with sampling and a fixed seed | reference | same text |
| one-token request of 1.1k tokens, mean / P95 | 213 / 235 ms | 211 / 228 ms |
| 411 recorded requests, one after the other | 177.9 s | 177.9 s |
| cold prefill of 60k / 150k tokens, first token | 4.2 s / 10.7 s | 4.2 s / 10.6 s |
| 300k prompt, all tokens with logprobs | reference | bit-identical |
| conversation with unrelated requests in between: turns that read the whole prompt again (60k, 90k, 21k tokens) | (V8.3: 0 of 24, 0 of 19, 0 of 39) | 0 of 24, 0 of 19, 0 of 39 |
| memory of the engine on the GPU / available on the host after start | 61,960 MiB / 50.7 GB | 61,960 MiB / 50.7 GB |
| QuickGate | 9/9 (V8.3) | 9/9 |
| ten minutes of mixed load | | 645 requests, 0 errors, no probe with another answer, 87 % of the follow-ups found their prefix (V8.3: 90 and 91 %, `d7a6f75`: 80 to 82 %; the archive code is unchanged) |

**Known upstream gap, no effect for us:** a short request that starts beside a long prefill (`beside_prefill`) does not
read the four bytes of `repetition_penalty`, so the penalty is dropped there without an error. Seen in 3 of 3 requests; our clients never send it.

## What changed since `deploy-2026-12-22-1` (upstream `d7a6f75`)

| commit | what it means for us |
|---|---|
| `c8c6f4c` prefix archive prunes the oldest snapshots first (fixes #37) | **Changes the engine we run, without a switch.** A conversation no longer leaves a small archive because of its snapshots. |
| `068db9b` (#33), `ca06cb8` + `4d7feb5` (#34), `8827be8` (#36) | Opt-in, all off with our settings (`Q4_THINK_BUDGET_CAP=0`, no `--batch-ecap`, `Q4_SLOT_SNAPS` not set). |
| `23085df` V8.3 | New prefill paths, a new default for the archive, a new `unified_decode.env`. **Four settings below keep our behaviour.** `server_ipc.py` only adds two SSE headers. |

### Settings V8.3 needs in our env

V8.3 changes defaults in the code, so an env file written for V8.2 does not give the V8.2 behaviour.

| variable | default in V8.3 | we set | why |
|---|---|---|---|
| `Q4_EAGER_FINISH_ARCHIVE` | 0 | **1** | V8.3 copies a finished request on the hot slot to the archive only when another slot is busy at that moment. With `Q4_SKIP_MISS_ARCHIVE=1` the next unrelated request then drops the conversation. `1` is the behaviour of `d7a6f75`. |
| `Q4_W17_PLE`, `Q4_W17_BA_FP8` | 1 | **0** | FP8 instead of BF16 in two prefill projections, for prompts from 2,048 tokens. Changes logprobs and answers (see below). |
| `Q4_W17_S2_F32` | 1 (upstream's own env sets 0) | **0** | Summation order in the prefill MoE is not fixed any more. |

Measured on a test host with our own env (archive 2 GiB, 8 slots, 1M context), same algorithm table:

| | running build `d7a6f75` (all three with `Q4_ARCHIVE_SNAPS_KEEP=4`) | V8.3, our old env | V8.3 plus the four settings (what we run) |
|---|---|---|---|
| first-token logprobs of 293 recorded requests, one at a time | reference | 290 bit-identical; the three prompts above 2,048 tokens differ (best token by up to 0.12) | all bit-identical |
| 98 recorded requests with sampling and a fixed seed | reference | 62 same text (36 of 40 prompts above 2,048 tokens differ) | same text |
| conversation of 60k tokens, 25 turns, unrelated short requests in between: turns that read the whole prompt again | 0 of 24 | **24 of 24** | 0 of 24 |
| the same with 90k tokens, 20 turns | 0 of 19 | **19 of 19** | 0 of 19 |
| 80 turns at 21k tokens without an interruption, then one unrelated request: tokens found again | 21,865 of 23,094 | not measured | 23,075 of 23,094 |
| one-token request of 1.1k tokens, one at a time, mean | 213 ms | 211 ms | 216 ms |
| 300k prompt, all tokens with logprobs | reference | not measured | bit-identical |
| first token of a follow-up after unrelated requests, 60k / 150k | 0.10 s / 0.15 s | not measured | 0.10 s / 0.15 s |
| largest gap in a stream when a 185k context on the hot slot ends beside it | 0.45 s | not measured | 0.45 s |
| QuickGate | 9/9 | 9/9 | 9/9 |

`Q4_ARCHIVE_SNAPS_KEEP=4` was set at the rollout of the tag and removed an hour later (2026-12-24 02:15 UTC). With `c8c6f4c` the archive drops the
oldest snapshots by itself: without the setting, two separate starts lost 0 of 24 turns at 60k tokens, 0 of 19 at 90k and
0 of 39 at 21k.

### Fixed table of matrix algorithms

The engine times several cuBLASLt algorithms the first time it sees a matrix size, keeps the fastest and stores the
choice in `q4_lt_algos_sm121.bin` in its runtime directory. We start it with an empty runtime directory, so every start
measured again, and every start gave slightly different numbers: after one restart 8 of 227 recorded requests had other
first-token logprobs, one another first token. V8.3 adds candidates (split-K for `N <= 512`, `K >= 4096`, `M <= 1024`).

Since 2026-12-24 02:15 UTC the container copies a fixed table at start: one line in the compose file,
`cp /steuer/q4_lt_algos_sm121.bin` instead of `cp /cal/q4_lt_algos_sm121.bin` (the table shipped with the calibration
files, 81 entries). To go back, change that line and restart. The table has 4,875 entries (sha256 `554f5ab29d2a`), measured by this build on a test host with the
same GPU, driver and image: recorded requests, one prompt for every step of 64 tokens up to 10,240, QuickGate, eight
minutes of mixed load.

| | measured at start | fixed table, first start | fixed table, second start |
|---|---|---|---|
| first-token logprobs of 293 recorded requests | reference | all bit-identical | all bit-identical |
| one-token request of 1.1k tokens, mean / P95 | 211.2 / 232 ms | 211.4 / 229 ms | 212.0 / 229 ms |
| 411 recorded requests, one after the other | 179.1 s | 179.7 s | 180.9 s |

**After every engine or driver update measure the table again and replace it. Never carry an old one over** (one
exception, checked function by function: "Device code" above and "Own patch")**:** the engine
takes every entry that cuBLASLt still accepts, also when it is no longer the fastest or the build has new candidates.
How: start the new build on the test host with the shipped table, run the recorded requests and a prompt for every step
of 64 tokens, copy `q4_lt_algos_sm121.bin` out of the runtime directory, then check two starts with it as above. Two
builds are compared with one common table; that is a separate step before this one.

### What V8.3 offers and we have not turned on

The faster cold prefill (upstream: 18.2K tok/s) comes from the new `unified_decode.env` (`Q4_PF_NVFP4_*`,
`Q4_W17_*`, `Q4_W14_*`, ragged short prefill) and from `--batch-ecap 48`. All of it changes the numbers a
prompt gives. Measured on the test host with that env file (plus our overrides and `Q4_EAGER_FINISH_ARCHIVE=1`, without
`--batch-ecap`): cold prefill of 60k tokens 3.7 s instead of 4.2 s, 150k 8.9 s instead of 10.6 s, one-token requests of
1.1k tokens as fast as before. Of 293 recorded requests none kept its first-token logprobs, 43 gave another first token.

## Switches from earlier states

| variable | default | we set | meaning |
|---|---|---|---|
| `Q4_VMM_RELEASE_ON_FINISH` | 1 | not set | `0` keeps a finished slot's pages mapped |
| `Q4_ARCHIVE_MAX_SLOTS` | 8 | not set | cap on archive entries |
| `Q4_ARCHIVE_MAX_MB` | | 2048 | the reclaimer's mark has to stay above the emergency threshold by more than twice this value (one full archive plus one copy in flight) |

Unchanged from our three PRs (#28, #31, #32, all upstream since 2026-12-22): `Q4_TOK_LP_EVERY`,
`Q4_KV_RECLAIM_MIN_AVAIL_MB`, `Q4_KV_RECLAIM_FILE`, `Q4_EVICT_RETRY_AFTER_S`, `Q4_IPC_SEND_TIMEOUT_S`,
`Q4_SHORT_BESIDE_PREFILL`.

## Own patch: `tools/patches/0001-w19-empty-counters.patch`

**What it fixes.** The engine process ended with `W19 failed stochastic audit` (exit 134) and every open request
was lost. No row was wrong: `Head::report()` (`src/w19_stoch.cu`) took empty counters for a failed audit. All slots
share one set of counters, every sampled prefill clears it (`Head::begin()`), and rows of packed decode steps are
not counted. So a sampled request on slot 0 found `rows=0` when it ended while another request with the same
`top_k` was still in a prefill of more than one chunk. Two more ways lead there through the KV reclaimer: it
refuses a sampled prompt on slot 0 before its prefill, or it takes slot 0 for a sampled prompt on another slot.

**What it changes.** One condition: with more than one slot, or for a request the reclaimer ended, only counted
errors fail the audit. No device code and no number changes. What is given up: with several slots, a request on
slot 0 without any counted row is no longer an error.

**How long.** Upstream `main` at `c0c445e` (V8.3.1) does not have it: built from there without the patch, the engine
ended in 5 of 5 starts on the first run of the trigger. The patch applies there unchanged. Carry it
over every upstream update until upstream has its own fix. The rebuild script applies it, says so when the base
already contains it, and stops when it no longer applies. Then read what upstream changed before dropping it, and
run the trigger below against the new build.

**Trigger** (two requests, two seconds; the build without the patch ends on the first run):

```sh
URL=http://127.0.0.1:8014/v1/chat/completions; M=Qwen/Qwen4-35B-A3B
python3 -c 'import json,random; print(json.dumps({"model":"'$M'","max_tokens":8,"messages":[{"role":"user","content":"\n".join("Line %d: %d"%(i,random.randrange(10**5)) for i in range(5000))+"\nReply with OK."}]}))' > long.json
curl -sN $URL -H 'Content-Type: application/json' -d '{"model":"'$M'","stream":true,"max_tokens":4000,"messages":[{"role":"user","content":"Write a long story about a lighthouse."}]}' > /dev/null & A=$!
sleep 1; curl -s $URL -H 'Content-Type: application/json' -d @long.json & sleep 1.5; kill $A; wait
```

A run that hit the window leaves one line `[W19_STOCH] ... rows=0` in the engine log.

Measured on the test host at `ad632ed`, `deploy-2026-12-24-1` against `deploy-2026-12-24-2`, same env file, same algorithm table.
With this build (`deploy-2026-12-24-3`) again: trigger 25 of 25 runs answered, window hit in all 25, reclaimer cases 3 of 3 and 3 of 3 fine.

| | without the patch | with the patch |
|---|---|---|
| the trigger | ended on run 1 (three more starts the same day: 3 of 3) | 25 of 25 runs answered, window hit in all 25 |
| prompt on slot 0 refused by the reclaimer / slot 0 taken | ended, 2 of 2 / 1 of 1 | 3 of 3 / 3 of 3: the engine stays up and that client gets "Memory ran short" |
| first-token logprobs of 293 recorded requests | reference | all bit-identical, before and after the runs above |
| 98 recorded requests with sampling and a fixed seed | reference | same text |
| one-token request of 1.1k tokens, mean / P95 | 211 / 227 ms | 212 / 229 ms |
| device code (`.nv_fatbin` of `q4_engine`, `q4_engine.o`, `w19_stoch.o`) | reference | byte-identical |

The fixed algorithm table stays the one measured for `deploy-2026-12-24-1`, for the patch and for `c0c445e`: the list of
candidates, the library, the driver and every device function around the matrix calls are the same, so there is nothing new to
measure. One request at a time, no entry was missing. Under parallel load the table is not complete: the engine measured
four entries of its own (all `M=576`), the build before three others (`M=1216`, `M=1920`). An old table may only be carried
over in this case.

## Not included

| PR | reason |
|---|---|
| #24 cache salt per conversation | In upstream since `c3242e2`, off by default, and we leave it off. Our clients send neither `cache_salt` nor `metadata.user_id`, so the salt would come from the system text. The engine uses it only as a filter when it matches a prefix: it can take hits away, never add one. |

## Rebuild on a new upstream main

```bash
git remote add upstream https://github.com/Aldrise/aldrise-qwen4-spark.git   # once
tools/rebuild-deploy.sh                       # builds local branch deploy-rebuild
git diff origin/deploy deploy-rebuild --stat  # what the new upstream main brings
```

The script fetches upstream `main` and `refs/pull/<n>/head` for every listed PR, merges each at
its pinned SHA in list order, reports a PR whose head moved on, applies every patch in
`tools/patches/` as its own commit, stops on a conflict, and puts `DEPLOY.md` and `tools/` on top.
An empty list is fine. It never pushes. After the build and the
checks below pass: push it as `deploy` (`--force-with-lease`), tag the commit that gets rolled out.

To take a PR in or out, or a newer head of one: edit `tools/deploy-merges.txt`, rebuild, test.

## Build and checks before a rollout

- **Read every `getenv` the new upstream state adds and its default in the code.** A default that is on
  changes our engine although our env file did not change (V8.3 had four of them, and switched one behaviour off).
- Build the engine on a test host from the tagged commit (`make`), never on the serving host.
  The build is reproducible except for four bytes: compiler temp names with a process id.
- `make test` (three allocator tests, needs a GPU), `eval/aldrise_quickgate.py` (G1 to G9),
  `tests/test_short_beside_long_prefill.py`.
- Same prompts, same answers and same logprobs as the running build, also for prompts above 2,048 and 8,192 tokens. **Start both engines with the
  same `q4_lt_algos_sm121.bin`** (it lies in `--cache-dir`): the engine times several cuBLASLt
  algorithms the first time it sees a matrix size and keeps the fastest, so two starts of the same
  binary can pick differently and give different first-token logprobs for some prompt lengths.
- The trigger under "Own patch", at least 20 runs: the engine has to stay up.
- A conversation with unrelated short requests between the turns, at least 24 turns: no turn may read
  the whole prompt again.
- Long prompts give the same text with and without neighbours; the reclaimer never lets available
  memory fall below its mark.
- Roll out the tested binaries byte for byte (checksums), not a fresh build.

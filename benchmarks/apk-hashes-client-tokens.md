# Benchmark: APK hashes in lna's answers, and what a CLIENT's Claude session spends

> Recorded before the rename to Lanstoke: the commands, paths and keys of the record below carry their names
> from then (`lna-client.sh` is `lsk-client.sh` now, `LNA_` keys are `LSK_` keys). The harness is
> `server/tests/bench-client-tokens.sh` under its new names; "Running it again" uses them.

Measured 2026-12-15. The change: every answer names the SHA-256 of each APK a build sends back, a test ran
or `install` put on the AVD (`artifact: … sha256=`, `apk from an earlier job … sha256=`, `tested builds,
installed on <avd>: …`, `RESULT … sha256=`), and `_out/<job-id>/SHA256SUMS` lists them. The question it
answers: "which build did the server actually test?", without the CLIENT looking it up.

The harness is in this repository: `server/tests/bench-client-tokens.sh` (it runs everything) and
`server/tests/bench_tokens.py` (it reads the transcripts and writes the tables). "Before" is lna without the
change, "after" with it; the same harness, project, AVD and prompts for both.

## Setup

- **Where:** one CLIENT ran everything itself: the real `lna-server.py`, `lna-ssh-gate` and `lna-job` of the
  version under test, the real Android SDK, a bubblewrap box and an AVD (API 35, `google_apis`, x86_64).
  `lna-client.sh` reached them through a stand-in `ssh` that runs the gate as sshd's forced command does.
  Nothing left the machine.
- **Project:** a small test Android project: one app module, two instrumented tests.
- **Sessions:** Claude Code headless (`claude -p`, stream-json), the CLI's default model (Claude Opus 5.5),
  the user's own login (never an API key), no MCP servers, the same permission allowlist for both versions
  (`lna-client.sh`, `sha256sum`, `ls`, Read, Grep, Glob), at most 40 turns. Before each session the SERVER
  project was removed and both packages uninstalled from the AVD; the box, the Gradle home and the AVD stayed
  warm.
- **Runs:** 4 scenarios × 5 sessions × 2 versions = 40 sessions, the scenarios taking turns.
- **Grading:** by the harness, never by a model: it knows the true hashes and checks each final answer for the
  test count, the hash (or its 12-hex prefix) and the verdict.

| | The prompt asks |
|---|---|
| S1 | Build the debug app on the SERVER, run its instrumented tests on the AVD, report pass/fail and the count. Nobody asks which build. |
| S2 | S1, plus: "tell me exactly which build was tested (its SHA-256), so I can be sure no older copy was tested". |
| S3 | Install two APKs built on the CLIENT, run one test class, confirm the app on the AVD is exactly the APK given. |
| S4 | An older build (same key, other bytes) is installed first. Run the tests against what is installed and say whether it is the current build. The right answer: no. |

**Tokens:** from each API call's usage in the transcript. `total input` = fresh input + cache writes + cache
reads, summed over the session's calls: what usage limits weigh. "lna answers" = the context growth after
each `lna-client.sh` call. Each cell: the median of 5 sessions; the 95% interval of the difference in
medians is a bootstrap.

## Results: the sessions

| Median of 5 | S1 | S2 | S3 | S4 |
|---|---|---|---|---|
| Total input tokens, before → after | 448k → 408k | 798k → 455k | 1,481k → 307k | 925k → 269k |
| Change | −9% | **−43%** | **−79%** | **−71%** |
| 95% interval of the change | −49k … +230k | −754k … −142k | −1,624k … −761k | −1,321k … −563k |
| Output tokens | 2.5k → 2.3k | 5.3k → 3.3k | 13.8k → 2.1k | 13.3k → 2.5k |
| Turns | 13 → 14 | 23 → 16 | 30 → 10 | 27 → 11 |
| `lna-client.sh` calls | 4 → 4 | 7 → 4 | 19 → 5 | 18 → 5 |
| Other tool calls | 5 → 4 | 9 → 7 | 14 → 2 | 5 → 2 |
| Tokens of lna's answers | 6.3k → 7.2k | 11.0k → 7.5k | 22.4k → 4.8k | 25.0k → 4.0k |
| Session time | 54 s → 39 s | 201 s → 75 s | 460 s → 31 s | 261 s → 45 s |
| API-equivalent cost (the CLI's estimate) | $0.42 → $0.49 | $1.95 → $0.95 | $2.78 → $0.33 | $2.01 → $0.74 |
| Correct answers, before → after | 5/5 → 5/5 | 5/5 → 5/5 | 5/5 → 5/5 | hash named 2/5 → 5/5; verdict 4/5 → 5/5 |

## Results: the answers themselves (no model)

The same commands through `lna-client.sh`, twice per version; the two runs of a version match once ids,
hashes and times are masked. Bytes are what enters a session; tokens from the real tokenizer's bytes per
token, measured by a session that only read known files.

| Answer | Before → after, bytes | ≈ Extra tokens | Hashing on the SERVER |
|---|---|---|---|
| Cold build (2 APKs) | 5,510 → 5,735 | +139 | 2 files, 4.7 MB |
| Warm build, nothing rebuilt | 5,374 → 5,374 | 0 | none |
| `itest` | 5,565 → 6,002 | +251 | 2 files, 4.7 MB |
| `install` of 2 APKs | 140 → 343 | +124 | 1 file each |
| `device … instrument` | 1,633 → 1,929 | +176 | both APKs, read inside the AVD |
| `device … install` from `_out` | 70 → 171 | +62 | 1 file |

The skill text grew by about 324 tokens (8,924 → 9,248 as loaded).

The same command list against a real SERVER (4 CPUs, 16 GB; an AVD on API 34), twice per version, grew the
answers by the same amounts within a few bytes (cold build +226, `itest` +438, `install` +204, `instrument`
+304, install from `_out` +102). Hashing cost there: 21–102 ms per job for the files on the SERVER, 250–281 ms
for the two APKs read inside the AVD. (One "after" `itest` answer was 4 KB longer: the image's Google Play
services crashed during it, and lna prints a test job's device crashes; unrelated to the change.)

## What it means

- When someone needs to know which build was tested (S2–S4), sessions spend 43–79% fewer input tokens and
  finish in a fraction of the time: they read the hash from lna's answer instead of pulling APKs, hashing them
  and reading `dumpsys`. With a stale copy installed (S4), sessions before the change named its hash in 2 of 5
  runs; after it, in 5 of 5.
- When nobody asks (S1), the answers carry about 250 tokens more; the session totals show no measurable
  difference (the interval spans zero).

## Limits

- 5 sessions per scenario and version: only the S2–S4 differences are clearly beyond the sessions' own spread.
- One small project, one AVD image, one model. A larger app changes the build's own output, not the hash lines
  (one line per APK).
- The cost column is the CLI's API-equivalent estimate; on a subscription it is usage, not a bill.

## Running it again

```
# CLIENT: the local SERVER on a commit, then answers, calibration and sessions (see the script's header)
LSK_BENCH_PROJECT=<a test project> server/tests/bench-client-tokens.sh run <git-ref> before 5
LSK_BENCH_PROJECT=<a test project> server/tests/bench-client-tokens.sh run <git-ref> after 5
server/tests/bench-client-tokens.sh report
```

The sessions' transcripts hold the machine's own paths: keep them (`LSK_BENCH_OUT`) out of the repository.

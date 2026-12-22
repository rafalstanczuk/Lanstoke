# Build here and test there, release

`SKILL.md` sends a session here when its task needs these; every rule of `SKILL.md` holds for them.

## Build here, test there (fastest when this machine is the stronger one)

```
lsk-client.sh avd start <avd>
lsk-client.sh install <avd> app-debug.apk app-debug-androidTest.apk   # upload to _in/ + install each
lsk-client.sh install <avd> replace app-debug.apk                    # over the same app signed with another key (this session)
lsk-client.sh device <avd> instrument com.example.test/androidx.test.runner.AndroidJUnitRunner class=com.foo.BarTest#m
lsk-client.sh install <avd> queryable orchestrator-1.5.1.apk test-services-1.5.0.apk   # once per AVD start (from androidx.test)
lsk-client.sh device <avd> orchestrate com.example.test/androidx.test.runner.AndroidJUnitRunner clearPackageData=true
lsk-client.sh device <avd> instrument|orchestrate <pkg>/<runner> [k=v ...] [root]   # adb root for this run (google_apis)
lsk-client.sh avd setup save e2e <project>/setup.txt  # a line: what follows device <avd> (install, shell, clear...)
lsk-client.sh avd start <avd> setup=e2e               # and run it: one RESULT device setup line; installed APKs skipped
lsk-client.sh device <avd> shell locksettings set-pin 1234
lsk-client.sh device <avd> finger 1                                  # emulator fingerprint touch + lift (enrol/unlock)
lsk-client.sh device <avd> reboot                                    # waits until booted again
lsk-client.sh device <avd> pull /sdcard/Download/out.txt             # -> _out/<id>/pulled/ (only /sdcard, /storage/emulated/0, /data/local/tmp)
lsk-client.sh device <avd> clear-outputs                             # remove TestStorage outputs of earlier runs
lsk-client.sh device <avd> logcat-size 16M                           # bigger logcat buffer (64K..256M) before a long run
```
`instrument` runs `am instrument -w -r`; each `key=value` becomes `-e key value`. `orchestrate` runs the
same through the AndroidX Test Orchestrator (one process per test; its two APKs are gone after `avd stop`). It ends with
`RESULT … adb_exit=<n> tests=N failed=M skipped=K` and exits non-zero on a failure (`adb_exit=` is adb's own
exit code, 0 also when tests fail: the verdict is the word after the job id). Shell words are plain
words: no spaces, `$`, `*`, quotes or `;`. Everything runs inside the emulator, never on the server.
`shell` takes these commands only: `am` `appops` `cat` `cmd` `content` `date` `dumpsys` `getprop` `id` `input` `locksettings` `ls` `pidof` `pm` `ps` `run-as` `setprop` `settings` `stat` `svc` `uptime` `wm` (`shell run-as <pkg> ls files`: a debuggable app's own files).

## Release and signing (`release`, `sign`)

**Release:** the upload key and its passwords stay here. Both print `signed: <path> (<size>) sha256=… cert sha256=…`;
`release` also names `mapping:` and `native symbols:` for Play (uploading is the user's). The project must set its
release `signingConfig` only when `signing.properties` exists (else `hint:`; tell the user). Key: `ks=`, else that
file or `keystore.properties`; passwords: that file, `LSK_STORE_PASS`/`LSK_KEY_PASS`, or the user at a terminal,
never in a command you write.

## Watching a job (`watch`, the Monitor tool)

`lsk-client.sh watch <job-id>` (the id from `ACK`) holds one connection (the SERVER's `follow`) that stays quiet until
something of the job changes, then prints one line, and ends with its `RESULT` (exit 0 passed, 1 failed, 2 refused). A
job gives at most 18 lines and its RESULT; a build of 2,000 tasks about 13: `job <id> phase=build t=2s tasks=0/~2000 eta~4m0s`, `job <id>
tasks=200/~2000 t=24s` (each tenth), `job <id> stalled quiet=10m0s phase=build last=<its last output>`, `job <id> late
…`, `job <id> failed=1 tests=40/200 …` (where the SERVER counts tests), `job <id> pos=2/3 waits=gradle t=0s`
(its place in line: the first, then once it is next). `watch` alone follows every running job of this session
(`no job of owner=<label> runs here now` ends it). Run it with the Monitor tool, never in a Bash loop:
each line reaches you as it comes (on stdout; Monitor makes no event of stderr), then its exit code,
while you go on with other work. Monitor stops it at its deadline (5 minutes unless you set one, at most 30); run the
same `watch` again and it goes on after the last line it printed. With no answer for 30 minutes it ends
with `lsk-client: no answer from …` (exit 255); run it again later. A stall is no
verdict: `state <id>` says more; tell the user, or `cancel <id>` if they agree. At most 4 watches and waits at once (a
fifth `watch`: `REFUSE follow`). `wait <id> <id>…` (at most 4, Bash timeout 600000): each job's answer as it ends.

## An AVD's idle stop (`stops-in=`, `avd keep`)

Your AVD stops once unused for the SERVER's `LSK_EMU_IDLE_MIN` (60): `state`, `avd list`, `status` say `stops-in=<n>m`
(`after-build`: your build holds it; once, then 10 min more). An open `watch` says once, 10 min before: `avd <avd>
idle=50m stops-in=10m (avd keep <avd>)`; at its end, of those up: `avd <avd> runs, stops-in=<n>m (…)`. Still needed:
`avd keep <avd>` (a use; `for=<min>`: longer, at most `LSK_EMU_KEEP_MAX_MIN`); else let it stop. Another session's:
`any-owner`, only if the user agrees.

## Your errors

- `lsk-client.sh errors mine [n] [since=<hours>]`: this session's refusals, failures and crashes the SERVER logged,
  newest first (10, at most 30; the last 24 h, at most 720), one line each: `<MM-DD HH:MM> <KIND> <the job's words> |
  <its message's first line> job=<id>` (`REFUSE`, `FAIL`, or `ERROR`: a crash or its watcher's error). `errors
  client`: all of this CLIENT's sessions. Paths on the SERVER and tracebacks are left out: for a crash, tell the user
  (the SERVER's user has it whole). `(errors.log reaches back to <MM-DD HH:MM> only)`, or `no errors ... since
  <MM-DD HH:MM> (errors.log keeps nothing older)`: nothing older there; `... older entries not read
  (10 MB)`: older ones were not read. `status` counts them: `errors 24h: yours …; all CLIENTs …`.

## Past results

- Each pull of a job's results adds a line to an index: `$LSK_OUT/index.tsv`, else `.lsk/out/index.tsv` of the
  project. `lsk-client.sh results [n] [mine] [fail] [project=<name>]` reads it here, with no SSH: the newest n (10, at
  most 200), one line each, `<verdict> <secs>s tests=N failed=M (gone) <project>/<job-id>/`: the folder relative to
  the index's (`$LSK_OUT`; without it `.lsk/out/`, so `<job-id>/`), its kind in the id (`-`: not known; `(gone)`:
  the folder was removed; `(gone on the SERVER)`: removed there before a sync could pull them). `mine`: this
  session's; `fail`: every verdict but pass. Without `LSK_OUT` it reads the `.lsk/out/` that `build` pulls into:
  the nearest folder at or above this one with `gradlew` or a `.lsk/out/` of your own (never above a repository's
  root or into `~/`; another user's `.lsk/out/` is never read): run it in the project or below it. `LATEST` in a
  project's results folder names its newest job.
- `lsk-client.sh results sync`: the ended builds and tests (gradle, test, instrument, orchestrate jobs; never an AVD's
  start or a screenshot) of this session (no label: of this CLIENT) that the index lacks, pulled once each where
  `run <project> <job>` would put them (no `LSK_OUT`: this project's and those of no project), then `results: N
  pulled, M failed to pull[, K gone on the SERVER][; J of other projects: …]` (failed ones come next time; gone
  ones are indexed, never asked again). Each job is filed by its project's whole name, which the SERVER's `jobs kind=` gives (an
  older SERVER's: a cut name is matched to the projects it holds; two alike: at `$LSK_OUT`'s top, of no project).
  Use it after a lost connection or a detached job you did not wait for. Without `LSK_OUT`, in a folder that is no
  project (no `gradlew` or `.lsk/out/` at or above it: the parent of your projects) it is refused, exit 2: run it in
  the project.

# Reading results: the lines of a given case

What every answer says is in `SKILL.md`, "Reading results"; here are the lines that come only in some cases.
Read the section of the line you got.

## Which build was tested

- Which build was tested: `itest`/`test` name the APKs they built
  (`artifact:`) and those they did not rebuild (`apk from an earlier job (not rebuilt now): ... sha256=`).
  `device … instrument|orchestrate` first prints `tested builds, installed on <avd>: <app> (<size>) sha256=…;
  <test-pkg> …; shell uid=2000` (read before the run; `not installed` when absent; `shell uid=0
  root`: adbd ran as root, unlike on a phone). Their `ACK` line, and `avd list`
  for a running AVD, end with `webview=<version> gms=<version>` (`none`: not in the image). `device … install` ends with
  `RESULT device install pass exit=0 sha256=<64 hex>` of the file installed. To match a local APK, compare
  with `sha256sum <apk>`; after a pull, `sha256sum -c SHA256SUMS` in `.lsk/out/<id>/`.

## An AVD that did not start, or stopped

- An `avd start` (or `itest`) whose
  emulator exits answers `REFUSE avd <avd> did not start: …`, saying so when
  only the SERVER's user can fix it: tell the user, use another AVD. A boot says `settled after N s`, or `not settled after N s: <why>; going on`.
- `avd start` answering `REFUSE … stayed 'device unauthorized'`: that AVD's data trusts another machine's adb
  key. Tell the user; use another AVD. `avd wipe <avd>` fixes it but erases that AVD's data for good: only when
  the user asks for that AVD, and only one `avd list` marks `wipe allowed`; every later boot is a first boot.
- `network=none (<why>)` in the `booted` line: tests that need the network fail on that AVD: tell the user;
  run them on this CLIENT. `network=unknown` or `ok (not validated)`: they may fail.
  `modem=none`: no modem at start; cellular tests may fail.
- `avd start` saying `the emulator found a lock that an earlier emulator of it left …` needs nothing; a refusal
  `… found a lock in that AVD's folder held (L-14): …`: tell the user, use another AVD.
- A job on an AVD that stopped says why and when: `no AVD of Lanstoke runs as <serial> (any more): avd <avd> stopped at
  <time> by <who>: <why>` (also after `device logs: none`): `by CLIENT <name>` (maybe another session
  here), the SERVER's user, or `by Lanstoke` (`idle for N min`, a failed boot); no `by`: `the emulator exited
  without a stop from Lanstoke`, its exit code and errors: `avd log <avd>`; tell the user if it recurs. Another
  CLIENT's run shows only `its last run, another CLIENT's, stopped at <time>`.

## An AVD that boots

- Each boot (`avd start`, a `test`, `avd wipe`, `avd uninstall`) says each stage once, as it reaches it: `avd <avd>
  stage=<stage> t=<s>s`, the stage `adb-offline`, `adb-unauthorized` (with `refuse-at=<s>s`: refused there if adb
  stays unauthorized; said again when that moves, twice at most), `adb-device`, `booting`, `settling`. A brief answer shows the last
  stage only of a boot that did not end booted, before its refusal. `state`: `avd <avd> booting as <serial> for <you>:
  stage=<stage> t=<s>s[ refuse-at=<s>s] (<s>s in it)`.
- A job of yours that finds its AVD booting under another job of yours says `avd <avd> stage=<stage> t=<s>s: another
  job of yours boots it (<job-id>); waiting for that boot`, then goes on once it booted (a `device` job: `avd <avd>
  already running as <serial>`), or is refused with how that boot ended. A boot whose job was killed first is taken
  over: `... the job that booted it (<job-id>) ended before its boot did; this job takes that boot over`, then its
  booted line. With `queue=no`: `REFUSE busy (queue=no): <host>/avd:<avd> is booting under another job of yours`.
  Start an AVD once, then send its jobs.

## A test while it runs, and its failures

- `device <avd> instrument|orchestrate` says `tests=<done>/<total> failed=<n> t=<t>` at each tenth of the tests (no
  total under the Orchestrator: at 10, 20, 40, 80 … tests), and each failure at once: `FAILED <Class>#<method>: <its
  stack's first line>`, 5 at most, then `+<n> more failed: _out/<id>/instrument.txt` (`orchestrate.txt`) after the
  run. A brief answer leaves the `tests=` lines out and keeps 3 `FAILED` lines (2 and the `tests:` line when more
  failed), the first with their reasons, the rest names only: every reason is in that file (`--full`, or pull it).
- A Gradle test run (`itest`, `test`, connected tasks) prints AGP's own count lines, `<device> Tests 26/209
  completed. (3 skipped) (0 failed)`: an answer keeps a device's first, the first in each fifth of its total and its
  last; `job.log` keeps every one.
- `state <id>` while it runs: `tests=<done>[/<total>] failed=<n>[ skipped=<n>][ failed-all=<n>] now=<Class>#<method>
  for=<t>` (a Gradle run: the counts of the task that printed last, `for=` since its count moved; `failed-all`: its
  earlier runs and `TEST-*.xml` failed more), or, before AGP counts, `test-classes=<files> tests=<n> failed=<n>` from
  the `TEST-*.xml` written so far.

## Null screenshots

- `screenshots: N null (busy)`: UiAutomation's 1 s capture wait ran out in a busy guest, not the app. A test that
  captures should take a throwaway shot first and retry a null once itself; a null again, or on an idle SERVER, is
  the test's or the app's.

## Two uninstalls

- Two uninstalls; pick the one the task needs:
  - `device <avd> uninstall <pkg>`: the usual one, for the running session (the AVD boots `-read-only`: the app is
    back after `avd stop`). A package that is not there passes (`… not installed …: nothing to remove`).
  - `INSTALL_FAILED_UPDATE_INCOMPATIBLE` (the AVD holds the app signed with another key): `replace`, after the
    path in `device <avd> install <apk> replace`, before the APKs in `install <avd> replace <apk>...`, or
    `itest . <avd> install=replace`: Lanstoke uninstalls that package for this session, installs or tests once
    more, and says so (after a failed run it may be gone already: `nothing to uninstall; testing again`).
  - `avd uninstall <avd> <pkg>`: for good, in the stopped AVD's stored data, for every later boot and CLIENT: only
    when the task needs the AVD without the app, where `avd list` says `uninstall allowed`; report that you
    changed the SERVER's AVD. A cancel once it uninstalled waits for its end: `aborted cancelled (uninstalled;
    snapshots removed)` (the same for `avd wipe`: `(wiped at launch)`): the change stays.

## Waiting in line

- `QUEUED <id> pos=2/3 start~6m waits=gradle (ahead: 1 running eta~4m, 1 waiting)`: your build waits in line for a
  Gradle slot; the jobs of every CLIENT start in the order they came. `pos=1` is next; `start~` adds up the usual
  times of what runs and waits before it (`?`: not known yet). A new `QUEUED` line comes only when your place moves:
  don't resend, don't poll.
- `lsk-client.sh queue` (two lines): `queue gradle 1/1: <id> yours owner=<label> t=12m eta~4m | waiting 2: yours
  start~4m, another CLIENT start~16m` and `queue emus 2/2: <avd> yours … idle=3m stops-in=57m, 1 AVD of another CLIENT |
  free~?`. Another CLIENT's jobs show only as `another CLIENT` with their times (`CLIENT <name>` where the SERVER's
  user turned names on).
- No AVD slot free: `avd start <avd> queue=<min>` waits in line up to that long (`waits=emus`), then starts or ends
  `REFUSE …; waited <min> min in line`; `…; it never fits: <why>` comes at once (don't resend it). Without `queue=`
  it is refused at once, also while other starts wait in line (`… AVD start(s) wait in line for a slot`). A test
  never waits for an AVD slot: `avd start <avd> queue=<min>` first, then the test.
- `queue=no` is refused while jobs wait in line (`held for the line: <n> job(s) waiting before it`).
- AVD windows (`reserve`): start its AVD within 5 min of its start (`RESERVED r<id> …` says when) or it ends; `note: reserved …`: another session's.

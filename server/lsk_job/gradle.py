# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Gradle jobs: allowed flags and env words, workers, the build in the box, collecting outputs."""
import contextlib
import os
import re
import time
from pathlib import Path

from . import settings, avds, box, devices, emu, jdk, jobio, locks, overview, sdk, watch


# ----------------------------------------------------------------- gradle
TASK = re.compile(r"^:?[A-Za-z][A-Za-z0-9_.-]*(:[A-Za-z0-9_.-]+)*$")
FLAGS = {"--offline", "--continue", "--info", "--stacktrace", "--full-stacktrace", "--rerun-tasks",
         "--parallel", "--no-parallel", "--build-cache", "--no-build-cache", "--configuration-cache",
         "--no-configuration-cache", "--dry-run", "-q", "--quiet", "--warning-mode=all",
         "--refresh-dependencies", "--profile", "--no-daemon",
         "--rerun"}                    # re-runs only the task it follows (Gradle 7.6+)
# -P<name> alone sets the property to "" (a switch for providers.gradleProperty(..).isPresent)
PROP = re.compile(r"^-P[A-Za-z0-9._-]{1,100}(=[A-Za-z0-9._,:/#@+=*$-]{0,200})?$")
TESTS = re.compile(r"^[A-Za-z0-9_.*#$-]{1,200}$")


WORKERS = re.compile(r"^--max-workers=([0-9]{1,2})$")


def job_workers():
    """--max-workers for a build that names none: the CPUs the load leaves free now, 1..LSK_GRADLE_WORKERS."""
    cpus, la, cap = os.cpu_count() or 1, os.getloadavg()[0], int(settings.CONF["LSK_GRADLE_WORKERS"])
    return max(1, min(cap, int(cpus - la))), f"{cpus} CPUs, load {la:.1f}, at most LSK_GRADLE_WORKERS={cap}"


# env=<NAME>=<value> words: environment variables for the build and its JVM tests (L-10). Never the
# box's own settings (every name box_env_vars sets, and the proxy's), JVM options, the loader, adb or Lanstoke's own.
ENV_WORD = re.compile(r"^env=([A-Z][A-Z0-9_]{0,63})=([A-Za-z0-9._,:/#@+=*$-]{0,200})$")
ENV_DENY = {"JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "_JAVA_OPTIONS", "JAVA_OPTS", "CLASSPATH", "SHELL", "USER"}
ENV_DENY_PREFIX = ("LD_", "GRADLE_", "ANDROID_", "ADB_", "JAVA_", "JDK_", "LSK_")
ENV_MAX = 16


def split_env(args):
    """(env dict, the other words) from a gradle or test job's words."""
    env, rest = {}, []
    deny = ENV_DENY | set(box.box_env_vars("x")) | set(box.PROXY_ENV)
    for a in args:
        if not a.startswith("env="):
            rest.append(a)
            continue
        m = ENV_WORD.match(a)
        if not m:
            raise jobio.Refuse(f"bad env word: {a} (env=<NAME>=<value>; NAME: A-Z 0-9 _, starting with a letter; "
                         "value: letters, digits ._,:/#@+=*$-)")
        name = m.group(1)
        if name in deny or name.startswith(ENV_DENY_PREFIX):
            raise jobio.Refuse(f"env {name} not allowed: the box sets it, or it changes the JVM, the loader, adb or Lanstoke")
        env[name] = m.group(2)
    if len(env) > ENV_MAX:
        raise jobio.Refuse(f"at most {ENV_MAX} env words")
    return env, rest


def gradle_args(args):
    out, i = [], 0
    while i < len(args):
        a = args[i]
        if a == "--console=plain":             # the server always passes it
            i += 1
            continue
        m = WORKERS.match(a)
        if m:
            if not 1 <= int(m.group(1)) <= (os.cpu_count() or 1):
                raise jobio.Refuse(f"--max-workers must be 1..{os.cpu_count()} on {settings.HOST}")
            out.append(a)
        elif a in ("-x", "--exclude-task", "--tests") and i + 1 < len(args):
            v = args[i + 1]
            if not (TESTS if a == "--tests" else TASK).match(v):
                raise jobio.Refuse(f"bad value for {a}: {v}")
            out += [a, v]
            i += 1
        elif a in FLAGS or PROP.match(a) or TASK.match(a):
            out.append(a)
        elif a.startswith("-P"):
            raise jobio.Refuse(f"gradle argument not allowed: {a} (a property is -P<name> or -P<name>=<value>; "
                         "name: letters, digits . _ -; value: letters, digits ._,:/#@+=*$-)")
        else:
            raise jobio.Refuse(f"gradle argument not allowed: {a}")
        i += 1
    if not any(TASK.match(a) for a in out):
        raise jobio.Refuse("no gradle task given")
    return out


BUILD_SUBS = ("outputs", "reports", "test-results")
TMP_DEPTH = 4                                  # /tmp/lsk-box-<peer>/<root>/<module>/<sub-module>


def build_dirs(proj):
    """(build dir, its name under _out/<id>/): the project's build/ dirs, then any dir in the
    box's /tmp that holds outputs/, reports/ or test-results/ (a build relocated to /tmp)."""
    dirs = [(b, b.relative_to(settings.WS)) for b in proj.glob("**/build") if b.is_dir() and not b.is_symlink()]
    if settings.BOX_TMP.is_dir() and not settings.BOX_TMP.is_symlink():
        for root, subdirs, _ in os.walk(settings.BOX_TMP):          # never follows symlinks
            r = Path(root)
            rel = r.relative_to(settings.BOX_TMP)
            if rel.parts and any(s in subdirs for s in BUILD_SUBS):
                dirs.append((r, Path("_tmp") / rel))
            subdirs[:] = [] if len(rel.parts) >= TMP_DEPTH else \
                [s for s in subdirs if s not in BUILD_SUBS and not s.startswith(".")]
    return dirs


PACKAGES = (".apk", ".aab", ".aar")


def collect(proj, t0):
    """Copy this job's fresh build outputs into _out/<id>/; the packages as (path, sha256, size), their hashes also
    in _out/<id>/SHA256SUMS (sha256sum -c, paths from that folder). Each file is read from the workspace (or the
    box's /tmp) and written to _out following no link (S-4); a package is hashed from the bytes copied."""
    found, sums = [], []
    for build, name in build_dirs(proj):
        root = settings.BOX_TMP if build.is_relative_to(settings.BOX_TMP) else settings.WS
        for sub in ("outputs/apk", "outputs/bundle", "outputs/aar", "outputs/androidTest-results",
                    "outputs/connected_android_test_additional_output",
                    "outputs/mapping", "outputs/native-debug-symbols",     # a release's R8 mapping and native symbols
                    "reports", "test-results"):
            src = build / sub
            if not src.is_dir() or src.is_symlink():
                continue
            for f in src.rglob("*"):
                if f.is_file() and not f.is_symlink() and f.stat().st_mtime >= t0 - 1:
                    rel = name / f.relative_to(build)
                    pkg = f.suffix in PACKAGES
                    copied = jobio.out_copy(f.relative_to(root), rel, root=root, want_hash=pkg)
                    if copied and pkg:                                   # the copy that comes back
                        hexd, size, secs = copied
                        jobio.hashed(size, secs)
                        found.append((str(Path("_out") / jobio.JOB_ID / rel), hexd, size))
                        sums.append(f"{hexd}  {rel}\n")
    if sums:
        jobio.out_write("SHA256SUMS", "".join(sums))
    return found


def earlier_apks(proj, t0, limit=20):
    """A test job's APKs that this job did not rebuild: what an earlier build left in outputs/apk, and what the
    test task installed then (AGP uninstalls them after the run, so the AVD cannot be asked afterwards).
    [(where, sha256, size)], at most `limit`, and how many more."""
    found = []
    for build, name in build_dirs(proj):
        root = settings.BOX_TMP if build.is_relative_to(settings.BOX_TMP) else settings.WS
        src = build / "outputs" / "apk"
        if not src.is_dir() or src.is_symlink():
            continue
        for f in sorted(src.rglob("*.apk")):
            if f.is_file() and not f.is_symlink() and f.stat().st_mtime < t0 - 1:
                found.append((str(name / f.relative_to(build)), f, root))
    hashed = []
    for where, f, root in found[:limit]:
        try:
            hashed.append((where, *jobio.sha256_file(f, root=root)))      # following no link (S-4)
        except OSError:
            continue
    return hashed, max(0, len(found) - limit)


TAG_MAX = 4096                # a start tag of a TEST-*.xml longer than this is no tag to count
ANGLE = re.compile(r"[<>]")


def start_tags(txt, name):
    """(start, end) of each <name ...> start tag in txt, at most TAG_MAX characters, one that holds a '<' none. One
    pass: each look for the tag's end stops at the next '<', where the next tag begins, so a file the CLIENT's build
    wrote costs time in proportion to its size, whatever it holds (a regex's [^>]* from every <name scanned to the
    file's end: quadratic, and the GIL held throughout)."""
    key, out, i = "<" + name, [], 0
    while (i := txt.find(key, i)) >= 0:
        j = i + len(key)
        if j < len(txt) and (txt[j].isalnum() or txt[j] in "_-.:"):      # <testsuites is no <testsuite
            i = j
            continue
        m = ANGLE.search(txt, j, j + TAG_MAX)
        if m and m.group() == ">":
            out.append((i, m.end()))
        i = j
    return out


def attr_count(tag, k):
    return int((re.search(rf'\s{k}="([0-9]{{1,7}})"', tag) or [0, 0])[1])


def suite_counts(x, got=None, names=True):
    """(tests, failures + errors, failed Class#method names) of one TEST-*.xml. A JVM test task writes one
    <testsuite> a file; AGP's connected tests write one file a device, a <testsuites> root over a <testsuite> for
    each class (on the SERVER: 209 tests, of which only the first class's 2 were counted). The root's totals count
    when it has them, else the sum of every <testsuite>. Read following no link (S-4; got: what read_under gave).
    Linear in the file's size (start_tags); names=False: the counts only (the live count, TestFiles)."""
    got = got or jobio.read_under(x)
    if not got:
        return 0, 0, []
    txt = got[0].decode(errors="replace")
    root = [txt[a:b] for a, b in start_tags(txt, "testsuites")[:1]]
    tags = root if root and re.search(r'\stests="[0-9]', root[0]) else [txt[a:b] for a, b in start_tags(txt, "testsuite")]
    tests = sum(attr_count(t, "tests") for t in tags)
    fails = sum(attr_count(t, "failures") + attr_count(t, "errors") for t in tags)
    failed = []
    for a, b in start_tags(txt, "testcase") if names else ():
        if not txt[b:b + 256].lstrip().startswith(("<failure", "<error")):
            continue
        tag = txt[a:b]
        n, c = re.search(r'\sname="([^"]{1,512})"', tag), re.search(r'\sclassname="([^"]{1,512})"', tag)
        if n and c:
            failed.append(f"{c[1]}#{n[1]}")
    return tests, fails, failed


def test_summary(proj, t0, skip=()):
    """The tests this job ran: the TEST-*.xml written since it started, but those of test tasks Gradle did not
    run now (skip: their files, from not_run_tests, whatever their time: a task from the build cache gets its
    files back now)."""
    tests = fails = 0
    failed = []
    xmls = [x for b, _ in build_dirs(proj) for sub in ("test-results", "outputs") if (b / sub).is_dir()
            for x in (b / sub).rglob("TEST-*.xml")]
    for x in xmls:                                           # only a file written since: its time from its fd,
        got = None if x in skip else jobio.read_under(x, since=t0 - 1)   # before any read, never through a link
        if not got:
            continue
        n, f, names = suite_counts(x, got)
        tests, fails = tests + n, fails + f
        failed += names
    return tests, fails, failed[:20]


class TestFiles:
    """The TEST-*.xml a running Gradle job wrote so far (M-5): counted from its watcher's thread every
    watch.TESTS_EVERY_S, for state only. A file under a build folder's test-results/ written since the job started,
    read following no link (S-4), and read again only when its size or time changed; the build folders found anew at
    every 4th count (a walk of the project). Of each file only its first READ_MAX bytes (a JVM test task's totals are
    in its first tag), and READ_PASS_MAX bytes a count in all, each file counted as what it read, a page at least (so
    1000 small files are one count, never 32 a count): the files past that wait for the next count.
    {classes: files, done: tests, failed: failures + errors}, or None."""
    READ_MAX, READ_PASS_MAX, READ_MIN = 256 * 1024, 8 * 1024 * 1024, 4096

    def __init__(self, proj, t0):
        self.proj, self.t0, self.n, self.tops, self.seen = proj, t0, 0, [], {}

    def __call__(self):
        if self.n % 4 == 0:
            self.tops = [b / "test-results" for b, _ in build_dirs(self.proj)]
        self.n += 1
        files = tests = fails = read = 0
        for top in self.tops:
            if top.is_symlink():
                continue
            for root, _, names in os.walk(top):                  # never follows a link below top
                for name in names:
                    if not (name.startswith("TEST-") and name.endswith(".xml")):
                        continue
                    x = Path(root) / name
                    try:
                        st = os.lstat(x)
                    except OSError:
                        continue
                    if st.st_mtime < self.t0 - 1:
                        continue
                    if (c := self.seen.get(x)) is None or c[0] != (st.st_size, st.st_mtime_ns):
                        if read >= self.READ_PASS_MAX:                 # the next count reads it
                            continue
                        got = jobio.read_under(x, self.READ_MAX, since=self.t0 - 1)
                        read += max(len(got[0]) if got else 0, self.READ_MIN)   # what it read; a file costs a page
                        n, f, _ = suite_counts(x, got, names=False) if got else (0, 0, [])
                        c = self.seen[x] = ((st.st_size, st.st_mtime_ns), n, f, bool(got))  # not read again
                    if c[3]:                                   # a link, a FIFO: no file of its tests
                        files, tests, fails = files + 1, tests + c[1], fails + c[2]
        return {"classes": files, "done": tests, "failed": fails} if files else None


def gradle_run(proj, gargs, serial, env):
    """One Gradle run in the box; its answer shows AGP's count lines folded (M-5: watch.AgpFold), its log all of them."""
    with jobio.folded(watch.AgpFold()):
        return box.box_run([str(proj / "gradlew"), "--console=plain", *gargs], proj, box.box_env(serial, env),
                           int(settings.CONF["LSK_GRADLE_MAX_MIN"]) * 60)


# a task Gradle did not run now (--console=plain prints its outcome after its path); L-16
NOT_RUN_TASK = re.compile(r"^> Task ((?::[A-Za-z0-9_.-]+)*):([A-Za-z][A-Za-z0-9_]*) (UP-TO-DATE|FROM-CACHE)$")


def not_run_tests(proj, log_text):
    """Tests in the test tasks this job's Gradle found up to date or took from the build cache: their
    test-results/<task>/TEST-*.xml, from the last time they ran. The task's project path (from the log, which
    the box writes) is only matched against build_dirs(), never made into a path: :a:b is <project>/a/b/build,
    and a build moved into the box's /tmp is matched by its last name. (tests, failed, tasks, {files})."""
    dirs = build_dirs(proj)
    tests = fails = tasks = 0
    files, seen = set(), set()
    for line in log_text.splitlines():
        m = NOT_RUN_TASK.match(line.strip())
        if not m or m.group(0) in seen:
            continue
        seen.add(m.group(0))
        segs = tuple(s for s in m.group(1).split(":") if s)
        if any(s in (".", "..") for s in segs):
            continue
        for b, name in dirs:
            if name.parts[:1] == ("_tmp",):                  # moved into the box's /tmp: its last name
                if not (segs and b.name == segs[-1]):
                    continue
            elif b.parent.relative_to(proj).parts != segs:   # :a:b is <project>/a/b/build
                continue
            d = b / "test-results" / m.group(2)
            if (b / "test-results").is_symlink() or d.is_symlink() or not d.is_dir():
                continue
            found = []
            for root, _, names in os.walk(d):                # never follows a link
                found += [Path(root) / n for n in names if n.startswith("TEST-") and n.endswith(".xml")
                          and not (Path(root) / n).is_symlink() and (Path(root) / n).is_file()]
            if found:
                tasks += 1
                for x in found:
                    n, f, _ = suite_counts(x)
                    tests, fails = tests + n, fails + f
                    files.add(x)
                break
    return tests, fails, tasks, files


ERROR_LINE = re.compile(r"^(e: |> Task \S+ FAILED|Execution failed for task|FAILURE: |BUILD FAILED|ERROR:|"
                        r"\S+\.(kt|java|kts|xml):\d+(:\d+)?: (error|Error)|\S.* > .* FAILED$|"
                        r"Lint found .*errors|Analysis failed|Could not (resolve|find|determine)|"
                        r"Test failed:|INSTRUMENTATION_FAILED|.*Exception: )")


TOOLCHAIN = re.compile(r"Unable to download toolchain matching|No matching toolchains found|"
                       r"No locally installed toolchains match|Cannot find a Java installation on your machine")


def build_errors(text, limit=80):
    """The lines that say why a build failed: Kotlin/javac/AAPT errors, failed tasks and tests, and
    Gradle's whole "* What went wrong:" block. Written to _out/<id>/errors.txt and printed."""
    out, block = [], False
    for line in text.splitlines():
        if line.startswith("* What went wrong:"):
            block = True
        elif line.startswith(("* Try:", "* Get more help", "BUILD ")) and block:
            block = False
        if block or ERROR_LINE.match(line):
            if not out or out[-1] != line:
                out.append(line)
    return out[:limit] + ([f"... {len(out) - limit} more lines in errors.txt"] if len(out) > limit else []), out


JAVA_HOME_LINE = re.compile(r"^org\.gradle\.java\.home\s*[=:\s]\s*(.*)$")
ARCH = re.compile(r"amd64|x86[-_]64|x64|aarch64|arm64|i[36]86|ppc64le|s390x", re.I)


def pinned_java_home(proj):
    """org.gradle.java.home in the project's gradle.properties (the last one counts, as in Java), or None."""
    got = jobio.read_under(proj / "gradle.properties", limit=1_000_000)     # following no link (S-4)
    if not got:
        return None
    text = got[0].decode(errors="replace")
    pin = None
    for line in text.splitlines():
        line = line.strip()
        if line[:1] in ("#", "!"):
            continue
        m = JAVA_HOME_LINE.match(line)
        if m:
            pin = m.group(1).strip().replace("\\:", ":").replace("\\=", "=").replace("\\\\", "\\") or None
    return pin


def path_major(pin):
    """The Java major version a JDK path names (java-17-openjdk-amd64, jdk-21.0.2, jdk1.8.0_301,
    temurin-17.jdk/Contents/Home, C:\\...\\jdk-17), or None."""
    for part in reversed(re.split(r"[\\/]+", pin)):
        if part.lower() in ("", "home", "contents", "jre"):
            continue
        m = re.search(r"(\d+)(?:\.(\d+))?", ARCH.sub("", part))
        if not m:
            return None
        v = int(m.group(2)) if m.group(1) == "1" and m.group(2) else int(m.group(1))
        return v if 6 <= v <= 99 else None
    return None


def java_home_arg(proj):
    """A project whose gradle.properties pins org.gradle.java.home to a JDK the box does not have (a path on
    the CLIENT): -Dorg.gradle.java.home for this host's JDK of the same major version, said in the job's
    output; with no such JDK, a refusal that names the pin and this host's JDKs. [] when nothing is pinned
    or the box has it. A -D on the command line wins over the project's file, which stays unchanged."""
    pin = pinned_java_home(proj)
    if not pin:
        return []
    have = jdk.jdks()
    p = Path(pin)
    if any(Path(q) == p for _, q in have) or (p.is_absolute() and str(p.resolve()).startswith(jdk.BOX_RO)
                                                and (p / "bin" / "java").is_file()):
        return []
    v = path_major(pin)
    use = next((q for w, q in have if w == v), None) if v else None
    if not use:
        if v:
            avds.request_setup(f"jdk {v}", "a CLIENT's project pins org.gradle.java.home to that version")
        raise jobio.Refuse(
            f"the project's gradle.properties pins org.gradle.java.home={pin}, which {settings.HOST} does not have"
            + (f", and {settings.HOST} has no JDK {v} (written down for its user: server/install.sh setup)" if v
               else ", and Lanstoke cannot tell its Java version from that path")
            + f". {settings.HOST}'s JDKs: {jdk.jdks_text()}. Comment out that line in your copy (Gradle then runs on "
            f"{settings.HOST}'s JDK), or name a JDK version in the path")
    jobio.say(f"java home: the project pins org.gradle.java.home={pin}, which {settings.HOST} does not have; this build "
              f"uses {settings.HOST}'s JDK {v} at {use} (-Dorg.gradle.java.home; your files are unchanged)")
    return [f"-Dorg.gradle.java.home={use}"]


@contextlib.contextmanager
def test_bridge(serial, adb_target, no_queue=False):
    """A test job's way from its box to its AVD, checked against the box that runs it (box_start may keep a box
    on this host's network while another build of this CLIENT runs in it): an AVD of its own network through
    the bridge, from a box of its own network only; an AVD on this host's network from a box on it."""
    if not serial or settings.CONF["LSK_SANDBOX"] != "1":
        yield
        return
    box.box_start(no_queue=no_queue)
    net = {True: "a network of its own", False: "this host's network"}
    box_own = box.box_net_mode() == "own"
    if box_own != bool(adb_target):
        raise jobio.Refuse(f"your box runs on {net[box_own]} and the AVD as {serial} on {net[bool(adb_target)]}: a test "
                           "cannot cross them; box stop (once your other builds end) or avd stop, then send it again")
    if adb_target:
        with box.AdbBridge(adb_target):
            yield
    else:
        yield


def queue_check(proj_name, test_avd=None, own_proj=False):
    """queue=no (L-22): refuse now, before an ACK (and before a test's AVD boots), where the job would wait: its
    project's lock (unless own_proj: this job holds it), this CLIENT's adb bridge (a test on an AVD of its own network),
    a Gradle slot (free, memory, CPUs), or this host's own Gradle use. What is free now may be taken first: then the
    lock itself refuses, as at once."""
    for name in ([] if own_proj else [f"proj@{settings.PEER}@{proj_name}"]) + (
            [f"adb@{settings.PEER}"] if test_avd and box.net_own() else []):
        if locks.recheck(lambda: locks.lock_held(name)):
            raise jobio.Refuse(f"busy (queue=no): {settings.HOST}/{name} held by {locks.holder_text(name)}")
    if why := locks.recheck(locks.GradleSlot(0, own_avd=test_avd).why_not):
        raise jobio.Refuse(f"busy (queue=no): {settings.HOST}/gradle {why}")
    if who := locks.local_user("gradle"):
        raise jobio.Refuse(f"busy (queue=no): {settings.HOST}/gradle in local use: {who}")


def do_gradle(proj_name, args, serial=None, kind="gradle", replace=False, no_queue=False, proj_lock=None):
    """A Gradle job in proj_name, on serial for a test. proj_lock: the project's lock, which the caller holds already
    (a queue=no test takes it before its AVD boots, L-22); else taken here."""
    proj = jobio.project_dir(proj_name)
    env, rest = split_env(args)
    gargs = gradle_args(rest)
    adb_target = None
    if serial:
        # the build reaches the AVD only on the same side: a box of its own network through this job's bridge to
        # the AVD's own adb server (S-1, S-3), a box on this host's network through this host's adb server
        d = emu.state_of_serial(serial)
        own_avd = bool(d and d.get("adb"))
        if box.net_own() != own_avd:
            avd = d["avd"] if d else serial
            raise jobio.Refuse(f"avd {avd} runs on {'a network of its own' if own_avd else "this host's network"} (started "
                               f"before LSK_NETWORK={settings.CONF['LSK_NETWORK']} took effect on {settings.HOST}), which a "
                               f"build here cannot reach: avd stop {avd}, then send the test again")
        if own_avd and not emu.own_ready(d):
            raise jobio.Refuse(f"avd {d['avd']}: its own adb server is not ready, or gone (or it started before {settings.HOST} "
                               f"checked its sockets); avd stop {d['avd']}, then avd start {d['avd']}")
        adb_target = (lambda: emu.own_connect(d, "adb")) if own_avd else None
    test_avd = (emu.state_of_serial(serial) or {}).get("avd") if serial else None    # its own AVD: no CPU check for it
    if no_queue:
        queue_check(proj_name, test_avd, own_proj=proj_lock is not None)
    jobio.job_start(kind, [kind, proj_name, *args], avd=test_avd)
    jobio.say(f"ACK {jobio.JOB_ID} started gradle {' '.join(gargs)} in {proj_name}" + (f" on {serial}" if serial else ""))
    watch.set_phase("queue")                               # its turn: a wait, never quiet
    if env:
        jobio.say(f"env: {' '.join(sorted(env))}")
    gargs += java_home_arg(proj)
    t0 = time.time()
    verdict, rc, log_from = "fail", 1, 0
    loadw = overview.LoadWatch()
    if serial:
        devices.device_logs_start(serial)
    try:
        end = time.time() + int(settings.CONF["LSK_QUEUE_MIN"]) * 60
        # never two jobs in one project; then one of the host's Gradle slots, within the same wait
        # queue=no (L-22): each of these refuses at once instead of QUEUED
        with (contextlib.nullcontext() if proj_lock else
              locks.Lock(f"proj@{settings.PEER}@{proj_name}", wait_s=int(settings.CONF["LSK_QUEUE_MIN"]) * 60,
                         no_queue=no_queue)), \
                (locks.Lock(f"adb@{settings.PEER}", wait_s=max(0, int(end - time.time())), no_queue=no_queue)
                 if adb_target else contextlib.nullcontext()), \
                locks.GradleSlot(wait_s=max(0, int(end - time.time())), own_avd=test_avd, no_queue=no_queue), \
                test_bridge(serial, adb_target, no_queue):
            # local use: hold who gradle; Lanstoke's own other builds are told apart by their workspace dir
            locks.wait_local("gradle", int(settings.CONF["LSK_QUEUE_MIN"]) * 60, no_queue=no_queue)
            if no_queue and settings.CONF["LSK_SANDBOX"] == "1":
                box.box_start(no_queue=True)               # its box now, so box_run below finds it started (L-22)
            if not any(WORKERS.match(a) for a in gargs):            # sized now, after any wait
                n, why = job_workers()
                gargs.append(f"--max-workers={n}")
                jobio.say(f"workers: {n} ({why})")
            loadw.start()                                  # the host's load from here to the run's end (L-36)
            # watched, never stopped (W-1); its tests counted as they run (M-5): AGP's own lines, else TEST-*.xml
            watch.set_phase("build", watched=True, procs=box.run_procs, probe=TestFiles(proj, t0))
            jobio.chmod_under(proj / "gradlew", 0o755)     # through no link: never another file of this host's
            rc = gradle_run(proj, gargs, serial, env)
            if rc not in (0, 124, 255) and sdk.sdk_auto_install():
                jobio.say(f"building again, now that {settings.HOST}'s SDK has what the build asked for")
                log_from = jobio.log_pos()
                rc = gradle_run(proj, gargs, serial, env)
            # install=replace (L-18): an app on the AVD signed with another key goes for this session, and the test
            # runs once more; at most twice (the app, then its test APK), as the SDK's own retry above
            for _ in range(2):
                pkg = devices.incompatible_pkg(jobio.job_log(log_from)) if rc not in (0, 124, 255) and replace else None
                if not pkg:
                    break
                gone, note = devices.replace_uninstall(serial, pkg, (emu.state_of_serial(serial) or {}).get("avd", serial))
                jobio.say(note + ("; testing again" if gone else "; not testing again"))
                if not gone:
                    break
                log_from = jobio.log_pos()
                rc = gradle_run(proj, gargs, serial, env)
            if serial and rc not in (0, 124, 255) and not replace and (
                    pkg := devices.incompatible_pkg(jobio.job_log(log_from))):
                jobio.say(f"hint: {pkg} on the AVD is signed with another key: add install=replace to uninstall it for "
                          f"this session and test once more")
        verdict = "pass" if rc == 0 else ("aborted" if rc in (124, 255) else "fail")
    except KeyboardInterrupt:
        verdict, rc = "aborted", 130
    loadw.end()
    watch.set_phase("report")                              # nothing said about quiet from here on
    if serial:
        devices.device_logs_save(serial)
    if verdict != "pass":
        text = jobio.job_log(log_from)                     # after an SDK install: the second build's output only
        shown, errs = build_errors(text)
        if errs:
            jobio.out_write("errors.txt", "\n".join(errs) + "\n")
            jobio.say(f"errors ({len(errs)} lines, all in _out/{jobio.JOB_ID}/errors.txt):")
            jobio.say("\n".join(shown))
        lacks = [p for p in sdk.sdk_missing(text) if sdk.sdk_pkg_state(p) != "ok"]
        if lacks:
            unfinished = [p for p in lacks if sdk.sdk_pkg_state(p) != "missing"]
            jobio.say(f"missing on {settings.HOST}: the build needs {' '.join(lacks)}, which {settings.HOST}'s SDK does not have"
                + (f" ({' '.join(unfinished)}: an install there was never finished)" if unfinished else "")
                + f". The box's SDK is read-only, so a build cannot add it. "
                + ("lsk-client.sh sdk install <package> asks " + settings.HOST + " to install it"
                   if all(sdk.SDK_PKG.match(p) for p in lacks) else "")
                + (f" (LSK_SDK_AUTO_INSTALL is off on {settings.HOST}, so builds do not install it themselves)"
                   if settings.CONF["LSK_SDK_AUTO_INSTALL"] != "on" else "")
                + f"; or {settings.HOST}'s user installs it in Android Studio's SDK Manager.")
        if TOOLCHAIN.search(text):
            jobio.say(f"hint: the build wants a JDK the box does not have. The box sees: {jdk.jdks_text()}. "
                f"Only the SERVER's user can add one for every CLIENT (server/install.sh offers JDK 17 and 21). "
                f"The box can download one itself when the project says where from: the Foojay toolchain "
                f"resolver plugin (settings.gradle) for a toolchain, the toolchainUrl lines updateDaemonJvm "
                f"writes for the daemon JVM; it is then kept in your box's Gradle home")
            have = {v for v, _ in jdk.jdks()}
            asked = {int(x) for x in re.findall(r"languageVersion=([0-9]{1,2})\b", text)}
            for v in sorted(v for v in asked - have if 8 <= v <= 30):
                new = avds.request_setup(f"jdk {v}", "a CLIENT's build asked for it (Gradle toolchain or daemon JVM)")
                jobio.say(f"missing: jdk {v}, {'written down' if new else 'already written down'} for {settings.HOST}'s user in "
                    f"{avds.REQUESTS} (server/install.sh setup installs it after a y)")
    arts = collect(proj, t0)
    # L-16: the tests of test tasks Gradle did not run now are counted apart (-q hides the task lines)
    old_n, old_f, old_tasks, old_files = not_run_tests(proj, jobio.job_log(log_from))
    tests, fails, failed = test_summary(proj, t0, skip=old_files)
    if settings.PEER in locks.building_peers() and any(a.startswith(f"_out/{jobio.JOB_ID}/_tmp/") for a, _, _ in arts):
        jobio.say("note: another job of yours is building; the box's /tmp is shared, so _tmp/ results may hold its files")
    for a, hexd, size in arts:
        jobio.say(f"artifact: {a} ({jobio.mb(size)}) sha256={hexd}")
    hexes = [hexd for _, hexd, _ in arts]
    if kind == "test":
        earlier, more = earlier_apks(proj, t0)
        for where, hexd, size in earlier:
            jobio.say(f"apk from an earlier job (not rebuilt now): {where} ({jobio.mb(size)}) sha256={hexd}")
        if more:
            jobio.say(f"apk from an earlier job (not rebuilt now): {more} more not listed")
        hexes += [hexd for _, hexd, _ in earlier]
    if tests or old_tasks:
        jobio.say(f"tests: {tests} run, {fails} failed" + (": " + ", ".join(failed) if failed else "")
                  + (f"; {old_n} more in {old_tasks} test task{'s' if old_tasks != 1 else ''} Gradle did not run now "
                     f"(up to date or from the build cache; "
                     + (f"{old_f} of them failed when they last ran)" if old_f else "they passed when they last ran)")
                     if old_tasks else ""))
    if load := loadw.figures():
        jobio.say(f"load: {load}")
    if jobio.HASHED["files"]:
        jobio.say(jobio.hashes_line())
    jobio.job_end(verdict, f"exit={rc} {time.time() - t0:.0f}s"
                  + (f" tests={tests} failed={fails}" if tests or old_tasks else "")
                  + (f" uptodate={old_n}" if old_tasks else "") + jobio.sha_field(hexes))
    return rc

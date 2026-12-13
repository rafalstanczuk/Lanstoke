# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""Gradle jobs: allowed flags and env words, workers, the build in the box, collecting outputs."""
import contextlib
import os
import re
import shutil
import time
from pathlib import Path

from . import settings, avds, box, devices, emu, jdk, jobio, locks, sdk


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
    """--max-workers for a build that names none: the CPUs the load leaves free now, 1..LNA_GRADLE_WORKERS."""
    cpus, la, cap = os.cpu_count() or 1, os.getloadavg()[0], int(settings.CONF["LNA_GRADLE_WORKERS"])
    return max(1, min(cap, int(cpus - la))), f"{cpus} CPUs, load {la:.1f}, at most LNA_GRADLE_WORKERS={cap}"


# env=<NAME>=<value> words: environment variables for the build and its JVM tests (L-10). Never the
# box's own settings (every name box_env_vars sets, and the proxy's), JVM options, the loader, adb or lna's own.
ENV_WORD = re.compile(r"^env=([A-Z][A-Z0-9_]{0,63})=([A-Za-z0-9._,:/#@+=*$-]{0,200})$")
ENV_DENY = {"JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "_JAVA_OPTIONS", "JAVA_OPTS", "CLASSPATH", "SHELL", "USER"}
ENV_DENY_PREFIX = ("LD_", "GRADLE_", "ANDROID_", "ADB_", "JAVA_", "JDK_", "LNA_")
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
            raise jobio.Refuse(f"env {name} not allowed: the box sets it, or it changes the JVM, the loader, adb or lna")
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
TMP_DEPTH = 4                                  # /tmp/lna-box-<peer>/<root>/<module>/<sub-module>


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


def collect(proj, t0):
    """Copy this job's fresh build outputs into _out/<id>/ and list the packages."""
    dest = settings.OUT / jobio.JOB_ID
    found = []
    for build, name in build_dirs(proj):
        for sub in ("outputs/apk", "outputs/bundle", "outputs/aar", "outputs/androidTest-results",
                    "outputs/connected_android_test_additional_output", "reports", "test-results"):
            src = build / sub
            if not src.is_dir() or src.is_symlink():
                continue
            for f in src.rglob("*"):
                if f.is_file() and not f.is_symlink() and f.stat().st_mtime >= t0 - 1:
                    rel = name / f.relative_to(build)
                    (dest / rel).parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(f, dest / rel)
                    if f.suffix in (".apk", ".aab", ".aar"):
                        found.append(str(Path("_out") / jobio.JOB_ID / rel))
    return found


def test_summary(proj, t0):
    tests = fails = 0
    failed = []
    xmls = [x for b, _ in build_dirs(proj) for sub in ("test-results", "outputs") if (b / sub).is_dir()
            for x in (b / sub).rglob("TEST-*.xml")]
    for x in xmls:
        if x.is_symlink() or x.stat().st_mtime < t0 - 1:
            continue
        txt = x.read_text(errors="replace")[:500000]
        m = re.search(r"<testsuite\b[^>]*>", txt)
        if m:
            g = lambda k: int((re.search(rf'\b{k}="(\d+)"', m.group(0)) or [0, 0])[1])
            tests += g("tests")
            fails += g("failures") + g("errors")
        for tc in re.finditer(r'<testcase name="([^"]+)" classname="([^"]+)"[^>]*>\s*<(failure|error)', txt):
            failed.append(f"{tc.group(2)}#{tc.group(1)}")
    return tests, fails, failed[:20]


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
    try:
        text = (proj / "gradle.properties").read_text(errors="replace")
    except OSError:
        return None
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
               else ", and lna cannot tell its Java version from that path")
            + f". {settings.HOST}'s JDKs: {jdk.jdks_text()}. Comment out that line in your copy (Gradle then runs on "
            f"{settings.HOST}'s JDK), or name a JDK version in the path")
    jobio.say(f"java home: the project pins org.gradle.java.home={pin}, which {settings.HOST} does not have; this build "
              f"uses {settings.HOST}'s JDK {v} at {use} (-Dorg.gradle.java.home; your files are unchanged)")
    return [f"-Dorg.gradle.java.home={use}"]


@contextlib.contextmanager
def test_bridge(serial, adb_target):
    """A test job's way from its box to its AVD, checked against the box that runs it (box_start may keep a box
    on this host's network while another build of this CLIENT runs in it): an AVD of its own network through
    the bridge, from a box of its own network only; an AVD on this host's network from a box on it."""
    if not serial or settings.CONF["LNA_SANDBOX"] != "1":
        yield
        return
    box.box_start()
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


def do_gradle(proj_name, args, serial=None, kind="gradle"):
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
                               f"before LNA_NETWORK={settings.CONF['LNA_NETWORK']} took effect on {settings.HOST}), which a "
                               f"build here cannot reach: avd stop {avd}, then send the test again")
        adb_target = d["adb"] if own_avd else None
    jobio.job_start(kind, [kind, proj_name, *args])
    jobio.say(f"ACK {jobio.JOB_ID} started gradle {' '.join(gargs)} in {proj_name}" + (f" on {serial}" if serial else ""))
    if env:
        jobio.say(f"env: {' '.join(sorted(env))}")
    gargs += java_home_arg(proj)
    t0 = time.time()
    verdict, rc, log_from = "fail", 1, 0
    if serial:
        devices.device_logs_start(serial)
    try:
        end = time.time() + int(settings.CONF["LNA_QUEUE_MIN"]) * 60
        # never two jobs in one project; then one of the host's Gradle slots, within the same wait
        with locks.Lock(f"proj@{settings.PEER}@{proj_name}", wait_s=int(settings.CONF["LNA_QUEUE_MIN"]) * 60), \
                (locks.Lock(f"adb@{settings.PEER}", wait_s=max(0, int(end - time.time()))) if adb_target   # one box port 5037
                 else contextlib.nullcontext()), \
                locks.GradleSlot(wait_s=max(0, int(end - time.time()))), \
                test_bridge(serial, adb_target):
            # local use: hold who gradle; lna's own other builds are told apart by their workspace dir
            locks.wait_local("gradle", int(settings.CONF["LNA_QUEUE_MIN"]) * 60)
            if not any(WORKERS.match(a) for a in gargs):            # sized now, after any wait
                n, why = job_workers()
                gargs.append(f"--max-workers={n}")
                jobio.say(f"workers: {n} ({why})")
            (proj / "gradlew").chmod(0o755)
            rc = box.box_run([str(proj / "gradlew"), "--console=plain", *gargs], proj, box.box_env(serial, env),
                         int(settings.CONF["LNA_GRADLE_MAX_MIN"]) * 60)
            if rc not in (0, 124, 255) and sdk.sdk_auto_install():
                jobio.say(f"building again, now that {settings.HOST}'s SDK has what the build asked for")
                jobio.LOGF.flush()
                log_from = (settings.LOGS / f"{jobio.JOB_ID}.log").stat().st_size
                rc = box.box_run([str(proj / "gradlew"), "--console=plain", *gargs], proj, box.box_env(serial, env),
                             int(settings.CONF["LNA_GRADLE_MAX_MIN"]) * 60)
        verdict = "pass" if rc == 0 else ("aborted" if rc in (124, 255) else "fail")
    except KeyboardInterrupt:
        verdict, rc = "aborted", 130
    if serial:
        devices.device_logs_save(serial)
    if verdict != "pass":
        text = jobio.job_log(log_from)                     # after an SDK install: the second build's output only
        shown, errs = build_errors(text)
        if errs:
            (settings.OUT / jobio.JOB_ID / "errors.txt").write_text("\n".join(errs) + "\n")
            jobio.say(f"errors ({len(errs)} lines, all in _out/{jobio.JOB_ID}/errors.txt):")
            jobio.say("\n".join(shown))
        lacks = [p for p in sdk.sdk_missing(text) if sdk.sdk_pkg_state(p) != "ok"]
        if lacks:
            unfinished = [p for p in lacks if sdk.sdk_pkg_state(p) != "missing"]
            jobio.say(f"missing on {settings.HOST}: the build needs {' '.join(lacks)}, which {settings.HOST}'s SDK does not have"
                + (f" ({' '.join(unfinished)}: an install there was never finished)" if unfinished else "")
                + f". The box's SDK is read-only, so a build cannot add it. "
                + ("lna-client.sh sdk install <package> asks " + settings.HOST + " to install it"
                   if all(sdk.SDK_PKG.match(p) for p in lacks) else "")
                + (f" (LNA_SDK_AUTO_INSTALL is off on {settings.HOST}, so builds do not install it themselves)"
                   if settings.CONF["LNA_SDK_AUTO_INSTALL"] != "on" else "")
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
    tests, fails, failed = test_summary(proj, t0)
    if settings.PEER in locks.building_peers() and any(str(a).startswith(f"_out/{jobio.JOB_ID}/_tmp/") for a in arts):
        jobio.say("note: another job of yours is building; the box's /tmp is shared, so _tmp/ results may hold its files")
    for a in arts:
        jobio.say(f"artifact: {a}")
    if tests:
        jobio.say(f"tests: {tests} run, {fails} failed" + (": " + ", ".join(failed) if failed else ""))
    jobio.job_end(verdict, f"exit={rc} {time.time() - t0:.0f}s" + (f" tests={tests} failed={fails}" if tests else ""))
    return rc

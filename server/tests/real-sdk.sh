#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# Real-tools test of lsk-job, run on the SERVER (or any machine with the Android SDK): the real SDK,
# AVDs, adb, bubblewrap box and Gradle, in a temporary LSK_HOME (peer "realtest"), no SSH and no server.
# The smoke test (smoke-fake-sdk.sh) proves the argument handling; this proves the tools answer as Lanstoke
# expects. Run it when no CLIENT is using this host: it starts its own AVD and box.
#
#   server/tests/real-sdk.sh                       status, avd list, sdk lines only
#   LSK_REAL_AVD=<avd>                             + avd start/stop, gpu refusal, logcat-size, clear-outputs,
#                                                    screenshot; the AVD's disk images and snapshots are checked
#                                                    unchanged (the emulator rewrites its launch files anyway)
#   LSK_REAL_WRAPPER=<a project dir>               + a JVM-only Gradle project in the box, built with that
#                                                    project's gradlew and gradle/wrapper/gradle-wrapper.jar
#                                                    (Gradle 8.8+): env= words, a bare -P, --rerun, daemon
#                                                    JVM criteria 17, collected test XML
#   LSK_REAL_APP_APK, LSK_REAL_TEST_APK, LSK_REAL_RUNNER=<test-pkg>/<runner>, LSK_REAL_CLASS=<a test class>
#                                                  + install, instrument; with LSK_REAL_ORCH_APK and
#                                                    LSK_REAL_SERVICES_APK also install queryable and
#                                                    orchestrate (all, class=, a missing class fails)
#   LSK_REAL_TWO=1 (with LSK_REAL_WRAPPER)         + two builds of two projects at once with LSK_MAX_GRADLE=2:
#                                                    Lanstoke tells its own running build from local use (G-4)
#   LSK_REAL_WIPE_AVD=<a throwaway AVD>            + avd wipe on it, which ERASES that AVD's data for good (never
#                                                    an AVD you need; not LSK_REAL_AVD): its data images reset,
#                                                    snapshots gone, then avd start boots it and avd stop
#   LSK_REAL_UNINSTALL_AVD=<a throwaway AVD>      + avd uninstall of LSK_REAL_UNINSTALL_PKG from it, for good: an
#   LSK_REAL_UNINSTALL_PKG=<package>                 app you installed in that AVD yourself (Android Studio);
#                                                    then a read-only boot shows it gone
#   LSK_REAL_CREATE_IMAGE=system-images/android-N/<tag>/<abi>
#                                                  + avd create of a throwaway AVD lskreal_create from that image
#                                                    (downloaded if missing) in the AVD folder, its settings,
#                                                    a boot, avd delete; LSK_REAL_CREATE_DEVICE (pixel_4)
#   LSK_REAL_GRADLE_VERSION (8.11.1)               the Gradle the JVM project's wrapper downloads
#   LSK_REAL_HOLD=off                              skip the local-use check (hold who): only when you hold
#                                                    the AVD yourself
#   LSK_REAL_NETWORK=own|shared (own)              LSK_NETWORK for the run. own: the AVD in a network of its own
#                                                    (its own adb server, this host's does not list it; lsk-netd's
#                                                    log), the box's Gradle downloads through the filter; with
#                                                    LSK_REAL_AVD and LSK_REAL_WRAPPER: adb devices run by Gradle in
#                                                    the box lists only the test's AVD, and nothing in a gradle job
# Settings (ANDROID_HOME, ANDROID_AVD_HOME) come from the environment, then <repo>/lsk.local.conf.
# Exit 0 when every check passed. Leaves nothing: the AVD and the box are stopped, the temp home removed.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JOB="$HERE/lsk-job"
conf_get() { [[ -f "$HERE/../lsk.local.conf" ]] && sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//Ip" "$HERE/../lsk.local.conf" | tail -1; }   # any case, the last line
SDK="${ANDROID_HOME:-$(conf_get ANDROID_HOME)}"; SDK="${SDK/#\~\//$HOME/}"
AVDHOME="${ANDROID_AVD_HOME:-$(conf_get ANDROID_AVD_HOME)}"; AVDHOME="${AVDHOME/#\~\//$HOME/}"
[[ -x "$SDK/platform-tools/adb" ]] || { echo "no Android SDK (ANDROID_HOME or lsk.local.conf): $SDK"; exit 2; }
T="$(mktemp -d "${TMPDIR:-/tmp}/lsk-real.XXXXXX")"; chmod 700 "$T"
{ echo "ANDROID_HOME=$SDK"; [[ -n "$AVDHOME" ]] && echo "ANDROID_AVD_HOME=$AVDHOME"; echo "LSK_HOME=$T/home"
  echo "LSK_QUEUE_MIN=0"; hold="${LSK_REAL_HOLD:-}"; [[ "${hold,,}" == off ]] && echo "LSK_HOLD=off"
  echo "LSK_NETWORK=${LSK_REAL_NETWORK:-own}"; } > "$T/local.conf"
OWN=0; [[ "${LSK_REAL_NETWORK:-own}" == own ]] && OWN=1
WS="$T/home/ws/realtest"; mkdir -p "$WS/_in"
J() { env LSK_CONF="$T/local.conf" LSK_HOME="$T/home" LSK_PEER=realtest LSK_WHO=realtest python3 -I "$JOB" "$@"; }
fails=0; n=0
pass() { echo "PASS $1"; }
bad()  { echo "FAIL $1"; fails=$((fails + 1)); }
chk() {  # chk <name> <want exit> <pattern or ''> <job words...>: the output is in $T/out-<n>.txt
  local name=$1 want=$2 pat=$3; shift 3; n=$((n + 1))
  local t0=$SECONDS rc; J "$@" > "$T/out-$n.txt" 2>&1; rc=$?
  if [[ $rc == "$want" ]] && { [[ -z "$pat" ]] || grep -qE -- "$pat" "$T/out-$n.txt"; }; then pass "$name ($((SECONDS - t0)) s)"
  else bad "$name (exit $rc, want $want): $(grep -E 'RESULT|REFUSE|FAIL|rror' "$T/out-$n.txt" | tail -n 3 | tr '\n' '|')"; fi
}
has() { if grep -qE -- "$2" "$T/out-$n.txt"; then pass "$1"; else bad "$1: no /$2/ in the output"; fi; }
cleanup() {
  [[ -n "${LSK_REAL_AVD:-}" ]] && J avd stop "$LSK_REAL_AVD" >/dev/null 2>&1
  [[ -n "${LSK_REAL_WIPE_AVD:-}" ]] && J avd stop "$LSK_REAL_WIPE_AVD" >/dev/null 2>&1
  if [[ -n "${LSK_REAL_CREATE_IMAGE:-}" ]]; then J avd stop lskreal_create >/dev/null 2>&1; J avd delete lskreal_create >/dev/null 2>&1; fi
  J box stop >/dev/null 2>&1
  rm -rf "$T" "/tmp/lsk-box-realtest"
}
trap cleanup EXIT

# ---- always: what this host offers
chk "status"                                  0 "^capacity: cpus [0-9]+" status
has "status: the JDKs the box sees"           "^jdks the box sees"
has "status: sdk line with ndk and cmake"     "^sdk: platforms: .*ndk: .*cmake: "
has "status: the emulator version"            "^emulator: [0-9]"
chk "avd list"                                0 "^emulator [0-9]" avd list

# ---- an AVD
if [[ -n "${LSK_REAL_AVD:-}" ]]; then
  A="$LSK_REAL_AVD"
  AVDDIR="$(sed -n 's/^path=//p' "${AVDHOME:-$HOME/.android/avd}/$A.ini" 2>/dev/null)"
  touch "$T/stamp"; sleep 1
  chk "avd start $A"                          0 "booted as emulator-[0-9]+" avd start "$A"
  # ok or ok (not validated): both resolved a public name; which one an AVD gives is for this run to show
  has "avd start $A: the guest has a network (L-28)" \
    "booted as emulator-[0-9]+ in [0-9]+s(, [^;]*(; going on)?)?; network=ok( \(not validated\))?( modem=|;|\$)"
  chk "avd start with another gpu: refused"   2 "runs with gpu=swiftshader_indirect" avd start "$A" gpu=swiftshader
  chk "avd list: running with its gpu"        0 "$A +running .*gpu=swiftshader_indirect" avd list
  chk "logcat-size 1M"                        0 "RESULT device logcat-size pass" device "$A" logcat-size 1M
  chk "clear-outputs"                         0 "RESULT device clear-outputs pass" device "$A" clear-outputs
  chk "screenshot"                            0 "RESULT [0-9]+-[0-9]+-screenshot-[0-9]+ pass" device "$A" screenshot
  if [[ $OWN == 1 ]]; then
    S="$(sed -n 's/.*"serial": "\([^"]*\)".*/\1/p' "$T/home/emus/$A.json")"
    chk "status: the AVD runs in a network of its own" 0 "^emulator: $A .*network=own" status
    if [[ -n "$S" ]] && ! "$SDK/platform-tools/adb" devices 2>/dev/null | grep -q "^$S"; then pass "this host's adb server does not list $S"
    else bad "this host's adb server lists ${S:-the AVD}, or no serial"; fi
    grep -q "network up: .*(public addresses only)" "$T/home/logs/net-avd-$A.log" 2>/dev/null \
      && pass "lsk-netd's log: the AVD's network is up" || bad "no 'network up' in net-avd-$A.log"
  fi
  if [[ -n "${LSK_REAL_APP_APK:-}" && -n "${LSK_REAL_TEST_APK:-}" && -n "${LSK_REAL_RUNNER:-}" ]]; then
    cp "$LSK_REAL_APP_APK" "$WS/_in/app.apk"; cp "$LSK_REAL_TEST_APK" "$WS/_in/test.apk"
    chk "install app"                         0 "RESULT device install pass" device "$A" install _in/app.apk
    chk "install test"                        0 "RESULT device install pass" device "$A" install _in/test.apk
    chk "instrument"                          0 "RESULT [0-9-]+-instrument-[0-9]+ pass" device "$A" instrument "$LSK_REAL_RUNNER"
    if [[ -n "${LSK_REAL_ORCH_APK:-}" && -n "${LSK_REAL_SERVICES_APK:-}" ]]; then
      cp "$LSK_REAL_ORCH_APK" "$WS/_in/orch.apk"; cp "$LSK_REAL_SERVICES_APK" "$WS/_in/services.apk"
      chk "install the Orchestrator, queryable"   0 "RESULT device install pass" device "$A" install _in/orch.apk queryable
      chk "install test services, queryable"      0 "RESULT device install pass" device "$A" install _in/services.apk queryable
      chk "orchestrate: all"                       0 "RESULT [0-9-]+-orchestrate-[0-9]+ pass" device "$A" orchestrate "$LSK_REAL_RUNNER"
      if [[ -n "${LSK_REAL_CLASS:-}" ]]; then
        chk "orchestrate: class="                  0 "RESULT [0-9-]+-orchestrate-[0-9]+ pass" device "$A" orchestrate "$LSK_REAL_RUNNER" "class=$LSK_REAL_CLASS"
      fi
      chk "orchestrate: a missing class fails"    1 "RESULT [0-9-]+-orchestrate-[0-9]+ fail" device "$A" orchestrate "$LSK_REAL_RUNNER" class=lsk.real.NoSuchTest
    fi
  fi
  chk "avd stop"                              0 "^stopped $A" avd stop "$A"
  if [[ $OWN == 1 ]]; then
    sleep 2
    if [[ ! -e "$T/home/emus/$A.d" ]] && ! pgrep -f "$T/home/emus/$A.d" >/dev/null \
       && grep -q "network down" "$T/home/logs/net-avd-$A.log" 2>/dev/null
    then pass "avd stop: the AVD's namespace, its adb server and lsk-netd are gone"
    else bad "avd stop left: $(pgrep -af "$T/home/emus/$A.d" | cut -c1-120 | head -3 | tr '\n' '|')"; fi
  fi
  changed="$(find "$AVDDIR" -newer "$T/stamp" \( -name '*.img' -o -name '*.qcow2' -o -path '*/snapshots/*' \) 2>/dev/null | head -5)"
  if [[ -z "$changed" ]]; then pass "the AVD's disk images and snapshots are unchanged"
  else bad "AVD images or snapshots changed: $(tr '\n' ' ' <<<"$changed")"; fi
fi

# ---- avd wipe, on a throwaway AVD only
if [[ -n "${LSK_REAL_WIPE_AVD:-}" ]]; then
  W="$LSK_REAL_WIPE_AVD"
  if [[ "$W" == "${LSK_REAL_AVD:-}" ]]; then bad "LSK_REAL_WIPE_AVD must not be LSK_REAL_AVD"; else
    WDIR="$(sed -n 's/^path=//p' "${AVDHOME:-$HOME/.android/avd}/$W.ini" 2>/dev/null)"
    chk "avd wipe: not listed in LSK_WIPE_AVDS: refused" 2 "may not be changed by avd wipe from a CLIENT" avd wipe "$W"
    echo "LSK_WIPE_AVDS=$W" >> "$T/local.conf"
    chk "avd list: wipe allowed"                0 "^$W .*wipe allowed" avd list
    touch "$T/wstamp"; sleep 1
    chk "avd wipe $W"                           0 "^wiped avd $W: .*it booted as emulator-[0-9]+ and accepted" avd wipe "$W"
    reset="$(find "$WDIR" -maxdepth 1 -newer "$T/wstamp" -name 'userdata-qemu.img*' | head -1)"
    [[ -n "$reset" ]] && pass "avd wipe: the data image was reset" || bad "avd wipe: userdata-qemu.img* unchanged"
    [[ ! -e "$WDIR/snapshots" ]] && pass "avd wipe: no snapshots left" || bad "avd wipe: $WDIR/snapshots still there"
    grep -q " realtest realtest $W wipe " "$T/home/logs/avd-changes.log" 2>/dev/null && pass "avd wipe: logged" || bad "avd wipe: not in avd-changes.log"
    chk "avd start after the wipe"              0 "booted as emulator-[0-9]+" avd start "$W"
    chk "avd stop after the wipe"               0 "^stopped $W" avd stop "$W"
  fi
fi

# ---- avd uninstall, on a throwaway AVD only
if [[ -n "${LSK_REAL_UNINSTALL_AVD:-}" && -n "${LSK_REAL_UNINSTALL_PKG:-}" ]]; then
  U="$LSK_REAL_UNINSTALL_AVD"; UP="$LSK_REAL_UNINSTALL_PKG"
  if [[ "$U" == "${LSK_REAL_AVD:-}" ]]; then bad "LSK_REAL_UNINSTALL_AVD must not be LSK_REAL_AVD"; else
    chk "avd uninstall: not listed in LSK_UNINSTALL_AVDS: refused" 2 "may not be changed by avd uninstall from a CLIENT" avd uninstall "$U" "$UP"
    echo "LSK_UNINSTALL_AVDS=$U" >> "$T/local.conf"
    chk "avd list: uninstall allowed"           0 "^$U .*uninstall allowed" avd list
    chk "avd uninstall: a package not there: refused" 2 "is not installed on avd $U; its apps are unchanged" avd uninstall "$U" com.example.lsk.nosuchapp
    chk "avd uninstall $U $UP"                  0 "^uninstalled $UP from avd $U for good" avd uninstall "$U" "$UP"
    grep -q " realtest realtest $U uninstall $UP " "$T/home/logs/avd-changes.log" 2>/dev/null && pass "avd uninstall: logged" || bad "avd uninstall: not in avd-changes.log"
    chk "avd start after the uninstall"         0 "booted as emulator-[0-9]+" avd start "$U"
    J device "$U" shell pm path "$UP" > "$T/upath.txt" 2>&1
    if grep -q "package:" "$T/upath.txt"; then bad "the app is still there in a read-only boot"
    else pass "the app is gone in a read-only boot"; fi
    chk "avd stop after the uninstall"          0 "^stopped $U" avd stop "$U"
  fi
fi

# ---- avd create / delete: a throwaway AVD, with the SDK's own tools
if [[ -n "${LSK_REAL_CREATE_IMAGE:-}" ]]; then
  CI="$LSK_REAL_CREATE_IMAGE"; CD="${LSK_REAL_CREATE_DEVICE:-pixel_4}"
  chk "avd images: device profiles and images"  0 "^device profiles \(device=\): .*$CD" avd images
  printf 'LSK_AVD_CREATE=off\n' >> "$T/local.conf"
  chk "avd create while off: written down"   2 "has turned avd create off" avd create lskreal_create "$CI" device="$CD"
  grep -q "^avd create lskreal_create $CI device=$CD  # " "$T/home/setup-requests.txt" && pass "avd create: the order is in setup-requests.txt" \
    || bad "avd create: no order in setup-requests.txt"
  printf 'LSK_AVD_CREATE=on\nLSK_AVD_MIN_FREE_GB=5\n' >> "$T/local.conf"     # on is the default
  chk "avd create lskreal_create"            0 "^created avd lskreal_create on .*device=$CD ram=2048 data=4096M.* keyboard=yes" \
    avd create lskreal_create "$CI" device="$CD" ram=2048 data=4096 keyboard=yes
  chk "avd list: the new AVD, made by this CLIENT" 0 "^lskreal_create  stopped  image .*  device=$CD .*made by realtest" avd list
  chk "avd create: the same again: reuse"    2 "already has $CI, device $CD and these settings: use it" \
    avd create lskreal_create2 "$CI" device="$CD" ram=2048 data=4096 keyboard=yes
  chk "avd start lskreal_create (a first boot)" 0 "booted as emulator-[0-9]+" avd start lskreal_create
  chk "avd stop lskreal_create"              0 "^stopped lskreal_create" avd stop lskreal_create
  chk "avd delete lskreal_create"            0 "^deleted avd lskreal_create" avd delete lskreal_create
  [[ ! -e "${AVDHOME:-$HOME/.android/avd}/lskreal_create.ini" ]] && pass "avd delete: its .ini is gone" || bad "avd delete: .ini left"
fi

# ---- Gradle in the box
if [[ -n "${LSK_REAL_WRAPPER:-}" ]]; then
  P="$WS/EnvProj"; mkdir -p "$P/gradle/wrapper" "$P/src/test/java/t"
  cp "$LSK_REAL_WRAPPER/gradlew" "$P/gradlew"; cp "$LSK_REAL_WRAPPER/gradle/wrapper/gradle-wrapper.jar" "$P/gradle/wrapper/"
  printf 'distributionUrl=https\\://services.gradle.org/distributions/gradle-%s-bin.zip\n' "${LSK_REAL_GRADLE_VERSION:-8.11.1}" \
    > "$P/gradle/wrapper/gradle-wrapper.properties"
  echo "toolchainVersion=17" > "$P/gradle/gradle-daemon-jvm.properties"
  echo "rootProject.name = 'envproj'" > "$P/settings.gradle"
  cat > "$P/build.gradle" <<'EOF'
plugins { id 'java' }
java { toolchain { languageVersion = JavaLanguageVersion.of(17) } }
repositories { mavenCentral() }
dependencies { testImplementation 'junit:junit:4.13.2' }
println "DAEMON JVM ${System.getProperty('java.version')}"
if (providers.gradleProperty('bareSwitch').isPresent()) println "BARE SWITCH ON value='${providers.gradleProperty('bareSwitch').get()}'"
tasks.register('adbProbe') {       // adb devices as a build in the box sees it
    doLast {
        def adb = new File(System.getenv('ANDROID_HOME'), 'platform-tools/adb').path
        def p = new ProcessBuilder(adb, 'devices').redirectErrorStream(true).start()
        def out = p.inputStream.text; p.waitFor()
        out.readLines().each { println "ADBPROBE $it" }
    }
}
tasks.named('test') {
    systemProperty 'want.fixture', providers.gradleProperty('want').getOrElse('unset')
    systemProperty 'sleep.ms', providers.gradleProperty('sleepMs').getOrElse('0')
    testLogging { events 'passed', 'failed'; exceptionFormat 'full'; showStandardStreams = true }
}
EOF
  cat > "$P/src/test/java/t/EnvTest.java" <<'EOF'
package t;
import static org.junit.Assert.assertEquals;
import org.junit.Test;
public class EnvTest {
    @Test public void envReachesTheTestJvm() throws InterruptedException {
        Thread.sleep(Long.parseLong(System.getProperty("sleep.ms", "0")));
        System.out.println("TEST JVM " + System.getProperty("java.version") + " FIXTURE_VALUE=" + System.getenv("FIXTURE_VALUE"));
        assertEquals(System.getProperty("want.fixture"), System.getenv("FIXTURE_VALUE"));
    }
}
EOF
  chk "build 1: env=FIXTURE_VALUE=alpha, a bare -P"   0 "RESULT .* pass" gradle EnvProj :test env=FIXTURE_VALUE=alpha -Pwant=alpha -PbareSwitch
  has "a bare -P reaches the build, present and empty" "BARE SWITCH ON value=''"
  has "the daemon runs on JDK 17 (daemon JVM criteria)" "DAEMON JVM 17"
  has "the test JVM sees env alpha"                    "FIXTURE_VALUE=alpha"
  has "a workers line"                                 "^workers: [0-9]+"
  id="$(awk '/^ACK /{print $2; exit}' "$T/out-$n.txt")"
  if find "$WS/_out/$id" -name 'TEST-*.xml' 2>/dev/null | grep -q .; then pass "the test XML is collected"
  else bad "no TEST-*.xml in _out/$id"; fi
  chk "build 2: env=FIXTURE_VALUE=beta, warm daemon"   0 "RESULT .* pass" gradle EnvProj :test env=FIXTURE_VALUE=beta -Pwant=beta
  has "the test JVM sees env beta"                     "FIXTURE_VALUE=beta"
  chk "build 3a: no env, no --rerun: the test is up to date" 0 "RESULT .* pass" gradle EnvProj :test -Pwant=beta
  has "the test task did not run"                      "Task :test UP-TO-DATE"
  chk "build 3: no env, --rerun: the test fails"       1 "RESULT .* fail" gradle EnvProj :test --rerun -Pwant=beta
  has "no env value left in the warm daemon"           "FIXTURE_VALUE=null"
  if [[ $OWN == 1 ]]; then
    grep -q "OK CONNECT services.gradle.org:443" "$T/home/logs/net-box-realtest.log" 2>/dev/null \
      && pass "the box's Gradle download went through Lanstoke's filter" \
      || bad "no 'OK CONNECT services.gradle.org:443' in net-box-realtest.log (a warm Gradle home downloads nothing)"
    chk "gradle job: adb devices in the box"           0 "RESULT .* pass" gradle EnvProj :adbProbe
    if ! grep -q "^ADBPROBE emulator-" "$T/out-$n.txt"; then pass "a gradle job's box sees no device (no adb server of this host)"
    else bad "a gradle job's box sees: $(grep '^ADBPROBE' "$T/out-$n.txt" | tr '\n' '|')"; fi
    if [[ -n "${LSK_REAL_AVD:-}" ]]; then
      chk "test job: adb devices in the box, through the bridge" 0 "RESULT .* pass" test EnvProj "$LSK_REAL_AVD" :adbProbe
      devs="$(grep -c '^ADBPROBE emulator-[0-9]*.device' "$T/out-$n.txt")"
      S="$(grep -o 'booted as emulator-[0-9]*\|already running as emulator-[0-9]*' "$T/out-$n.txt" | grep -o 'emulator-[0-9]*' | head -1)"
      if [[ "$devs" == 1 ]] && grep -q "^ADBPROBE $S.device" "$T/out-$n.txt"; then pass "a test's box sees its own AVD alone ($S)"
      else bad "a test's box sees: $(grep '^ADBPROBE' "$T/out-$n.txt" | tr '\n' '|')"; fi
      chk "avd stop after the test"                    0 "^stopped $LSK_REAL_AVD" avd stop "$LSK_REAL_AVD"
    fi
  fi
  if [[ "${LSK_REAL_TWO:-}" == 1 ]]; then
    cp -r "$P" "$WS/EnvProj2"; rm -rf "$WS/EnvProj2/build" "$WS/EnvProj2/.gradle"
    echo "LSK_MAX_GRADLE=2" >> "$T/local.conf"; echo "LSK_GRADLE_MIN_MB=1000" >> "$T/local.conf"
    { J gradle EnvProj :test --rerun env=FIXTURE_VALUE=one -Pwant=one -PsleepMs=20000 > "$T/two-a.txt" 2>&1
      echo $? > "$T/two-a.rc"; date +%s%N > "$T/two-a.end"; } &
    for _ in $(seq 150); do grep -q '^workers:' "$T/two-a.txt" 2>/dev/null && break; sleep 0.2; done
    sleep 3                                          # the first build's Gradle chain is up
    J gradle EnvProj2 :test env=FIXTURE_VALUE=two -Pwant=two > "$T/two-b.txt" 2>&1; rb=$?; date +%s%N > "$T/two-b.end"
    wait; ra="$(cat "$T/two-a.rc")"
    if [[ $ra == 0 && $rb == 0 && "$(cat "$T/two-b.end")" -lt "$(cat "$T/two-a.end")" ]] \
       && ! grep -q 'local use' "$T/two-a.txt" "$T/two-b.txt"
    then pass "two builds at once (LSK_MAX_GRADLE=2): both pass, the second during the first, neither taken for local use"
    else bad "two builds at once (exit $ra/$rb): $(grep -hE 'RESULT|REFUSE|QUEUED' "$T/two-a.txt" "$T/two-b.txt" | tr '\n' '|')"; fi
  fi
  chk "box stop"                                       0 "box stopped" box stop
fi

# what lsk-netd refused (a build or an app that wanted this host, the LAN or IPv6): information, not a failure
for f in "$T"/home/logs/net-*.log; do
  [[ -e "$f" ]] && grep -h ' REFUSED ' "$f" | sed "s/^/info: $(basename "$f"): /" | cut -c1-200 | head -8
done
echo "### $fails failed"
exit $((fails > 0))

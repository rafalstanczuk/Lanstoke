#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# Smoke test of lsk-job without a server, an emulator or SSH: a fake SDK (adb + emulator)
# in a temp LSK_HOME, a fake running emulator owned by peer "lsktest". Prints PASS/FAIL per check.
# Needs python3, java, jq and pgrep (no SDK, server or SSH):  bash server/tests/smoke-fake-sdk.sh
set -u
JOB="$(cd "$(dirname "$0")/.." && pwd)/lsk-job"
T="$(mktemp -d)"
# a long TMPDIR: the UNIX sockets under $T (108 bytes at most) and the answers that name a path under it would not fit;
# then a short folder of this run's under /tmp, and the run's own TMPDIR in it
if (( ${#T} > 40 )) && T2="$(mktemp -d /tmp/lsk-smoke.XXXXXX 2>/dev/null)"; then
  rmdir "$T"; T="$T2"; mkdir "$T/tmp"; export TMPDIR="$T/tmp"
fi
RUN="${T##*.}"   # this run's own word (mktemp's): in each AVD name a fake emulator process carries, which another
                 # smoke running at the same time finds in /proc too
trap 'kill "$SPID" ${PINGPID:-} 2>/dev/null; pkill -f "lsk-boxd $T/" 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/home/lsk/emus" "$T/sdk/platform-tools" "$T/sdk/emulator" "$T/sdk/cmdline-tools/latest/bin" "$T/tmproot"
# the fakes below live on this host's network; the section "network of their own" tests LSK_NETWORK=own
# an AVD here needs its RAM only (no LSK_EMU_OVERHEAD_MB): the fake ones take no memory, the check still runs
# and CPUs are not counted (LSK_CPUS_PER_AVD=0): this host's own load would decide; the L-29 checks set it; a boot
# settles within one look (LSK_EMU_SETTLE_S=3: no wait; the L-31 checks wait)
printf 'LSK_BOX_TMP_ROOT=%s\nLSK_EMU_MIN_MB=1\nLSK_EMU_OVERHEAD_MB=0\nLSK_CPUS_PER_AVD=0\nLSK_EMU_SETTLE_S=3\nLSK_NETWORK=shared\n' \
  "$T/tmproot" > "$T/local.conf"

cat > "$T/sdk/emulator/emulator" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == -list-avds ]]; then         # and every AVD the fake avdmanager made
  echo fakeavd; echo localavd
  for f in "$ANDROID_AVD_HOME"/*.ini; do n="$(basename "$f" .ini)"; [[ -e "$f" && $n != fakeavd ]] && echo "$n"; done
  exit 0
fi
calls="$(dirname "$0")/emulator.calls"
if [[ ! -w "$(dirname "$0")" ]]; then    # in an AVD's view (S-10) the SDK is read-only: its calls go to the AVD's folder
  avd=""; prev=""; for a in "$@"; do [[ "$prev" == -avd ]] && avd="$a"; prev="$a"; done
  calls="$ANDROID_AVD_HOME/$avd.avd/emulator.calls"; env | cut -d= -f1 | sort | tr '\n' ' ' | sed 's/^/ENV /' >> "$calls"; echo >> "$calls"
  echo "FD1 $(readlink /proc/self/fd/1)" >> "$calls"      # what it writes its log to: a pipe (lsk-logcap), never the file
  # its capabilities (none, in every set), and the modem's lookup of ::1 as QEMU does it (AI_ADDRCONFIG)
  grep -E '^(CapInh|CapPrm|CapEff|CapBnd|CapAmb|NoNewPrivs)' /proc/self/status | tr -d '\t' | tr '\n' ' ' | sed 's/^/CAPS /' >> "$calls"; echo >> "$calls"
  # (in a namespace with lo alone it fails: then the real emulator's line, as on a SERVER before L-28's fix)
  if python3 -I -c 'import socket; socket.getaddrinfo("::1", 5554, socket.AF_INET6, 0, 0, socket.AI_CANONNAME | socket.AI_ADDRCONFIG | socket.AI_V4MAPPED)' 2>/dev/null
  then echo "MODEM ok" >> "$calls"
  else echo "MODEM no" >> "$calls"
       echo "WARNING      | Unable to connect character device modem: address resolution failed for ::1:54321: Name or service not known"
  fi
  cfg="$ANDROID_AVD_HOME/$avd.avd/config.ini"           # whether it could change what the AVD's own emulator reads later
  [[ -f "$cfg" ]] && { if ( : >> "$cfg" ) 2>/dev/null; then echo "CFGW writable"; else echo "CFGW read-only"; fi >> "$calls"; }
fi
echo "EMU $*" >> "$calls"
# an AVD whose skin folder is gone: the real emulator's words, then exit 1 (BACKLOG L-13)
[[ " $* " == *" -avd skinavd "* ]] && { echo "INFO         | Checking system compatibility:"; echo "ERROR        | unknown skin name 'pixel_2_xl'"; exit 1; }
# an AVD whose lock an earlier emulator left looks held: the real emulator's FATAL (BACKLOG L-14); lock.always: every time
re=' -avd (lockavd[A-Za-z0-9]*) '      # lockavd<RUN>: each run's own
if [[ " $* " =~ $re ]]; then
  lk="${BASH_REMATCH[1]}"
  [[ -e "$ANDROID_AVD_HOME/$lk.avd/snapshot.lock.lock" || -e "$(dirname "$0")/lock.always" ]] && {
    echo "FATAL        | A snapshot operation for '$lk' is pending and timeout has expired. Exiting..."; exit 1; }
  rm -f "$(dirname "$0")/../platform-tools/adb.absent"      # it runs: its port answers from now on
fi
# emulator.nomodem: the guest's modem does not connect (L-28): the line the real emulator wrote on a SERVER
[[ -e "$(dirname "$0")/emulator.nomodem" ]] && echo "WARNING      | Unable to connect character device modem: address resolution failed for ::1:54321: Name or service not known"
# emulator.rotate: its log is moved to <log>.1 as it starts and a new one begins at <log>, as lsk-logcap does with a
# full log (Step 2b): the lines above go to .1, the ones below to the new file
if [[ -e "$(dirname "$0")/emulator.rotate" ]]; then
  log="$(readlink "/proc/$$/fd/1")"
  [[ "$log" == /*.log ]] && mv -f "$log" "$log.1" && exec >> "$log" 2>&1
fi
grep -qs start-server "$(dirname "$0")/../platform-tools/adb.calls" && echo "ADB-UP" >> "$(dirname "$0")/emulator.calls"
# in a network of its own (lsk-emud started it with -http-proxy): whether this host's listener is reachable,
# then a console on its -port until "kill"
if [[ " $* " == *" -http-proxy "* ]]; then
  port=""; prev=""; for a in "$@"; do [[ "$prev" == -port ]] && port="$a"; prev="$a"; done
  exec python3 -I "$(dirname "$0")/fake-console.py" "$port" "$calls" "$(cat "$(dirname "$0")/host.port" 2>/dev/null || echo 0)"
fi
# emulator.ram: the RAM the real emulator says it gave the AVD (L-33)
[[ -e "$(dirname "$0")/emulator.ram" ]] && echo "INFO         | Increasing RAM size to $(cat "$(dirname "$0")/emulator.ram")MB"
# emulator.busygradle: this host's own Gradle starts while the AVD boots (what the fake holders tool then reports)
[[ -e "$(dirname "$0")/emulator.busygradle" ]] && cp "$(dirname "$0")/emulator.busygradle" "$(dirname "$0")/../../busy-gradle"
# a launched AVD that keeps running until adb emu kill (the fake adb kills the pid in emulator.pid)
[[ -e "$(dirname "$0")/emulator.stay" ]] && { echo $$ > "$(dirname "$0")/emulator.pid"; exec sleep 30; }
exit 0
EOF
cat > "$T/sdk/platform-tools/adb" <<'EOF'
#!/usr/bin/env bash
if [[ -w "$(dirname "$0")" ]]; then echo "ADB $*" >> "$(dirname "$0")/adb.calls"; else echo "ADB $*" >> "$TMPDIR/adb.calls"; fi
[[ "$1" == keygen ]] && { echo "fake private key" > "$2"; echo "fake public key" > "$2.pub"; exit 0; }
# an AVD's own adb server (lsk-emud: -L acceptfd:<fd> server nodaemon); a client with -L answers as below
if [[ "$1" == -L ]]; then
  [[ "$3 $4" == "server nodaemon" ]] && exec python3 -I "$(dirname "$0")/fake-adb-server.py" "$2"
  # lsk-job's clients get the AVD's socket as a descriptor (localfilesystem:/proc/self/fd/N): did it come along?
  if [[ "$2" =~ ^localfilesystem:/proc/self/fd/([0-9]+)$ ]]; then
    if [[ -S "/proc/self/fd/${BASH_REMATCH[1]}" ]]; then echo "FDSOCK yes" >> "$(dirname "$0")/adb.calls"
    else echo "FDSOCK no" >> "$(dirname "$0")/adb.calls"; fi
  fi
  shift 2
fi
[[ -e "$(dirname "$0")/adb.fail" ]] && { echo "error: device offline"; exit 1; }
if [[ "$1" == devices ]]; then        # every port's state: adb.states (one a call, its last line stays), adb.state, else device
  echo "List of devices attached"; st="$(cat "$(dirname "$0")/adb.state" 2>/dev/null || echo device)"
  sq="$(dirname "$0")/adb.states"; if [[ -s "$sq" ]]; then st="$(head -1 "$sq")"; [[ "$(wc -l < "$sq")" -gt 1 ]] && sed -i 1d "$sq"; fi
  for p in $(seq 5554 2 5584); do   # adb.absent: ports no emulator answers on (one that exited at once)
    grep -qsx "$p" "$(dirname "$0")/adb.absent" || printf 'emulator-%s\t%s\n' "$p" "$st"; done; exit 0
fi
shift 2
case "$1 $2" in
  # adb.bootlate: sys.boot_completed reads empty (Android still starts, M-6) for as many more calls as it counts
  "shell getprop") n="$(cat "$(dirname "$0")/adb.bootlate" 2>/dev/null)"
      if [[ "$3" == ro.build.version.sdk ]]; then echo 34
      elif [[ "$n" =~ ^[1-9] ]]; then echo $((n - 1)) > "$(dirname "$0")/adb.bootlate"; echo
      else echo 1; fi;;
  # L-26: adbd's user: adb.root, root (a google_apis image's adb root); adb.idjunk: an answer that is no uid
  "shell id") if [[ -e "$(dirname "$0")/adb.root" ]]; then echo 0; elif [[ -e "$(dirname "$0")/adb.idjunk" ]]; then
      echo "uid=2000(shell) gid=2000(shell)"; else echo 2000; fi;;
  "shell pm") if [[ "$3" == path ]]; then
      [[ -e "$(dirname "$0")/adb.nopkg" ]] && exit 1
      [[ -e "$(dirname "$0")/adb.badpath" ]] && { echo "package:/data/app/x;id/base.apk"; exit 0; }
      echo "package:/data/app/~~Ab1-_==/$4-Zx9==/base.apk"
    # D-3: the apps installed outside the system image, as adb.installed records each install ("<sha256> <package>")
    elif [[ "$3 $4 $5 $6" == "list packages -3 -f" ]]; then if [[ -e "$(dirname "$0")/adb.installed" ]]; then
        while read -r _ p; do echo "package:/data/app/~~Ab1-_==/$p-Zx9==/base.apk=$p"; done < "$(dirname "$0")/adb.installed"; fi
    elif [[ "$3 $4" == "list packages" ]]; then if [[ -e "$(dirname "$0")/adb.listed" ]]; then echo "package:$5"; fi
    elif [[ "$3 $4" == "list instrumentation" ]]; then
      echo "instrumentation:a.b.test/androidx.test.runner.AndroidJUnitRunner (target=a.b)"
    else echo "ok $*"; fi;;
  # an APK's bytes in this fake guest: "apk:<its path>"; adb.nosha: a guest without sha256sum
  "shell sha256sum") [[ -e "$(dirname "$0")/adb.nosha" ]] && { echo "/system/bin/sh: sha256sum: not found"; exit 127; }
      shift 2; for f in "$@"; do p="${f#*/~~Ab1-_==/}"; p="${p%-Zx9==/base.apk}"
        s="$(grep -s " $p\$" "$(dirname "$0")/adb.installed" | cut -d' ' -f1)"     # an app installed: its file's sha256
        if [[ -n "$s" ]]; then echo "$s  $f"; else printf 'apk:%s' "$f" | sha256sum | sed "s|-\$|$f|"; fi; done;;
  # D-7: the screen as uiautomator dumps it; adb.uifail: a UI that never goes idle (under load) gives no dump
  "shell uiautomator") if [[ -e "$(dirname "$0")/adb.uifail" ]]; then echo "ERROR: could not get idle state."
      else echo "UI hierchary dumped to: $4"; fi;;
  "shell stat") shift 4; for f in "$@"; do printf 'apk:%s' "$f" | wc -c; done;;
  # L-31: what HOME resolves to (the launcher); adb.nohome: no answer that names one. L-28: the saved Wi-Fi networks
  # (Android 11+); adb.nowifi: none left
  "shell cmd") if [[ "$3 $4" == "package resolve-activity" && ! -e "$(dirname "$0")/adb.nohome" ]]; then
      printf '%s\n' "priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=true" \
        "com.android.launcher3/.uioverrides.QuickstepLauncher"
    elif [[ "$3 $4" == "wifi list-networks" ]]; then
      if [[ -e "$(dirname "$0")/adb.nowifi" ]]; then echo "No networks"
      else printf '%s\n' "Network Id      SSID                         Security type" "0            AndroidWifi                      open"; fi
    else echo "ok $*"; fi;;
  # D-7: adb.anrui: System UI's "isn't responding" dialog (AOSP's ids) until its Wait button is tapped (adb.anrstuck:
  # it stays); else an app's own dialog that only looks like one (its package is not the system's)
  # screencap -p: a PNG (its signature, then more); adb.shotempty: nothing, once; adb.shotnone: nothing, every time
  "exec-out screencap") d="$(dirname "$0")"
    [[ -e "$d/adb.shotnone" ]] && exit 0
    [[ -e "$d/adb.shotempty" ]] && { rm -f "$d/adb.shotempty"; exit 0; }
    printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR';;
  "exec-out cat") if [[ "$3" != /sdcard/lsk-dialogs.xml ]]; then printf 'apk:%s' "$3"
    elif [[ -e "$(dirname "$0")/adb.uifail" ]]; then echo "cat: $3: No such file or directory"; exit 1
    elif [[ -e "$(dirname "$0")/adb.anrui" ]]; then
      printf '%s' "<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation=\"0\">" \
        '<node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="android" bounds="[0,0][1080,2400]">' \
        '<node index="0" text="System UI isn&apos;t responding" resource-id="android:id/alertTitle" class="android.widget.TextView" package="android" bounds="[100,900][980,1000]" />' \
        '<node index="1" text="Close app" resource-id="android:id/aerr_close" class="android.widget.Button" package="android" bounds="[100,1100][980,1200]" />' \
        '<node index="2" text="Wait" resource-id="android:id/aerr_wait" class="android.widget.Button" package="android" bounds="[100,1250][980,1350]" />' \
        '</node></hierarchy>'
    else
      printf '%s' "<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation=\"0\">" \
        '<node index="0" text="The server is not responding" resource-id="org.example.app:id/title" class="android.widget.TextView" package="org.example.app" bounds="[0,0][1080,200]" />' \
        '<node index="1" text="Wait" resource-id="org.example.app:id/wait" class="android.widget.Button" package="org.example.app" bounds="[0,300][1080,400]" />' \
        '</hierarchy>'
    fi;;
  "shell input") [[ "$3 $4 $5" == "tap 540 1300" && ! -e "$(dirname "$0")/adb.anrstuck" ]] && rm -f "$(dirname "$0")/adb.anrui"
    echo "ok $*";;
  # L-26, D-13: adb root and unroot set the adb.root flag `shell id` reads; adb.noroot: an image that does not allow it
  # (exit 0 all the same: Lanstoke judges by the shell's uid); adb.stuckroot: unroot that leaves adbd root
  "root ") if [[ -e "$(dirname "$0")/adb.noroot" ]]; then echo "adbd cannot run as root in production builds"
    else touch "$(dirname "$0")/adb.root"; echo "restarting adbd as root"; fi;;
  "unroot ") [[ -e "$(dirname "$0")/adb.stuckroot" ]] || rm -f "$(dirname "$0")/adb.root"; echo "restarting adbd as non root";;
  # adb.keyguard: the lock screen has the focus until wm dismiss-keyguard (not with adb.keyguardstays)
  "shell wm") [[ "$3" == dismiss-keyguard && ! -e "$(dirname "$0")/adb.keyguardstays" ]] && rm -f "$(dirname "$0")/adb.keyguard";;
  # adb.anr: a "not responding" dialog has the focus until CLOSE_SYSTEM_DIALOGS (L-15); else the launcher has it
  # (L-31), or with adb.nolauncher a setup wizard
  "shell dumpsys") if [[ "$3" == window && -e "$(dirname "$0")/adb.anr" ]]; then
      echo "  mCurrentFocus=Window{c59976f u0 Application Not Responding: com.android.systemui}"
    elif [[ "$3" == window && -e "$(dirname "$0")/adb.keyguard" ]]; then
      echo "  mCurrentFocus=Window{2b3c4d u0 NotificationShade}"
    elif [[ "$3" == window && -e "$(dirname "$0")/adb.nolauncher" ]]; then
      echo "  mCurrentFocus=Window{d00d1e u0 com.example.wizard/com.example.wizard.Start}"
    elif [[ "$3" == window ]]; then
      echo "  mCurrentFocus=Window{1f2e3d u0 com.android.launcher3/com.android.launcher3.uioverrides.QuickstepLauncher}"
    elif [[ "$3" == package ]]; then    # L-37: WebView updated over its factory version; adb.nogms: no Play services
      case "$4" in
        com.google.android.webview) printf '%s\n' "Packages:" "  Package [com.google.android.webview] (5c1d2e):" \
            "    versionCode=636721933 minSdk=29 targetSdk=34" "    versionName=124.0.6367.219" "" "Hidden system packages:" \
            "  Package [com.google.android.webview] (1a2b3c):" "    versionName=113.0.5672.136";;
        com.google.android.gms) [[ -e "$(dirname "$0")/adb.nogms" ]] || printf '%s\n' "Packages:" \
            "  Package [com.google.android.gms] (77aa00):" "    versionName=24.26.32 (190400-650348263)";;
      esac
    # L-37: the WebView provider in use; adb.chromewv: Chrome is (an older Play image); adb.nowvu: no such service
    elif [[ "$3" == webviewupdate ]]; then
      if [[ -e "$(dirname "$0")/adb.nowvu" ]]; then echo "Can't find service: webviewupdate"
      elif [[ -e "$(dirname "$0")/adb.chromewv" ]]; then
        echo "  Current WebView package (name, version): (com.android.chrome, 120.0.6099.230)"
      else echo "  Current WebView package (name, version): (com.google.android.webview, 124.0.6367.219)"; fi
    # L-28: the guest's default network; adb.nonet: none; adb.netlate: none for as many more calls as it counts.
    # Network 100 (Wi-Fi) is VALIDATED; adb.novalid: never; adb.validlate: not for as many more calls as it counts.
    # Network 99 (cellular, VALIDATED) is no default: a decoy for the check's scope. adb.nonai: no network's own line.
    # adb.cellular: 99 is the default, until svc wifi enable (L-28: Android dropped Wi-Fi for the cellular network)
    elif [[ "$3" == connectivity ]]; then
      d="$(dirname "$0")"; n="$(cat "$d/adb.netlate" 2>/dev/null)"; v="$(cat "$d/adb.validlate" 2>/dev/null)"
      if [[ -e "$d/adb.nonet" ]] || [[ "$n" =~ ^[1-9] ]]; then
        [[ "$n" =~ ^[1-9] ]] && echo $((n - 1)) > "$d/adb.netlate"
        printf '%s\n' "NetworkProviders for: Wifi Telephony" "" "Active default network: none" ""
      else
        caps="NOT_METERED&INTERNET&NOT_RESTRICTED&TRUSTED&NOT_VPN&VALIDATED&NOT_ROAMING"
        if [[ -e "$d/adb.novalid" ]] || [[ "$v" =~ ^[1-9] ]]; then
          [[ "$v" =~ ^[1-9] ]] && echo $((v - 1)) > "$d/adb.validlate"
          caps="${caps/&VALIDATED/}"
        fi
        [[ -e "$d/adb.nonai" ]] && { printf '%s\n' "NetworkProviders for: Wifi Telephony" "" "Active default network: 100"; exit 0; }
        dn=100; [[ -e "$d/adb.cellular" ]] && dn=99
        printf '%s\n' "NetworkProviders for: Wifi Telephony" "" "Active default network: $dn" "" "Current Networks:" \
          "  NetworkAgentInfo{network{99}  handle{425201986062}  ni{MOBILE[LTE], state: CONNECTED/CONNECTED}  lastValidated 812  lp{{InterfaceName: radio0}}  nc{[ Transports: CELLULAR Capabilities: INTERNET&NOT_RESTRICTED&TRUSTED&NOT_VPN&VALIDATED ]}  factorySerialNumber=1}" \
          "  NetworkAgentInfo{network{100}  handle{429496729614}  ni{WIFI[], state: CONNECTED/CONNECTED}  acceptUnvalidated  lp{{InterfaceName: wlan0}}  nc{[ Transports: WIFI Capabilities: $caps ]}  factorySerialNumber=3}" \
          "    Requests: REQUEST:1 LISTEN:5 BACKGROUND_REQUEST:0 total:6" \
          "      NetworkRequest [ REQUEST id=1, [ Capabilities: INTERNET&NOT_RESTRICTED&TRUSTED&NOT_VPN&VALIDATED ] ]"
      fi
    else echo "ok $*"; fi;;
  # L-28: ping resolves the name, then its echo gets no reply (as through Lanstoke's filter); adb.nodns: no lookup;
  # adb.noroute: no route out; adb.noping: no ping in the guest; adb.pingslow: 3 s before it answers; adb.pingperm: a
  # socket it may not open; adb.toybox: toybox's ping (no -n; "Ping" in its first line)
  "shell ping") d="$(dirname "$0")"
    [[ -e "$d/adb.noping" ]] && { echo "/system/bin/sh: ping: inaccessible or not found" >&2; exit 127; }
    [[ -e "$d/adb.toybox" && "$3" == -n ]] && { echo "ping: Unknown option 'n' (see \"ping --help\")" >&2; exit 1; }
    [[ -e "$d/adb.pingslow" ]] && sleep 3
    [[ -e "$d/adb.nodns" ]] && { echo "ping: unknown host ${*: -1}" >&2; exit 2; }
    [[ -e "$d/adb.noroute" ]] && { echo "ping: connect: Network is unreachable" >&2; exit 2; }
    [[ -e "$d/adb.pingperm" ]] && { echo "ping: socket: Permission denied (\$x)" >&2; exit 2; }
    [[ -e "$d/adb.toybox" ]] && { echo "Ping ${*: -1} (192.0.2.7): 56(84) bytes."; exit 1; }
    printf '%s\n' "PING ${*: -1} (192.0.2.7) 56(84) bytes of data." "" "--- ${*: -1} ping statistics ---" \
      "1 packets transmitted, 0 received, 100% packet loss, time 0ms"; exit 1;;
  # L-28: svc wifi enable brings Wi-Fi back as the default network (adb.cellular goes)
  "shell svc") [[ "$3 $4" == "wifi enable" ]] && rm -f "$(dirname "$0")/adb.cellular"; exit 0;;
  "shell am"|"shell CLASSPATH="*) [[ "$3" == broadcast ]] && { rm -f "$(dirname "$0")/adb.anr"; echo "Broadcast completed: result=0"; exit 0; }
    # adb.tests200: 200 tests, test 57 fails with a stack; the run waits once test 101 started until adb.go is there
    # (20 s at most), so that state can be read meanwhile (M-5)
    [[ "$3" == instrument && -e "$(dirname "$0")/adb.tests200" ]] && { d="$(dirname "$0")"
      for ((i = 1; i <= 200; i++)); do c="com.example.f$(( (i - 1) / 10 + 1 )).ScreenTest"
        b=("INSTRUMENTATION_STATUS: class=$c" "INSTRUMENTATION_STATUS: current=$i" "INSTRUMENTATION_STATUS: id=AndroidJUnitRunner"
           "INSTRUMENTATION_STATUS: numtests=200")
        printf '%s\n' "${b[@]}" "INSTRUMENTATION_STATUS: stream=" "INSTRUMENTATION_STATUS: test=shows$i" "INSTRUMENTATION_STATUS_CODE: 1"
        (( i == 101 )) && for ((w = 0; w < 200; w++)); do [[ -e "$d/adb.go" ]] && break; sleep 0.1; done
        if (( i == 57 )); then printf '%s\n' "${b[@]}" "INSTRUMENTATION_STATUS: stack=java.lang.AssertionError: expected:<3> but was:<2>" \
            "	at $c.shows$i(Screen.kt:9)" "INSTRUMENTATION_STATUS: stream=" "INSTRUMENTATION_STATUS: test=shows$i" "INSTRUMENTATION_STATUS_CODE: -2"
        else printf '%s\n' "${b[@]}" "INSTRUMENTATION_STATUS: stream=." "INSTRUMENTATION_STATUS: test=shows$i" "INSTRUMENTATION_STATUS_CODE: 0"; fi
      done
      printf '%s\n' "INSTRUMENTATION_RESULT: stream=" "" "FAILURES!!!" "Tests run: 200,  Failures: 1" "" "INSTRUMENTATION_CODE: -1"; exit 0; }
    # adb.manyfail: 25 tests without numtests (as the Orchestrator may), the odd ones of the first 12 fail (M-5)
    [[ "$3" == instrument && -e "$(dirname "$0")/adb.manyfail" ]] && {
      for ((i = 1; i <= 25; i++)); do
        printf '%s\n' "INSTRUMENTATION_STATUS: class=com.example.ManyTest" "INSTRUMENTATION_STATUS: test=t$i" "INSTRUMENTATION_STATUS_CODE: 1"
        if (( i <= 12 && i % 2 )); then printf '%s\n' "INSTRUMENTATION_STATUS: class=com.example.ManyTest" \
            "INSTRUMENTATION_STATUS: stack=java.lang.AssertionError: t$i" "INSTRUMENTATION_STATUS: test=t$i" "INSTRUMENTATION_STATUS_CODE: -2"
        else printf '%s\n' "INSTRUMENTATION_STATUS: class=com.example.ManyTest" "INSTRUMENTATION_STATUS: test=t$i" "INSTRUMENTATION_STATUS_CODE: 0"; fi
      done
      printf '%s\n' "INSTRUMENTATION_RESULT: stream=" "" "FAILURES!!!" "Tests run: 25,  Failures: 6" "" "INSTRUMENTATION_CODE: -1"; exit 0; }
    # adb.slow: a run that takes long (one test started), for a cancel in the middle of it
    [[ "$3" == instrument && -e "$(dirname "$0")/adb.slow" ]] && {
      echo "INSTRUMENTATION_STATUS: class=a.B"; echo $$ > "$(dirname "$0")/adb.slowpid"; exec sleep 30; }
    printf '%s\n' \
    "INSTRUMENTATION_STATUS: class=a.B" "INSTRUMENTATION_STATUS: test=ok1" "INSTRUMENTATION_STATUS_CODE: 0" \
    "INSTRUMENTATION_STATUS: class=a.B" "INSTRUMENTATION_STATUS: test=bad" "INSTRUMENTATION_STATUS_CODE: -2" \
    "INSTRUMENTATION_STATUS: class=a.B" "INSTRUMENTATION_STATUS: test=gated" "INSTRUMENTATION_STATUS_CODE: -4" \
    "INSTRUMENTATION_CODE: -1";;
  "pull "*) mkdir -p "$3"; echo pulled > "$3/file.txt";;
  # L-18: adb.uninstall-missing: the package is not there (as after a failed test run on the SERVER), so an install
  # meets no other key's app any more, unless adb.listed says it is still there; adb.incompatible: installs meet the
  # app signed with another key, until it is uninstalled
  "uninstall "*) [[ -e "$(dirname "$0")/adb.uninstall-missing" ]] && {
        [[ -e "$(dirname "$0")/adb.listed" ]] || rm -f "$(dirname "$0")/adb.incompatible"
        echo "Failure [DELETE_FAILED_INTERNAL_ERROR]"; exit 1; }
      # D-3: the guest no longer has it
      i="$(dirname "$0")/adb.installed"; [[ -f "$i" ]] && { grep -v " $2\$" "$i" > "$i.new"; mv "$i.new" "$i"; }
      rm -f "$(dirname "$0")/adb.incompatible"; echo Success;;
  "install "*) [[ -e "$(dirname "$0")/adb.incompatible" ]] && {
      echo "adb: failed to install x.apk: Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: Existing package a.b signatures do not match newer version; ignoring!]" >&2; exit 1; }
      # D-3: the guest keeps the file installed: its sha256 under a package named after the file (fake.<name>)
      f="${*: -1}"; p="fake.$(basename "$f" .apk | tr -cd 'a-z0-9')"; i="$(dirname "$0")/adb.installed"
      [[ -f "$f" ]] && { grep -sv " $p\$" "$i"; echo "$(sha256sum < "$f" | cut -d' ' -f1) $p"; } > "$i.new" && mv "$i.new" "$i"
      echo "ok $*";;
  "emu kill") kill "$(cat "$(dirname "$0")/../emulator/emulator.pid" 2>/dev/null)" 2>/dev/null; echo OK;;
  "logcat -b") if [[ "$*" == *crash*-d* ]]; then echo "E AndroidRuntime: FATAL EXCEPTION: main"; else echo "ok $*"; fi;;
  # L-32: the run's logcat as adb.logcat holds it; without it, the words asked for (device <avd> logcat reads them)
  "logcat -d") if [[ -e "$(dirname "$0")/adb.logcat" ]]; then cat "$(dirname "$0")/adb.logcat"; else echo "ok $*"; fi;;
  *) echo "ok $*";;
esac
EOF
cat > "$T/sdk/cmdline-tools/latest/bin/android" <<'EOF'
#!/usr/bin/env bash
# like the real tool, a package it cannot find (android-98) is only reported: exit 0
sdk=""; for a in "$@"; do [[ "$a" == --sdk=* ]] && sdk="${a#--sdk=}"; done
echo "ANDROID $*" >> "$(dirname "$0")/android.calls"
# L-27: a tool that stalls (android.hang: its list; android.stall: ndk/91.0.1) prints a line, then nothing more
if [[ ( "$*" == *" sdk list --all" && -e "$(dirname "$0")/android.hang" ) || "$*" == *" install ndk/92.0.1" \
      || "$*" == *" install system-images/android-91/"* || ( "$*" == *" install ndk/91.0.1" && -e "$(dirname "$0")/android.stall" ) ]]; then
  [[ "$*" == *" install "* ]] && mkdir -p "$sdk/${*: -1}/.installer"
  [[ "$*" == *92.0.1 ]] && echo partial > "$sdk/${*: -1}/source.part"
  echo "Downloading ${*: -1}"; echo $$ > "$(dirname "$0")/android.pid"; exec sleep 300
fi
case "$*" in
  *" install ndk/90.0.1") d="$sdk/ndk/90.0.1"; mkdir -p "$d/.installer"     # slow, but its progress line keeps moving
      for i in 1 2 3 4 5 6 7 8 9 10 11 12 13; do printf '\r[%-13s] %d%%' "$(printf '%*s' "$i" '' | tr ' ' =)" $((i * 7)); sleep 0.2; done
      rm -rf "$d/.installer"; echo '<?xml version="1.0"?>' > "$d/package.xml"; printf '\nInstalled\n';;
  *" sdk list --all") printf 'Installed packages:\n'; printf '  %s   1.0.0   A package\n' cmake/3.31.6 platforms/android-33
      printf '\nAvailable packages:\n'; printf '  %s   1.0.0   An image\n' system-images/android-35/google_apis/x86_64 \
      system-images/android-35/google_apis/arm64-v8a system-images/android-36/google_apis_playstore/x86_64
      printf '  %s   1.0.0   A package\n' ndk/27.0.1 platforms/android-36;;
  *" install system-images/android-99/"*) echo "Failed to find package";;     # exit 0, nothing installed
  *" install system-images/"*) d="$sdk/${*: -1}"; mkdir -p "$d"; : > "$d/system.img"
      echo Pkg.Revision=1 > "$d/source.properties"; echo "Installed";;
  *" install platforms/android-99") echo "Failed to find package platforms/android-99"; exit 1;;
  *" install platforms/android-98") echo "Package platforms/android-98 not found.";;
  *" install platforms/android-97") mkdir -p "$sdk/platforms/android-97/.installer"; echo "Interrupted";;  # broken off
  *" install "*) [[ -e "$sdk/${*: -1}" ]] && { echo "Package directory already exists"; exit 1; }
      mkdir -p "$sdk/${*: -1}"; echo '<?xml version="1.0"?>' > "$sdk/${*: -1}/package.xml"; echo "Installed";;
esac
EOF
# lsk-job's own look for Gradle wrappers (pgrep) finds the pids in pgrep.pids, nothing else on this machine
printf '#!/bin/sh\ncat "$(dirname "$0")/pgrep.pids" 2>/dev/null\n' > "$T/sdk/platform-tools/pgrep"
# the SDK's avdmanager: its device profiles, and a new AVD (its .ini in ANDROID_AVD_HOME, its folder at -p)
cat > "$T/sdk/cmdline-tools/latest/bin/avdmanager" <<'EOF'
#!/usr/bin/env bash
echo "AVDM $*" >> "$(dirname "$0")/avdmanager.calls"
if [[ "$1 $2" == "list device" ]]; then printf 'medium_phone\npixel_4\npixel_7\n'; exit 0; fi
[[ "$1 $2" == "create avd" ]] || exit 1
shift 2; n=""; k=""; p=""; d=""
while [[ $# -gt 0 ]]; do case "$1" in -n) n=$2; shift;; -k) k=$2; shift;; -p) p=$2; shift;; -d) d=$2; shift;; esac; shift; done
read -r answer; [[ "$answer" == no ]] || exit 3                  # the custom hardware profile question
mkdir -p "$p"
printf 'image.sysdir.1=%s/\nhw.device.name=%s\nhw.ramSize=2048\ndisk.dataPartition.size=6G\nhw.keyboard=no\n' \
  "${k//;//}" "${d:-medium_phone}" > "$p/config.ini"
printf 'path=%s\n' "$p" > "$ANDROID_AVD_HOME/$n.ini"
if [[ -e "$(dirname "$0")/avdmanager.slow" ]]; then           # its files made, it goes on (a cancel lands here)
  echo $$ > "$(dirname "$0")/avdmanager.slowpid"; exec sleep 30
fi
echo "created $n"
EOF
# an AVD's own adb server, as far as Lanstoke needs it: a UNIX socket that answers host:version
cat > "$T/sdk/platform-tools/fake-adb-server.py" <<'EOF'
import os, socket, sys, threading
spec = sys.argv[1]
if spec.startswith("acceptfd:"):              # a listening socket it inherits, as the real adb takes it
    srv = socket.socket(fileno=int(spec[len("acceptfd:"):]))
else:
    path = spec[len("localfilesystem:"):]
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
    srv = socket.socket(socket.AF_UNIX); srv.bind(path); srv.listen(16)
def one(c):
    with c:
        try:
            n = int(c.recv(4, socket.MSG_WAITALL), 16); req = c.recv(n, socket.MSG_WAITALL)
            c.sendall(b"OKAY0004002a" if req == b"host:version" else b"FAIL0007unknown")
        except (OSError, ValueError):
            pass
while True:
    c, _ = srv.accept(); threading.Thread(target=one, args=(c,), daemon=True).start()
EOF
# an emulator console (inside the AVD's namespace): records each word; kill ends it. First, whether this host's
# listener on host.port is reachable from here (it must not be)
cat > "$T/sdk/emulator/fake-console.py" <<'EOF'
import socket, sys
port, calls, hostport = int(sys.argv[1]), sys.argv[2], int(sys.argv[3])
def note(s):
    with open(calls, "a") as f: f.write(s + "\n")
if hostport:
    note("HOSTREACH " + ("yes" if socket.socket().connect_ex(("127.0.0.1", hostport)) == 0 else "no"))
    for req in (b"host:version", f"host:emulator:{port + 1}".encode(), b"host:forward:localfilesystem:/tmp/x;tcp:1",
                b"host-serial:emulator-5554:reverse:forward:tcp:7000;localfilesystem:/tmp/x"):
        try:
            c = socket.create_connection(("127.0.0.1", 5037), timeout=5); c.sendall(b"%04x" % len(req) + req)
            note(f"EMU5037 {req.decode()} -> {c.recv(80).decode(errors='replace')}"); c.close()
        except OSError as e:
            note(f"EMU5037 {req.decode()} -> {type(e).__name__}")
srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); srv.bind(("127.0.0.1", port)); srv.listen(4)
while True:
    c, _ = srv.accept(); f = c.makefile("rwb")
    f.write(b"Android Console: type 'help' for a list of commands\r\nOK\r\n"); f.flush()
    for line in f:
        word = line.decode().strip(); note("CONSOLE " + word)
        f.write(b"OK: killing emulator, bye bye\r\n" if word == "kill" else b"OK\r\n"); f.flush()
        if word == "kill":
            sys.exit(0)
    c.close()
EOF
chmod +x "$T/sdk/emulator/emulator" "$T/sdk/platform-tools/adb" "$T/sdk/cmdline-tools/latest/bin/android" "$T/sdk/platform-tools/pgrep" \
  "$T/sdk/cmdline-tools/latest/bin/avdmanager"
sleep 600 & SPID=$!
# S-5: a record names its process by pid, this boot and its start time (field 22 of /proc/<pid>/stat)
stamp() { python3 -I -c 'import sys; print(open("/proc/sys/kernel/random/boot_id").read().strip(),
                                           open(f"/proc/{sys.argv[1]}/stat").read().rsplit(")", 1)[1].split()[19])' "$1"; }
read -r BOOT SPTICKS < <(stamp "$SPID")
printf '{"avd":"fakeavd","peer":"lsktest","pid":%s,"boot_id":"%s","ticks":%s,"port":5554,"serial":"emulator-5554","started":0,"last_used":0}' \
  "$SPID" "$BOOT" "$SPTICKS" > "$T/home/lsk/emus/fakeavd.json"

fails=0
J() { HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
      LSK_PEER=lsktest python3 -I "$JOB" "$@" 2>&1; }
# JH: J on a host whose CPUs, 1-minute load and available memory are faked (CPUS, LOAD, MEM; 4, 0.5 and the real
# memory unless set), so a check of the CPU rules never depends on the machine the smoke runs on. The faking is this
# test's own wrapper around lsk-job: nothing lsk-job reads (its settings, its environment) can fake them
cat > "$T/job-host.py" <<'EOF'
import importlib.machinery, importlib.util, os, sys
sys.dont_write_bytecode = True
cpus, load, mem = int(os.environ.pop("LSK_TEST_CPUS")), float(os.environ.pop("LSK_TEST_LOAD")), os.environ.pop("LSK_TEST_MEM", "")
os.cpu_count, os.getloadavg = (lambda: cpus), (lambda: (load, load, load))
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
spec.loader.exec_module(importlib.util.module_from_spec(spec))
from lsk_job import host, dispatch
host.cpus, host.load1 = (lambda: cpus), (lambda: load)
if mem:
    host.mem_avail_mb = lambda: int(mem)
dispatch.run(sys.argv[2:])
EOF
JH() { HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
       LSK_PEER=lsktest LSK_TEST_CPUS="${CPUS:-4}" LSK_TEST_LOAD="${LOAD:-0.5}" LSK_TEST_MEM="${MEM:-}" \
       python3 -I "$T/job-host.py" "$JOB" "$@" 2>&1; }
NCPU="$(python3 -I -c 'import os; print(os.cpu_count() or 1)')"     # what lsk-job counts under J (nproc may say less)
# what avd list and status read: the emulator's version, an AVD's .ini, config.ini and its image's revision
printf 'Pkg.Revision=37.3.10\n' > "$T/sdk/emulator/source.properties"
mkdir -p "$T/avdhome/fakeavd.avd" "$T/sdk/system-images/android-36/google_apis/x86_64"
printf 'path=%s\n' "$T/avdhome/fakeavd.avd" > "$T/avdhome/fakeavd.ini"
printf 'image.sysdir.1=system-images/android-36/google_apis/x86_64/\n' > "$T/avdhome/fakeavd.avd/config.ini"
printf 'Pkg.Revision=7\n' > "$T/sdk/system-images/android-36/google_apis/x86_64/source.properties"
check() {  # check <name> <expected exit> <grep pattern or -> <job words...>; RUNNER=JH check ...: on the faked host
  local name="$1" want="$2" pat="$3"; shift 3
  local out rc; out="$(${RUNNER:-J} "$@")"; rc=$?
  if [[ "$rc" == "$want" && ( "$pat" == - || "$out" == *"$pat"* ) ]]; then echo "PASS $name"
  else echo "FAIL $name (exit $rc, want $want, pattern '$pat')"; echo "$out" | tail -5 | sed 's/^/     /'; fails=$((fails + 1)); fi
}
# M-5: a run of 200 tests, one fails: its progress at each tenth and the failure at once in the answer; state, read
# while test 101 runs, shows the counts so far and the test that runs now, for how long
pt="$T/sdk/platform-tools"; touch "$pt/adb.tests200"; rm -f "$pt/adb.go"
LSK_WATCH_QUIET_S=20 J device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner > "$T/m5.out" & m5=$!
st=""; for ((w = 0; w < 60; w++)); do
  st="$(J state | grep -o 'tests=100/200 failed=1 now=[^ ]* for=[0-9a-z]*' | head -1)"; [[ -n "$st" ]] && break; sleep 0.5; done
touch "$pt/adb.go"; wait "$m5"; rc=$?; out="$(cat "$T/m5.out")"; rm -f "$pt/adb.tests200" "$pt/adb.go"
if [[ $rc == 1 && "$(grep -c '^tests=[0-9]*/200 failed=[01] t=[0-9]' <<<"$out")" == 9 && "$(grep -c '^FAILED ' <<<"$out")" == 1 \
      && "$(grep '^tests=' <<<"$out" | cut -d' ' -f1 | tr '\n' ' ')" == "tests=20/200 tests=40/200 tests=60/200 tests=80/200 tests=100/200 tests=120/200 tests=140/200 tests=160/200 tests=180/200 " \
      && "$out" == *$'\nINSTRUMENTATION_STATUS_CODE: -2\nFAILED com.example.f6.ScreenTest#shows57: java.lang.AssertionError: expected:<3> but was:<2>\n'* \
      && "$out" == *" fail adb_exit=0 tests=200 failed=1 skipped=0"* && "$out" != *"more failed"* \
      && "$st" == "tests=100/200 failed=1 now=com.example.f11.ScreenTest#shows101 for="* ]]
then echo "PASS M-5: 200 tests, one fails: 9 progress lines (each tenth, not the last), the failure at once with its stack's first line, the same RESULT; state during the run: the counts and the test that runs now"
else echo "FAIL M-5: a run's progress (exit $rc; state: '$st')"; grep -E '^(tests=|FAILED |RESULT )' <<<"$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
# M-5: 25 tests without a total, 6 fail: progress at 10 and 20 tests, 5 failures one by one, the sixth counted after the
# run, the same RESULT
touch "$pt/adb.manyfail"; out="$(J device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner)"; rc=$?
rm -f "$pt/adb.manyfail"
if [[ $rc == 1 && "$(grep '^tests=' <<<"$out" | sed 's/ t=[0-9a-z]*$//' | tr '\n' ' ')" == "tests=10 failed=5 tests=20 failed=6 " \
      && "$(grep -E '^(FAILED |\+[0-9]+ more failed: |RESULT )' <<<"$out" | cut -d' ' -f1 | tr '\n' ' ')" == "FAILED FAILED FAILED FAILED FAILED +1 RESULT " \
      && "$(grep -c '^FAILED com.example.ManyTest#t[0-9]*: java.lang.AssertionError: t' <<<"$out")" == 5 \
      && "$out" == *$'\n+1 more failed: _out/'*-instrument-*/instrument.txt$'\n'* && "$out" == *" fail adb_exit=0 tests=25 failed=6 skipped=0"* ]]
then echo "PASS M-5: 25 tests without a total, 6 fail: progress at 10 and 20, 5 failures one by one, '+1 more failed' after the run, the same RESULT"
else echo "FAIL M-5: a run without a total, 6 failures (exit $rc)"; grep -E '^(tests=|FAILED |\+|RESULT )' <<<"$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
# L-20: adb's exit code is named adb_exit=, so a failed run never reads "fail exit=0"
check "instrument counts and fails on a failure, adb's exit named adb_exit" 1 " fail adb_exit=0 tests=3 failed=1 skipped=1" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner class=a.B#m stage0=true
check "instrument prints device crashes"        1 "FATAL EXCEPTION" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner
# L-32: the platform's own line for a null screenshot, counted in the run's logcat: two give one line before the
# logs' line; none give none (never "0 null"); a test's own words about a null (another tag, or the platform's text in
# its message) count for nothing
NULLSHOT="E UiAutomation: mUiAutomationConnection.takeScreenshot() returned null for display 0"
printf '%s\n' "12-19 10:00:01.100  4242  4260 $NULLSHOT" "12-19 10:00:01.200  4242  4260 I TestRunner: started: shot(a.B)" \
  "12-19 10:00:02.100  4242  4261 $NULLSHOT" > "$T/sdk/platform-tools/adb.logcat"
out="$(J device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner)"
if [[ "$(grep -c '^screenshots: ' <<< "$out")" == 1 && "$out" == *$'\nscreenshots: 2 null (busy)\ndevice logs: _out/'* ]]
then echo "PASS L-32: instrument: 2 null screenshots in the run's logcat, one line says so"
else echo "FAIL L-32: instrument's null screenshots: $(grep -E '^(screenshots|device logs)' <<< "$out")"; fails=$((fails + 1)); fi
printf '%s\n' "12-19 10:00:01.100  4242  4260 E ShotTest: takeScreenshot() returned null" \
  "12-19 10:00:01.200  4242  4260 W LskRef: $NULLSHOT" "12-19 10:00:01.300  4242  4260 E UiAutomation: Initialized for user 0" \
  > "$T/sdk/platform-tools/adb.logcat"
out="$(J device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner)"
if [[ "$out" == *$'\ndevice logs: _out/'* && "$out" != *"screenshots:"* ]]
then echo "PASS L-32: a test's own words about a null screenshot, without the platform's line: no line"
else echo "FAIL L-32: a test's own null text counted: $(grep -E '^(screenshots|device logs)' <<< "$out")"; fails=$((fails + 1)); fi
rm -f "$T/sdk/platform-tools/adb.logcat"
out="$(J device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner)"
if [[ "$out" == *$'\ndevice logs: _out/'* && "$out" != *"screenshots:"* ]]
then echo "PASS L-32: no null screenshot in the run's logcat: no line, never 0 null"
else echo "FAIL L-32: a run without null screenshots: $(grep -E '^(screenshots|device logs)' <<< "$out")"; fails=$((fails + 1)); fi
# L-37: the WebView and Play services versions inside the AVD: the ACK line, read once per boot and kept
VER="webview=124.0.6367.219 gms=24.26.32"
if grep -q "ACK [^ ]* am instrument a.b.test/androidx.test.runner.AndroidJUnitRunner on emulator-5554 $VER\$" \
     "$T/home/lsk/logs/"*-instrument-*.log 2>/dev/null && grep -q '"versions": {"webview": "124.0.6367.219", "gms": "24.26.32"}' "$T/home/lsk/emus/fakeavd.json"
then echo "PASS L-37: instrument's first line names the WebView (the one in use, not its factory version) and Play services"
else echo "FAIL L-37: instrument's ACK versions: $(grep -h '^ACK' "$T/home/lsk/logs/"*-instrument-*.log | tail -1)"; fails=$((fails + 1)); fi
before="$(grep -c 'dumpsys package com.google.android.gms' "$T/sdk/platform-tools/adb.calls")"
check "L-37: orchestrate's first line names them too" 1 "orchestrated am instrument a.b.test/androidx.test.runner.AndroidJUnitRunner on emulator-5554 $VER" \
  device fakeavd orchestrate a.b.test/androidx.test.runner.AndroidJUnitRunner
if [[ "$(grep -c 'dumpsys package com.google.android.gms' "$T/sdk/platform-tools/adb.calls")" == "$before" ]]
then echo "PASS L-37: the versions are read once per boot, then kept"
else echo "FAIL L-37: the versions were read again"; fails=$((fails + 1)); fi
check "L-37: avd list shows the versions kept, at the line's end" 0 "running emulator-5554 peer=lsktest gpu=swiftshader_indirect" avd list
if J avd list | grep -q "^fakeavd  running .*  $VER\$"; then echo "PASS L-37: avd list: a running AVD's versions, as kept"
else echo "FAIL L-37: avd list's versions: $(J avd list | grep '^fakeavd')"; fails=$((fails + 1)); fi
python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); d.pop("versions"); json.dump(d, open(sys.argv[1], "w"))' "$T/home/lsk/emus/fakeavd.json"
touch "$T/sdk/platform-tools/adb.nogms"
check "L-37: an image without Play services: gms=none" 1 "on emulator-5554 webview=124.0.6367.219 gms=none" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner
rm -f "$T/sdk/platform-tools/adb.nogms"
python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); d.pop("versions"); json.dump(d, open(sys.argv[1], "w"))' "$T/home/lsk/emus/fakeavd.json"
touch "$T/sdk/platform-tools/adb.chromewv"
check "L-37: Chrome as the WebView in use (an older Play image): its version, not the WebView package's" 1 \
  "on emulator-5554 webview=120.0.6099.230 gms=24.26.32" device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner
rm -f "$T/sdk/platform-tools/adb.chromewv"
python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); d.pop("versions"); json.dump(d, open(sys.argv[1], "w"))' "$T/home/lsk/emus/fakeavd.json"
touch "$T/sdk/platform-tools/adb.nowvu"
check "L-37: no webviewupdate answer: the WebView package's versionName" 1 "on emulator-5554 $VER" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner
rm -f "$T/sdk/platform-tools/adb.nowvu"
python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); d.pop("versions"); json.dump(d, open(sys.argv[1], "w"))' "$T/home/lsk/emus/fakeavd.json"
# L-36: the host's load over the run, the line before RESULT (and the hashes line)
out="$(J device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner)"
NL=$'\n'; LOAD_RE="${NL}load: avg [0-9]+\.[0-9], max [0-9]+\.[0-9] with $NCPU cpus over [0-9]+s; at most [0-9]+ AVDs? and"
re="$LOAD_RE [0-9]+ builds? of Lanstoke at once${NL}(hashes: [^${NL}]*${NL})?RESULT "
if [[ "$out" =~ $re ]]
then echo "PASS L-36: instrument: the host's load over the run, AVDs and builds at once, before RESULT"
else echo "FAIL L-36: instrument's load line: $(grep -E '^(load|RESULT)' <<< "$out")"; fails=$((fails + 1)); fi
check "instrument refuses shell syntax"         2 "REFUSE" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner 'class=$(id)'
check "orchestrate counts and fails on a failure" 1 "tests=3 failed=1 skipped=1" \
  device fakeavd orchestrate a.b.test/androidx.test.runner.AndroidJUnitRunner class=a.B#m clearPackageData=true
if grep -qF "shell CLASSPATH=/data/app/~~Ab1-_==/androidx.test.services-Zx9==/base.apk app_process / androidx.test.services.shellexecutor.ShellMain am instrument -r -w -e class a.B#m -e clearPackageData true -e targetInstrumentation a.b.test/androidx.test.runner.AndroidJUnitRunner androidx.test.orchestrator/.AndroidTestOrchestrator" "$T/sdk/platform-tools/adb.calls"
then echo "PASS orchestrate: the documented command, the services path read by lsk-job"
else echo "FAIL orchestrate command: $(grep CLASSPATH "$T/sdk/platform-tools/adb.calls" | tail -1)"; fails=$((fails + 1)); fi
check "orchestrate refuses targetInstrumentation=" 2 "REFUSE bad instrumentation argument" \
  device fakeavd orchestrate a.b.test/androidx.test.runner.AndroidJUnitRunner targetInstrumentation=x.y/z
touch "$T/sdk/platform-tools/adb.nopkg"
check "orchestrate without the Orchestrator's APKs: refused" 2 "orchestrate needs androidx.test.orchestrator" \
  device fakeavd orchestrate a.b.test/androidx.test.runner.AndroidJUnitRunner
rm "$T/sdk/platform-tools/adb.nopkg"; touch "$T/sdk/platform-tools/adb.badpath"
check "orchestrate: a services path with shell syntax is refused" 2 "orchestrate needs" \
  device fakeavd orchestrate a.b.test/androidx.test.runner.AndroidJUnitRunner
rm "$T/sdk/platform-tools/adb.badpath"
mkdir -p "$T/home/lsk/ws/lsktest/_in"; echo apk > "$T/home/lsk/ws/lsktest/_in/o.apk"
check "install queryable on API 34: --force-queryable" 0 "install --force-queryable -r -t -g" device fakeavd install _in/o.apk queryable
check "install without queryable: no --force-queryable" 0 "ok install -r -t -g" device fakeavd install _in/o.apk
check "install with another word refused"       2 "REFUSE usage: device <avd> install" device fakeavd install _in/o.apk -d
# S-4: adb installs a copy made following no link, in a folder of Lanstoke's, gone after the job
if grep -q "install -r -t -g $T/home/lsk/tmp/install-[0-9]*/o.apk" "$T/sdk/platform-tools/adb.calls" && ! ls -d "$T/home/lsk/tmp/install-"* >/dev/null 2>&1
then echo "PASS S-4: device install: adb installs a copy of the workspace's file, removed after"
else echo "FAIL S-4: device install's copy: $(grep -o 'install -r -t -g [^ ]*' "$T/sdk/platform-tools/adb.calls" | tail -1)"; fails=$((fails + 1)); fi
echo "another peer's" > "$T/victim-o.apk"; ln -s "$T/victim-o.apk" "$T/home/lsk/ws/lsktest/_in/link.apk"
mkdir -p "$T/home/lsk/ws/lsktest/_in/real"; echo apk > "$T/home/lsk/ws/lsktest/_in/real/r.apk"; ln -s real "$T/home/lsk/ws/lsktest/_in/ldir"
check "S-4: device install of an APK that is a link: refused" 2 "no such file in your workspace: _in/link.apk" device fakeavd install _in/link.apk
check "S-4: device install of an APK through a linked folder: refused" 2 "no such file in your workspace: _in/ldir/r.apk" \
  device fakeavd install _in/ldir/r.apk
mkdir -p "$T/home/lsk/ws/lsktest/_in/dir.apk"
check "S-4: device install of an APK that is a folder: refused, no failed job" 2 "no such file in your workspace: _in/dir.apk" \
  device fakeavd install _in/dir.apk
rmdir "$T/home/lsk/ws/lsktest/_in/dir.apk"
rm -rf "$T/home/lsk/ws/lsktest/_in/link.apk" "$T/home/lsk/ws/lsktest/_in/ldir" "$T/home/lsk/ws/lsktest/_in/real" "$T/victim-o.apk"
# I-1: which build: the installed file's sha256 in RESULT; the APKs an instrumentation runs, hashed before it runs
check "install: RESULT names the installed file's sha256" 0 \
  "RESULT device install pass exit=0 sha256=$(sha256sum < "$T/home/lsk/ws/lsktest/_in/o.apk" | cut -d' ' -f1)" \
  device fakeavd install _in/o.apk
# L-18: replace uninstalls the same app signed with another key for this session, then installs once more
touch "$T/sdk/platform-tools/adb.incompatible"
check "install over another key's app: fails without replace" 1 "RESULT device install fail exit=1" device fakeavd install _in/o.apk
check "install over another key's app without replace: a hint names the word" 1 \
  "hint: a.b on fakeavd is signed with another key: add replace to uninstall it" device fakeavd install _in/o.apk
check "install replace: the other key's app uninstalled for this session, installed again" 0 \
  "replace: a.b on fakeavd was signed with another key; uninstalled it for this session (the AVD boots -read-only: an app stored in it is back after avd stop): Success" \
  device fakeavd install _in/o.apk replace queryable
check "install replace: RESULT pass with the file's sha256" 0 "RESULT device install pass exit=0 sha256=" device fakeavd install _in/o.apk replace
touch "$T/sdk/platform-tools/adb.incompatible" "$T/sdk/platform-tools/adb.uninstall-missing"
check "install replace: the other key's app already gone (DELETE_FAILED_INTERNAL_ERROR, not listed): installed, pass" 0 \
  "replace: a.b on fakeavd was signed with another key and is no longer installed: nothing to uninstall" \
  device fakeavd install _in/o.apk replace
touch "$T/sdk/platform-tools/adb.incompatible" "$T/sdk/platform-tools/adb.listed"
out="$(J device fakeavd install _in/o.apk replace)"; rc=$?
if [[ $rc == 1 && "$out" == *"uninstalling it failed: Failure [DELETE_FAILED_INTERNAL_ERROR]"*"not installed again"*"RESULT device install fail exit=1"* ]]
then echo "PASS install replace: an uninstall that fails while the app is still listed: no second install, a failure"
else echo "FAIL install replace, uninstall fails while listed (exit $rc): $(tail -4 <<< "$out")"; fails=$((fails + 1)); fi
rm -f "$T/sdk/platform-tools/adb.listed" "$T/sdk/platform-tools/adb.uninstall-missing"
check "install replace twice refused"           2 "usage: device <avd> install <workspace-path.apk> [queryable] [replace]" \
  device fakeavd install _in/o.apk replace replace
rm -f "$T/sdk/platform-tools/adb.incompatible"; touch "$T/sdk/platform-tools/adb.uninstall-missing"
check "uninstall of a package that is not there: pass, said so" 0 "a.b is not installed on fakeavd: nothing to remove" device fakeavd uninstall a.b
touch "$T/sdk/platform-tools/adb.listed"
check "uninstall that fails while the package is listed: still a failure" 1 "RESULT device uninstall fail exit=1" device fakeavd uninstall a.b
rm -f "$T/sdk/platform-tools/adb.listed"; touch "$T/sdk/platform-tools/adb.fail"
check "uninstall on an AVD that does not answer: a failure, never 'not installed'" 1 "RESULT device uninstall fail exit=1" device fakeavd uninstall a.b
rm -f "$T/sdk/platform-tools/adb.fail" "$T/sdk/platform-tools/adb.uninstall-missing"
fsha() { printf 'apk:/data/app/~~Ab1-_==/%s-Zx9==/base.apk' "$1" | sha256sum | cut -d' ' -f1; }
out="$(J device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner)"
if [[ "$out" == *"tested builds, installed on fakeavd: a.b (0.0 MB) sha256=$(fsha a.b); a.b.test (0.0 MB) sha256=$(fsha a.b.test); shell uid=2000"$'\n'* \
      && "$out" == *"hashes: 2 files, "* && "$(grep '^RESULT' <<< "$out")" == *" sha256=$(fsha a.b | cut -c1-12),$(fsha a.b.test | cut -c1-12)" ]]
then echo "PASS instrument: the target app and the test APK, hashed in the guest, named before the run and in RESULT"
else echo "FAIL instrument hashes: $(grep -E '^(tested|hashes|RESULT)' <<< "$out")"; fails=$((fails + 1)); fi
touch "$T/sdk/platform-tools/adb.nosha"
check "instrument: a guest without sha256sum: hashed on this host" 1 "a.b (0.0 MB) sha256=$(fsha a.b);" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner
rm "$T/sdk/platform-tools/adb.nosha"; touch "$T/sdk/platform-tools/adb.nopkg"
check "instrument: packages not installed are named" 1 "tested builds, installed on fakeavd: a.b not installed; a.b.test not installed" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner
rm "$T/sdk/platform-tools/adb.nopkg"
# L-26: which shell the tests had: the tested builds line ends with adbd's user
touch "$T/sdk/platform-tools/adb.root"
check "L-26: tested builds ends with the shell's user: root" 1 "a.b.test (0.0 MB) sha256=$(fsha a.b.test); shell uid=0 root" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner
rm "$T/sdk/platform-tools/adb.root"; touch "$T/sdk/platform-tools/adb.idjunk"
check "L-26: an answer that is no uid: shell uid=?" 1 "a.b.test (0.0 MB) sha256=$(fsha a.b.test); shell uid=?" \
  device fakeavd orchestrate a.b.test/androidx.test.runner.AndroidJUnitRunner
rm "$T/sdk/platform-tools/adb.idjunk"
# D-3: a setup saved once (each line a device action, checked as device checks it), run in one job at avd start
FA="$T/sdk/platform-tools"
SW="$T/home/lsk/ws/lsktest"; mkdir -p "$SW/setupproj"; printf 'apk one' > "$SW/_in/s1.apk"; printf 'apk two' > "$SW/_in/s2.apk"
printf '%s\n' "# the session's setup" "install _in/s1.apk" "install _in/s2.apk queryable replace" "" \
  "shell settings put global lsk_test 1" "shell appops set a.b android:get_usage_stats allow" \
  "  shell pm grant a.b android.permission.CAMERA" "clear a.b" > "$SW/setupproj/lsk-setup.txt"
check "D-3: avd setup save checks a setup and keeps it" 0 \
  "setup e2e saved: 6 steps (install 2, shell 3, clear 1); avd start <avd> setup=e2e runs it" avd setup save e2e setupproj/lsk-setup.txt
if [[ -f "$T/home/lsk/setups/lsktest/e2e.json" && "$(stat -c %a "$T/home/lsk/setups/lsktest")" == 700 ]]
then echo "PASS D-3: the setup is kept in Lanstoke's home, out of the box's reach, under the CLIENT's name"
else echo "FAIL D-3: where the setup is kept: $(ls -la "$T/home/lsk/setups/lsktest" 2>&1)"; fails=$((fails + 1)); fi
badsetup() {  # badsetup <name> <line> <pattern>: a setup line that device refuses is refused at save, nothing kept
  printf '%s\n' "clear a.b" "$2" > "$SW/setupproj/bad.txt"
  check "D-3: a setup line device refuses is refused at save: $1" 2 "REFUSE setup bad: setupproj/bad.txt line 2$3" \
    avd setup save bad setupproj/bad.txt
}
badsetup "a shell command not listed"  "shell rm -rf /sdcard" " (shell rm -rf /sdcard): usage: device <avd> shell <cmd>"
badsetup "an install word device does not take" "install _in/s1.apk -d" " (install _in/s1.apk -d): usage: device <avd> install"
badsetup "a path out of the workspace" "install ../s1.apk" " (install ../s1.apk): bad path"
badsetup "a ; in a word" "shell input text;id" ": 'text;id' is no plain word"
badsetup "a quoted word" 'shell settings put global x "a"' ": '\"a\"' is no plain word"
badsetup "a job, not a step" "instrument a.b.test/androidx.test.runner.AndroidJUnitRunner" ": instrument is no setup step"
badsetup "reboot" "reboot" ": reboot is no setup step"
[[ ! -e "$T/home/lsk/setups/lsktest/bad.json" ]] || { echo "FAIL D-3: a refused setup was kept"; fails=$((fails + 1)); }
check "D-3: a setup file that is not in the workspace" 2 "no such file in your workspace: setupproj/none.txt" avd setup save x setupproj/none.txt
ln -s "$T/victim-setup.txt" "$SW/setupproj/link.txt"; echo "clear a.b" > "$T/victim-setup.txt"
check "D-3: a setup file that is a link is not read" 2 "no such file in your workspace: setupproj/link.txt" avd setup save x setupproj/link.txt
rm -f "$SW/setupproj/link.txt" "$T/victim-setup.txt"
S1="$(sha256sum < "$SW/_in/s1.apk" | cut -c1-12)"; S2="$(sha256sum < "$SW/_in/s2.apk" | cut -c1-12)"
out="$(J avd start fakeavd setup=e2e)"; rc=$?
if [[ $rc == 0 && "$out" == "ACK "*"-avd-start-"*" starting avd fakeavd"$'\n'"avd fakeavd already running as emulator-5554"$'\n'"RESULT device setup pass exit=0 e2e on fakeavd: 6 steps, 6 done, 0 skipped (installed already) sha256=$S1,$S2"$'\n'"RESULT "*"-avd-start-"*" pass avd start fakeavd as emulator-5554 setup e2e"$'\n'"detail: results in workspace _out/"* ]] \
   && grep -q "shell settings put global lsk_test 1$" "$FA/adb.calls" && grep -q "shell appops set a.b android:get_usage_stats allow$" "$FA/adb.calls" \
   && grep -q "shell pm grant a.b android.permission.CAMERA$" "$FA/adb.calls" && grep -q "install --force-queryable -r -t -g .*/s2.apk$" "$FA/adb.calls"
then echo "PASS D-3: avd start setup=e2e: every step in order, in this job, one line for the setup, then the job's RESULT (W-2)"
else echo "FAIL D-3: first setup run (exit $rc): $out"; fails=$((fails + 1)); fi
check "D-3: the same setup again: each APK whose sha256 is installed is skipped" 0 \
  "RESULT device setup pass exit=0 e2e on fakeavd: 6 steps, 4 done, 2 skipped (installed already) sha256=$S1,$S2" avd start fakeavd setup=e2e
[[ "$(grep -c 'install .*/s1\.apk$' "$FA/adb.calls")" == 1 ]] || { echo "FAIL D-3: s1.apk installed $(grep -c 'install .*/s1\.apk$' "$FA/adb.calls") times"; fails=$((fails + 1)); }
printf 'apk one, built again' > "$SW/_in/s1.apk"
check "D-3: an APK built again is installed again, the other one still skipped" 0 \
  "6 steps, 5 done, 1 skipped (installed already) sha256=$(sha256sum < "$SW/_in/s1.apk" | cut -c1-12),$S2" avd start fakeavd setup=e2e
out="$(HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=otherpeer python3 -I "$JOB" avd start fakeavd setup=e2e 2>&1)"; rc=$?
if [[ $rc == 2 && "$out" == "REFUSE no setup e2e of yours on "*"; avd setup save <name> <workspace-file> saves one" ]]
then echo "PASS D-3: another CLIENT's setup is not visible (refused before the AVD is looked at)"
else echo "FAIL D-3: another CLIENT's setup (exit $rc): $out"; fails=$((fails + 1)); fi
check "D-3: an unknown setup names yours" 2 "REFUSE no setup nosuch of yours on " avd start fakeavd setup=nosuch
check "D-3: ... yours, by name" 2 "; yours: e2e" avd start fakeavd setup=nosuch
check "D-3: setup= twice refused" 2 "usage: avd start <avd> [gpu=swiftshader_indirect|swiftshader] [setup=<name>]" \
  avd start fakeavd setup=e2e setup=e2e
check "D-3: gpu= and setup= together" 0 "RESULT device setup pass exit=0 e2e on fakeavd" avd start fakeavd gpu=swiftshader_indirect setup=e2e
printf '%s\n' "install _in/s1.apk" "uninstall fake.s1" "install _in/s1.apk" > "$SW/setupproj/again.txt"
J avd setup save again setupproj/again.txt > /dev/null
check "D-3: an APK uninstalled by an earlier step is installed again" 0 "3 steps, 2 done, 1 skipped (installed already)" \
  avd start fakeavd setup=again
printf '%s\n' "shell settings put global lsk_a 1" "install _in/missing.apk" "clear a.b" > "$SW/setupproj/fails.txt"
check "D-3: a setup whose file is gone at run time saves" 0 "setup fails saved: 3 steps" avd setup save fails setupproj/fails.txt
before="$(grep -c 'shell pm clear a.b$' "$FA/adb.calls")"
check "D-3: a failing step stops the rest and names itself, in one line" 1 \
  "RESULT device setup fail exit=1 fails on fakeavd: step 2 of 3 (line 2: install _in/missing.apk) failed: no such file in your workspace: _in/missing.apk (or a link, or no regular file); 1 done and 0 skipped before it, the rest not run" \
  avd start fakeavd setup=fails
check "W-2: a failing setup: the avd start job fails too" 1 " fail avd start fakeavd as emulator-5554 setup fails" avd start fakeavd setup=fails
[[ "$(grep -c 'shell pm clear a.b$' "$FA/adb.calls")" == "$before" ]] || { echo "FAIL D-3: a step after the failed one ran"; fails=$((fails + 1)); }
check "D-3: avd list names your setups" 0 "your setups: again (3 steps), e2e (6 steps), fails (3 steps) (avd start <avd> setup=<name>)" avd list
check "D-3: avd setup save with a name that is no plain name" 2 "usage: avd setup save <name> <workspace-file>" \
  avd setup save ../x setupproj/lsk-setup.txt

# D-7: dismiss-dialogs: a system "isn't responding" dialog, found in the guest's own UI dump, closed with its Wait button
touch "$FA/adb.anrui"
check "D-7: dismiss-dialogs taps Wait on System UI's dialog and names it" 0 \
  "dismissed: System UI isn't responding (tapped Wait)"$'\n'"RESULT device dismiss-dialogs pass exit=0" device fakeavd dismiss-dialogs
taps="$(grep -c 'shell input tap ' "$FA/adb.calls")"
if [[ ! -e "$FA/adb.anrui" ]] && grep -q 'shell input tap 540 1300$' "$FA/adb.calls"; then echo "PASS D-7: the tap is at the Wait button's middle, from the dump's bounds"
else echo "FAIL D-7: the tap: $(grep 'input tap' "$FA/adb.calls" | tail -1)"; fails=$((fails + 1)); fi
check "D-7: no system dialog: an app's own 'not responding' text and Wait button are left alone" 0 \
  "no 'not responding' dialog on fakeavd"$'\n'"RESULT device dismiss-dialogs pass exit=0" device fakeavd dismiss-dialogs
[[ "$(grep -c 'shell input tap ' "$FA/adb.calls")" == "$taps" ]] || { echo "FAIL D-7: an app's button was tapped"; fails=$((fails + 1)); }
touch "$FA/adb.anrui" "$FA/adb.anrstuck"
check "D-7: a dialog that stays: fail, named" 1 "still there after 3 taps: System UI isn't responding (tapped: " device fakeavd dismiss-dialogs
rm -f "$FA/adb.anrui" "$FA/adb.anrstuck"; touch "$FA/adb.uifail" "$FA/adb.anr"
check "D-7: no dump (a UI never idle): the window with the focus names it; closed by the broadcast" 0 \
  "dismissed: a 'not responding' dialog of com.android.systemui (no screen dump: ERROR: could not get idle state.; CLOSE_SYSTEM_DIALOGS, HOME)" \
  device fakeavd dismiss-dialogs
rm -f "$FA/adb.anr"
check "D-7: no dump and no such dialog with the focus: pass, said so" 0 "no 'not responding' dialog has the focus on fakeavd" device fakeavd dismiss-dialogs
rm -f "$FA/adb.uifail"
check "D-7: dismiss-dialogs takes no words" 2 "REFUSE device actions:" device fakeavd dismiss-dialogs now

# D-13: root for instrument and orchestrate: adb root for this run only, judged by the shell's uid, adbd back after
out="$(J device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner class=a.B#m root)"; rc=$?
if [[ $rc == 1 && "$out" == *"a.b.test (0.0 MB) sha256=$(fsha a.b.test); shell uid=0 root"$'\n'*"root: adbd on fakeavd back to non-root (shell uid=2000)"$'\n'*"RESULT "* \
      && ! -e "$FA/adb.root" && ! -e "$T/home/lsk/emus/fakeavd.root" ]] && grep -q '^ADB -s emulator-5554 root$' "$FA/adb.calls" \
      && grep -q '^ADB -s emulator-5554 unroot$' "$FA/adb.calls" && grep -q 'am instrument -w -r -e class a.B#m a.b.test/' "$FA/adb.calls"
then echo "PASS D-13: instrument root: tested builds reads uid=0 root, adbd back to non-root before RESULT, root no -e word"
else echo "FAIL D-13: instrument root (exit $rc): $(grep -E '^(tested|root|RESULT)' <<< "$out")"; fails=$((fails + 1)); fi
check "D-13: orchestrate root: the same" 1 "; shell uid=0 root" device fakeavd orchestrate a.b.test/androidx.test.runner.AndroidJUnitRunner root
check "D-13: root twice is refused" 2 "bad instrumentation argument: root" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner root root
touch "$FA/adb.noroot"
out="$(J device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner root)"; rc=$?
if [[ $rc == 2 && "$out" == *"REFUSE root: adbd on fakeavd does not run as root after adb root (shell uid=2000; adb said: adbd cannot run as root in production builds): its image does not allow it (a google_apis image does)"$'\n'* \
      && "$out" != *"tested builds"* && ! -e "$T/home/lsk/emus/fakeavd.root" ]] \
   && awk '/ root$/ {r = NR} / unroot$/ {u = NR} END {exit !(u > r)}' "$FA/adb.calls"
then echo "PASS D-13: an image whose adb refuses root (adb exit 0 all the same): refused by the shell's uid, before the run"
else echo "FAIL D-13: root refused (exit $rc): $(tail -3 <<< "$out")"; fails=$((fails + 1)); fi
rm -f "$FA/adb.noroot"
sed -i 's|google_apis/x86_64|google_apis_playstore/x86_64|' "$T/avdhome/fakeavd.avd/config.ini"
before="$(grep -c ' root$' "$FA/adb.calls")"
check "D-13: root on a Play Store image: refused before any adb root" 2 "REFUSE root: avd fakeavd has a Google Play image" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner root
[[ "$(grep -c ' root$' "$FA/adb.calls")" == "$before" ]] || { echo "FAIL D-13: adb root was sent to a Play Store image"; fails=$((fails + 1)); }
sed -i 's|google_apis_playstore/x86_64|google_apis/x86_64|' "$T/avdhome/fakeavd.avd/config.ini"
# whatever ends the job: a cancel (SIGTERM) in the middle of the run; meanwhile no other job uses the AVD
touch "$FA/adb.slow"
env HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I "$JOB" device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner root > "$T/root.out" 2>&1 & JPID=$!
for _ in $(seq 100); do [[ -s "$FA/adb.slowpid" ]] && break; sleep 0.1; done
check "D-13: while a run with root goes on, another job on that AVD is refused" 2 "busy: avd fakeavd runs tests with root (job " \
  device fakeavd tap 10 20
check "D-13: ... and a setup or start of that AVD too" 2 "busy: avd fakeavd runs tests with root" avd start fakeavd
kill -TERM "$JPID"; wait "$JPID"; rc=$?; kill "$(cat "$FA/adb.slowpid")" 2>/dev/null; rm -f "$FA/adb.slowpid"
if [[ $rc == 130 && "$(cat "$T/root.out")" == *"root: adbd on fakeavd back to non-root (shell uid=2000)"$'\n'"RESULT "*" aborted cancelled"* \
      && ! -e "$FA/adb.root" && ! -e "$T/home/lsk/emus/fakeavd.root" ]]
then echo "PASS D-13: a run with root cancelled in the middle: adbd back to non-root before its RESULT"
else echo "FAIL D-13: cancelled run with root (exit $rc): $(tail -3 "$T/root.out")"; fails=$((fails + 1)); fi
# a run killed outright (SIGKILL) leaves its mark: the next job on that AVD puts adbd back first
env HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I "$JOB" device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner root > "$T/root.out" 2>&1 & JPID=$!
for _ in $(seq 100); do [[ -s "$FA/adb.slowpid" ]] && break; sleep 0.1; done
kill -KILL "$JPID"; wait "$JPID" 2>/dev/null; kill "$(cat "$FA/adb.slowpid")" 2>/dev/null; rm -f "$FA/adb.slowpid" "$FA/adb.slow"
# its record still reads running (jobs lists it as died): marked so, out of the way of the checks that pick a running job
python3 -I -c 'import glob, json, sys
for f in glob.glob(sys.argv[1] + "/*.json"):
    d = json.load(open(f))
    if d["status"] == "running" and d["pid"] == int(sys.argv[2]):
        d["status"] = "died"; json.dump(d, open(f, "w"))' "$T/home/lsk/jobs" "$JPID"
if [[ -e "$FA/adb.root" && -e "$T/home/lsk/emus/fakeavd.root" ]]
then check "D-13: after a run with root was killed, the next job puts adbd back, then runs" 0 \
       "root: adbd on fakeavd back to non-root (shell uid=2000) (a run with root had ended without putting it back)" device fakeavd tap 10 20
     [[ ! -e "$FA/adb.root" && ! -e "$T/home/lsk/emus/fakeavd.root" ]] || { echo "FAIL D-13: adbd left root after the killed run"; fails=$((fails + 1)); }
else echo "FAIL D-13: a killed run with root left no mark ($(ls "$T/home/lsk/emus"))"; fails=$((fails + 1)); fi
# M-8: a run of one session (m8a) on an AVD: another's (m8b) avd stop of it is refused; its cancel with any-owner ends
# it, and the note beside the run's record says who did, also after its own end wrote it (jobs, state)
touch "$FA/adb.slow"
env HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I "$JOB" device owner=m8a fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner \
  > "$T/m8c.out" 2>&1 & JPID=$!
for _ in $(seq 100); do [[ -s "$FA/adb.slowpid" ]] && break; sleep 0.1; done
id="$(sed -n 's/^ACK \([0-9]*-[0-9]*-instrument-[0-9]*\) .*/\1/p' "$T/m8c.out" | head -1)"
st="$(J avd owner=m8b stop fakeavd)"; src=$?
J cancel owner=m8b "$id" any-owner >/dev/null
wait "$JPID"; rc=$?; kill "$(cat "$FA/adb.slowpid")" 2>/dev/null; rm -f "$FA/adb.slowpid" "$FA/adb.slow"
note="cancel by owner=m8b (any-owner)"
rec="$(cat "$T/home/lsk/jobs/$id.json" 2>/dev/null)"; jl="$(J jobs | grep "^$id ")"; sl="$(J state "$id" | grep "^job $id ")"
side="$(cat "$T/home/lsk/jobs/$id.stopped_by" 2>/dev/null)"
if [[ -n "$id" && $src == 2 && "$st" == "REFUSE avd fakeavd is in use by owner=m8a of this CLIENT (job $id running, started "*"); to stop it anyway: avd stop fakeavd any-owner" \
      && $rc == 130 && "$rec" == *'"status": "aborted"'* && "$side" == "$note" \
      && "$jl" == *" owner=m8a  $note; cancelled" && "$sl" == *" owner=m8a; $note; cancelled" ]]
then echo "PASS M-8: avd stop under another session's run refused; its cancel with any-owner: the note beside the run's record, jobs and state say who"
else echo "FAIL M-8: any-owner cancel of a run (exit $src $rc): $st / $jl / $sl"; fails=$((fails + 1)); fi
# an unroot that does not take: the AVD is stopped (a boot starts adbd as non-root); an AVD of its own for that
mkdir -p "$T/avdhome/rootavd.avd"; printf 'path=%s\n' "$T/avdhome/rootavd.avd" > "$T/avdhome/rootavd.ini"
cp "$T/avdhome/fakeavd.avd/config.ini" "$T/avdhome/rootavd.avd/config.ini"
sleep 600 & RPID=$!; echo "$RPID" > "$T/sdk/emulator/emulator.pid"
read -r BOOT RTICKS < <(stamp "$RPID")         # a state as avd start writes it (S-5): pid, this boot, start ticks
printf '{"avd":"rootavd","peer":"lsktest","pid":%s,"boot_id":"%s","ticks":%s,"port":5556,"serial":"emulator-5556","started":0,"last_used":0}' \
  "$RPID" "$BOOT" "$RTICKS" > "$T/home/lsk/emus/rootavd.json"
touch "$FA/adb.stuckroot"
check "D-13: adbd still root after adb unroot: Lanstoke stops the AVD" 1 \
  "root: adbd on rootavd did not go back to non-root after adb unroot; Lanstoke stopped rootavd" \
  device rootavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner root
if [[ ! -e "$T/home/lsk/emus/rootavd.json" && ! -e "$T/home/lsk/emus/rootavd.root" ]] \
   && grep -q "adbd did not go back to non-root" "$T/home/lsk/emus/stopped/rootavd.json"
then echo "PASS D-13: the stopped AVD's record says why"
else echo "FAIL D-13: stuck root: $(ls "$T/home/lsk/emus")"; fails=$((fails + 1)); fi
kill "$RPID" 2>/dev/null; rm -rf "$FA/adb.stuckroot" "$FA/adb.root" "$T/sdk/emulator/emulator.pid" "$T/avdhome/rootavd.avd" \
  "$T/avdhome/rootavd.ini" "$T/home/lsk/emus/stopped/rootavd.json"

check "shell runs a listed command"             0 "set-pin 1234" device fakeavd shell locksettings set-pin 1234
check "shell refuses an unlisted command"       2 "REFUSE" device fakeavd shell rm -rf /sdcard
check "shell refuses a ; word"                  2 "REFUSE" device fakeavd shell input 'text;id'
check "shell refuses a word naming a host descriptor (adb's localfilesystem:)" 2 "plain words only" \
  device fakeavd shell ls localfilesystem:/proc/self/fd/3
check "shell refuses a word naming a host descriptor (/proc/self/fd)" 2 "plain words only" \
  device fakeavd shell cat /proc/self/fd/3
check "instrument refuses a value naming a host descriptor" 2 "REFUSE bad instrumentation argument" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner x=localfilesystem:/proc/self/fd/3
check "finger 3 touches and lifts"               0 "finger remove" device fakeavd finger 3
check "finger 11 refused"                       2 "REFUSE" device fakeavd finger 11
check "reboot waits for boot"                   0 "rebooted" device fakeavd reboot
check "pull from /sdcard"                       0 "pulled/" device fakeavd pull /sdcard/Download/probe.txt
check "pull from /etc refused"                  2 "REFUSE" device fakeavd pull /etc/passwd
check "pull through .. refused"                 2 "REFUSE" device fakeavd pull /sdcard/../data
# S-4: _out planted as a link to a folder outside the workspace: Lanstoke replaces the link by a folder, never writes there
WSL="$T/home/lsk/ws/lsktest"; mv "$WSL/_out" "$WSL/_out.keep"; mkdir -p "$T/elsewhere"; ln -s "$T/elsewhere" "$WSL/_out"
check "S-4: _out planted as a link: the pull still answers" 0 "pulled/" device fakeavd pull /sdcard/Download/probe.txt
if [[ -z "$(ls -A "$T/elsewhere")" && -d "$WSL/_out" && ! -L "$WSL/_out" && -z "$(ls -A "$T/home/lsk/tmp")" ]] \
   && compgen -G "$WSL/_out/*/pulled/file.txt" >/dev/null && compgen -G "$WSL/_out/*/job.log" >/dev/null
then echo "PASS S-4: nothing written through the link; the pulled file and job.log in a real _out; Lanstoke's pull folder gone"
else echo "FAIL S-4 _out link: elsewhere=[$(ls -A "$T/elsewhere")] tmp=[$(ls -A "$T/home/lsk/tmp")] $(ls -la "$WSL" | grep _out)"; fails=$((fails + 1)); fi
cp -a "$WSL/_out/." "$WSL/_out.keep/"; rm -rf "$WSL/_out"; mv "$WSL/_out.keep" "$WSL/_out"
check "logcat crash buffer"                     0 "FATAL EXCEPTION" device fakeavd logcat 100 crash
check "logcat filter specs"                     0 "MyApp:D *:S" device fakeavd logcat 100 MyApp:D '*:S'
check "logcat bad filter refused"               2 "REFUSE" device fakeavd logcat 'x;y'
check "logcat-clear"                            0 "-b all -c" device fakeavd logcat-clear
check "logcat-size 16M"                         0 "logcat -G 16M" device fakeavd logcat-size 16M
check "logcat-size 512M refused"                2 "REFUSE usage: device <avd> logcat-size" device fakeavd logcat-size 512M
check "logcat-size 32K refused"                 2 "REFUSE" device fakeavd logcat-size 32K
check "logcat-size without a unit refused"      2 "REFUSE" device fakeavd logcat-size 16
check "clear-outputs removes TestStorage's outputs only" 0 "shell rm -rf /sdcard/googletest/test_outputfiles" device fakeavd clear-outputs
check "clear-outputs takes no path"             2 "REFUSE" device fakeavd clear-outputs /sdcard
check "avd log"                                 0 "(no emulator log)" avd log fakeavd 5
check "avd list: the AVD's system image and revision; when its idle stop comes (M-11: used a moment ago)" 0 "fakeavd  running emulator-5554 peer=lsktest gpu=swiftshader_indirect stops-in=60m  image android-36/google_apis/x86_64 r7" avd list
check "avd list: the emulator's version"        0 "emulator 37.3.10" avd list
mkdir -p "$T/sdk/ndk/28.2.13676358" "$T/sdk/cmake/3.31.6"
for d in ndk/28.2.13676358 cmake/3.31.6; do echo "Pkg.Revision=${d#*/}" > "$T/sdk/$d/source.properties"; done
check "status: the sdk line lists the NDK and CMake" 0 "ndk: 28.2.13676358  cmake: 3.31.6" status
check "status: one capacity line"               0 "capacity: cpus $NCPU  load " status
check "status: the capacity line ends with what can start now" 0 "running (a new one needs 2560 MB or more: avd list)  can start now: gradle 1, emulators 1" status
check "status: the emulator's version and GPU mode" 0 "emulator: 37.3.10; AVDs start headless" status
check "avd start gpu=host refused"              2 "REFUSE usage: avd start <avd> [gpu=" avd start fakeavd gpu=host
check "avd start: running with another GPU mode refused" 2 "runs with gpu=swiftshader_indirect; avd stop fakeavd first" \
  avd start fakeavd gpu=swiftshader
check "avd start: running with the GPU mode asked: reused" 0 "already running" avd start fakeavd gpu=swiftshader_indirect
check "help names the checkout's commit"        0 "lsk-server commit " help
# a failed action exits non-zero (the CLIENT reads the RESULT line; a local caller the exit code)
check "tap passes"                              0 "RESULT device tap pass exit=0" device fakeavd tap 10 20
check "sdk install passes (a job of its own, W-2)" 0 "-sdk-install-" sdk install platforms/android-36
check "sdk install passes: its RESULT line"     0 " pass sdk install platforms/android-36" sdk install platforms/android-36
check "sdk install fails -> 1"                  1 " fail sdk install platforms/android-99" sdk install platforms/android-99
check "sdk install: 'not found' with exit 0 -> 1" 1 " fail sdk install platforms/android-98" sdk install platforms/android-98
# device screenshot saves only a PNG (its signature, then more): a capture that is none is taken again at once and
# said; a second one that is none fails the job and saves nothing. Its pixels are never judged
shots() { grep -c 'exec-out screencap -p' "$T/sdk/platform-tools/adb.calls"; }
outdir() { echo "$T/home/lsk/ws/lsktest/_out/$(grep -o '^RESULT [^ ]*' <<< "$1" | cut -d' ' -f2)"; }
n0="$(shots)"; out="$(J device fakeavd screenshot)"; rc=$?
if [[ $rc == 0 && "$out" == *"/screen.png (16 bytes)"$'\n'"RESULT "*" pass exit=0"* && "$out" != *"taken again"* \
      && "$(shots)" == $((n0 + 1)) ]] && cmp -s <(printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR') "$(outdir "$out")/screen.png"
then echo "PASS screenshot: a PNG, saved as it came, one capture"
else echo "FAIL screenshot of a PNG (exit $rc, $(($(shots) - n0)) captures): $out"; fails=$((fails + 1)); fi
touch "$T/sdk/platform-tools/adb.shotempty"; n0="$(shots)"; out="$(J device fakeavd screenshot)"; rc=$?
if [[ $rc == 0 && "$out" == *"screenshot: the first capture was not an image; taken again"$'\n'"saved _out/"*"/screen.png (16 bytes)"* \
      && "$out" == *" pass exit=0"* && "$(shots)" == $((n0 + 2)) ]] && cmp -s <(printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR') "$(outdir "$out")/screen.png"
then echo "PASS screenshot: an empty capture is taken again once, said, and the PNG saved"
else echo "FAIL screenshot taken again (exit $rc, $(($(shots) - n0)) captures): $out"; fails=$((fails + 1)); fi
touch "$T/sdk/platform-tools/adb.shotnone"; n0="$(shots)"; out="$(J device fakeavd screenshot)"; rc=$?
if [[ $rc == 1 && "$out" == *"taken again"$'\n'"screenshot: the second capture was not an image either (0 bytes, adb exit 0); no screen.png saved"$'\n'"RESULT "*" fail exit=1"* \
      && "$(shots)" == $((n0 + 2)) && ! -e "$(outdir "$out")/screen.png" ]]
then echo "PASS screenshot: no image twice: a failure, no file, never a pass"
else echo "FAIL screenshot without an image (exit $rc, $(($(shots) - n0)) captures): $out"; fails=$((fails + 1)); fi
rm -f "$T/sdk/platform-tools/adb.shotnone"
touch "$T/sdk/platform-tools/adb.fail"
check "tap fails -> 1"                          1 "RESULT device tap fail exit=1" device fakeavd tap 10 20
check "screenshot fails -> 1"                   1 " fail exit=1" device fakeavd screenshot
check "screenshot fails: what adb said, no file" 1 "(22 bytes, adb exit 1: error: device offline); no screen.png saved" device fakeavd screenshot
check "pull fails -> 1"                         1 " fail exit=1" device fakeavd pull /sdcard/Download/probe.txt
rm "$T/sdk/platform-tools/adb.fail"
# A caller that goes away mid-job (client dropped, server restarted): the job still ends and saves its outputs.
J device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner class=a.B#m | head -c 1 >/dev/null
sleep 1
last="$(ls -t "$T/home/lsk/jobs" | grep -m1 '\.json$')"     # its record (its .changes ends after it)
if grep -q '"status": "fail"' "$T/home/lsk/jobs/$last" && [[ -f "$T/home/lsk/ws/lsktest/_out/${last%.json}/job.log" ]]
then echo "PASS a job whose caller went away still ends, with job.log"
else echo "FAIL a job whose caller went away: $(cat "$T/home/lsk/jobs/$last")"; fails=$((fails + 1)); fi

# lsk-server.sh: read-only commands never create ~/lsk (a host cleaned by install.sh clean stays clean)
mkdir -p "$T/fresh"
for c in status stop; do
  out="$(env -u LSK_HOME HOME="$T/fresh" LSK_CONF="$T/none.conf" bash "$(dirname "$JOB")/lsk-server.sh" "$c" 2>&1)"
  if [[ "$out" == "not running" && ! -e "$T/fresh/lsk" ]]; then echo "PASS lsk-server.sh $c on a clean host creates nothing"
  else echo "FAIL lsk-server.sh $c: '$out', ~/lsk $( [[ -e "$T/fresh/lsk" ]] && echo created || echo absent)"; fails=$((fails + 1)); fi
done

# Local use (the holders tool). Its default path is under $HOME, here the temp home, so the
# machine's real tool is never called. First without a tool, then with a fake that logs each call.
check "status: local use not checked without a holders tool" 0 "NOT checked: no holders tool" status
cp "$T/local.conf" "$T/lsk.conf.base"
cat > "$T/fakehold" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
echo "HOLD $* sid=[${CLAUDE_CODE_SESSION_ID:-}${HOLD_SESSION_ID:-}${CLAUDE_PID:-}${HOLDERS_DIR:-}]" >> "$d/hold.calls"
[[ -e "$d/hold.fail" ]] && exit 3
f="$d/busy-${2//[^A-Za-z0-9]/_}"; [[ -e "$f" ]] && cat "$f"
exit 0
EOF
chmod +x "$T/fakehold"
printf 'LSK_HOLD=%s\n' "$T/fakehold" >> "$T/local.conf"
check "status: local use checked with the tool"  0 "checked with $T/fakehold" status
cp "$T/local.conf" "$T/local.keep"; printf '# a later line wins; blanks around = are fine\nLSK_HOLD = off\n' >> "$T/local.conf"
check "lsk.local.conf: LSK_HOLD=off turns it off" 0 "NOT checked (LSK_HOLD=off)" status
cp "$T/local.keep" "$T/local.conf"
: > "$T/hold.calls"
check "avd Lanstoke already runs: reused"            0 "already running" avd start fakeavd
if [[ ! -s "$T/hold.calls" ]]; then echo "PASS holders tool not asked for an AVD Lanstoke runs itself"
else echo "FAIL holders tool asked for Lanstoke's own AVD: $(cat "$T/hold.calls")"; fails=$((fails + 1)); fi
printf 'avd:localavd|unknown||/home/u/LocalProj|emulator qemu pid 42 on emulator-5556\n' > "$T/busy-avd_localavd"
: > "$T/sdk/emulator/emulator.calls"
out="$(HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
       LSK_PEER=local python3 -I "$JOB" avd start localavd 2>&1)"
[[ "$out" == *"busy: $(hostname)/avd:localavd in local use: emulator qemu pid 42 on emulator-5556 (no Claude session, project LocalProj)"* ]] \
  && echo "PASS avd in local use: this host's user reads what holds it in full" \
  || { echo "FAIL avd in local use as local: $out"; fails=$((fails + 1)); }
check "avd in local use: refused; a CLIENT reads only the kind (S-8)" 2 "busy: $(hostname)/avd:localavd in local use: an emulator of this host's user" \
  avd start localavd
if ! grep -q -- "-avd localavd" "$T/sdk/emulator/emulator.calls"; then echo "PASS a refused AVD is never launched"
else echo "FAIL a refused AVD was launched"; fails=$((fails + 1)); fi
out="$(CLAUDE_CODE_SESSION_ID=leak HOLD_SESSION_ID=leak CLAUDE_PID=1 HOLDERS_DIR=/leak J avd start localavd)"
if grep -q "sid=\[\]" "$T/hold.calls" && ! grep -q leak "$T/hold.calls"; then echo "PASS session variables never reach the holders tool"
else echo "FAIL session variables reached the holders tool: $(tail -1 "$T/hold.calls")"; fails=$((fails + 1)); fi
rm "$T/busy-avd_localavd"
# a local emulator's port is taken: the first free one from 5556 (a smoke running at the same time may hold some), its
# number in lport once it listens; Lanstoke's own fake emulator holds 5554
python3 -I -c 'import os, socket, sys, time
for port in range(5556, 5586, 2):
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        s.bind(("127.0.0.1", port)); s.listen(); break
    except OSError:
        s.close()
else:
    sys.exit(1)
open(sys.argv[1] + ".new", "w").write(str(port)); os.rename(sys.argv[1] + ".new", sys.argv[1]); time.sleep(60)' "$T/lport" \
  2>/dev/null & LPID=$!
for _ in $(seq 1 100); do [[ -s "$T/lport" ]] && break; sleep 0.05; done; LP="$(cat "$T/lport" 2>/dev/null)"
: > "$T/sdk/emulator/emulator.calls"
# the fake emulator exits at once; whether Lanstoke sees it exit or boot first is a race, both are fine
out="$(J avd start localavd)"; rc=$?
if [[ "$out" == *"starting avd localavd"* && ( "$rc" == 0 || "$rc" == 2 ) ]]; then echo "PASS free AVD goes on to launch"
else echo "FAIL free AVD goes on to launch (exit $rc)"; echo "$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
kill "$LPID" 2>/dev/null
if [[ -n "$LP" ]] && grep -q -- "-avd localavd -port " "$T/sdk/emulator/emulator.calls" \
   && ! grep -qE -- "-port (5554|$LP) " "$T/sdk/emulator/emulator.calls"
then echo "PASS a new emulator skips ports in use ($(grep -oE -- '-port [0-9]+' "$T/sdk/emulator/emulator.calls"))"
else echo "FAIL emulator port (the local one: ${LP:-none taken}): $(cat "$T/sdk/emulator/emulator.calls")"; fails=$((fails + 1)); fi
: > "$T/sdk/emulator/emulator.calls"; J avd start localavd gpu=swiftshader >/dev/null
if grep -q -- "-avd localavd .*-gpu swiftshader -read-only" "$T/sdk/emulator/emulator.calls"; then echo "PASS avd start gpu=swiftshader launches with it"
else echo "FAIL avd start gpu=swiftshader: $(cat "$T/sdk/emulator/emulator.calls")"; fails=$((fails + 1)); fi
touch "$T/hold.fail"
check "holders tool failing: refused"           2 "cannot check local use of avd:localavd" avd start localavd
rm "$T/hold.fail"
# avd wipe: only an AVD the owner lists in LSK_WIPE_AVDS (lsk.local.conf), never one an emulator runs
: > "$T/sdk/emulator/emulator.calls"
check "avd wipe: none listed: refused"          2 "may not be changed by avd wipe from a CLIENT: $(hostname)'s user lists the AVDs that may in LSK_WIPE_AVDS (lsk.local.conf); none are listed" \
  avd wipe localavd
check "status: no AVD may be wiped"             0 "a CLIENT may wipe (avd wipe): none" status
printf 'LSK_WIPE_AVDS=fakeavd\n' >> "$T/local.conf"
check "avd wipe: an AVD not listed refused"     2 "avd localavd may not be changed by avd wipe from a CLIENT" avd wipe localavd
# M-6: avd wipe is a job: a refusal after its word is taken ends its record (aborted refused:), which jobs lists
out="$(J avd wipe localavd)"; rc=$?
wid="$(sed -n 's/^RESULT \([0-9]*-[0-9]*-avd-wipe-[0-9]*\) aborted refused: .*/\1/p' <<<"$out")"
if [[ $rc == 2 && -n "$wid" && "$out" == "REFUSE avd localavd may not be changed by avd wipe"*$'\n'"RESULT $wid aborted refused: avd localavd may not"*$'\n'"detail: results in workspace _out/$wid/"* ]] \
   && J jobs | grep -q "^$wid  aborted  lsktest    avd wipe localavd  refused: avd localavd may not"
then echo "PASS M-6: avd wipe is a job: its refusal is its record's RESULT (aborted refused:), and jobs lists it"
else echo "FAIL M-6: avd wipe's record (exit $rc, id '$wid'): $out"; fails=$((fails + 1)); fi
printf '# a later line wins\nLSK_WIPE_AVDS = fakeavd, localavd\n' >> "$T/local.conf"
check "avd list: the AVDs that may be wiped"    0 "localavd  stopped  disk 0.0 GB (never booted)  needs 2560 MB to run (RAM 2560: the emulator's least)  wipe allowed" avd list
check "status: the AVDs that may be wiped"      0 "a CLIENT may wipe (avd wipe): fakeavd localavd" status
check "avd wipe: an AVD running for me refused" 2 "avd fakeavd is running for you: avd stop fakeavd first" avd wipe fakeavd
# M-8 with M-6: the AVD jobs' records carry the session's label, as every job's does, and the AVD they are on
out="$(J avd owner=m6own start fakeavd)"; rc=$?
sid="$(sed -n 's/^ACK \([0-9]*-[0-9]*-avd-start-[0-9]*\) starting avd fakeavd$/\1/p' <<<"$out")"
out2="$(J avd owner=m6own wipe fakeavd)"; rc2=$?
wid2="$(sed -n 's/^RESULT \([0-9]*-[0-9]*-avd-wipe-[0-9]*\) aborted refused: avd fakeavd is running for you.*/\1/p' <<<"$out2")"
if [[ $rc == 0 && $rc2 == 2 && -n "$sid" && -n "$wid2" ]] && python3 -I - "$T/home/lsk/jobs" "$sid" "$wid2" <<'EOF'
import json, sys
a, b = (json.load(open(f"{sys.argv[1]}/{i}.json")) for i in sys.argv[2:4])
sys.exit(0 if [(d.get("owner"), d.get("avd"), d.get("status")) for d in (a, b)]
         == [("m6own", "fakeavd", "pass"), ("m6own", "fakeavd", "aborted")] else 1)
EOF
then echo "PASS M-8, M-6: avd start's and avd wipe's records carry the session's label and their AVD"
else echo "FAIL M-8, M-6: the AVD jobs' records (exit $rc $rc2, ids '$sid' '$wid2'): $out / $out2"; fails=$((fails + 1)); fi
out="$(HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
      LSK_PEER=otherpeer python3 -I "$JOB" avd wipe fakeavd 2>&1)"; rc=$?
if [[ $rc == 2 && "$out" == *"busy: $(hostname)/avd:fakeavd in use by another CLIENT"* && "$out" != *lsktest* ]]
then echo "PASS avd wipe: an AVD running for another CLIENT refused, that CLIENT not named (S-8)"
else echo "FAIL avd wipe for another CLIENT's AVD (exit $rc): $out"; fails=$((fails + 1)); fi
# S-8: another CLIENT's AVD in status: counted, never its name, serial or CLIENT; the owner's own view and this host's user's
out="$(HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
      LSK_PEER=otherpeer python3 -I "$JOB" status 2>&1)"
if [[ "$out" == *"other CLIENTs: 1 AVD running, 0 locks held"* && "$out" != *emulator-5554* && "$out" != *lsktest* ]]
then echo "PASS S-8: status: another CLIENT's running AVD only counted"
else echo "FAIL S-8: status as another CLIENT: $(grep -E 'emulator|other CLIENTs|lsktest' <<<"$out")"; fails=$((fails + 1)); fi
check "S-8: status: the CLIENT's own AVD in full"   0 "emulator: fakeavd emulator-5554 peer=lsktest" status
check "S-8: status: no other CLIENT's work counted" 0 "other CLIENTs: 0 AVDs running, 0 locks held" status
check "S-10: status: with LSK_NETWORK=shared the reach barrier holds only partly, and says what is open" 0 \
  "reach barrier: PARTLY (LSK_NETWORK=shared: a box's view of this host's files is audited at its start, but boxes and AVDs share this host's network" status
out="$(HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
      LSK_PEER=local python3 -I "$JOB" status 2>&1)"
if [[ "$out" == *"emulator: fakeavd emulator-5554 peer=lsktest"* && "$out" != *"other CLIENTs:"* ]]
then echo "PASS S-8: status: this host's user sees every CLIENT's AVD"
else echo "FAIL S-8: status as local: $(grep -E 'emulator|other CLIENTs' <<<"$out")"; fails=$((fails + 1)); fi
printf 'avd:localavd|unknown||/home/u/LocalProj|emulator qemu pid 42 on emulator-5556\n' > "$T/busy-avd_localavd"
check "avd wipe: an AVD in local use refused"   2 "busy: $(hostname)/avd:localavd in local use" avd wipe localavd
rm "$T/busy-avd_localavd"
# an emulator on the AVD that neither Lanstoke nor the holders tool knows (LSK_HOLD=off): found in /proc. An AVD of this
# run's own: another smoke running at the same time would find this process running its localavd
OA="outavd$RUN"; printf 'path=%s\n' "$T/avdhome/$OA.avd" > "$T/avdhome/$OA.ini"
printf 'LSK_HOLD=off\nLSK_WIPE_AVDS=%s\n' "$OA" >> "$T/local.conf"
( exec -a qemu-system-x86_64 python3 -I -c 'import time; time.sleep(30)' -avd "$OA" ) & QPID=$!
sleep 0.5
check "avd wipe: an AVD an emulator runs outside Lanstoke refused" 2 "runs outside Lanstoke (emulator pid $QPID); an AVD is never changed for good under a running emulator" \
  avd wipe "$OA"
kill "$QPID" 2>/dev/null; wait "$QPID" 2>/dev/null
cp "$T/local.keep" "$T/local.conf"; rm -f "$T/avdhome/$OA.ini"
if ! grep -q -- "-wipe-data" "$T/sdk/emulator/emulator.calls"; then echo "PASS avd wipe: a refused wipe never launches the AVD"
else echo "FAIL avd wipe: a refused wipe launched: $(cat "$T/sdk/emulator/emulator.calls")"; fails=$((fails + 1)); fi
if [[ ! -e "$T/home/lsk/logs/avd-changes.log" ]]; then echo "PASS avd wipe: nothing logged as changed by a refusal"
else echo "FAIL avd wipe: avd-changes.log written by a refusal"; fails=$((fails + 1)); fi
# avd uninstall: the same guard, its own list (LSK_UNINSTALL_AVDS)
check "avd uninstall: none listed: refused"     2 "may not be changed by avd uninstall from a CLIENT: $(hostname)'s user lists the AVDs that may in LSK_UNINSTALL_AVDS (lsk.local.conf); none are listed" \
  avd uninstall localavd com.example.app
check "avd uninstall: a bad package refused"    2 "usage: avd uninstall <avd> <package>" avd uninstall localavd 'not;a-package'
check "avd uninstall: one package only"         2 - avd uninstall localavd com.example.app extra
# M-6: avd uninstall is a job once its words pass: the refusal above has its record, the bad package none
if [[ "$(J jobs | grep -c -- '-avd-uninstall-[0-9]*  aborted  lsktest    avd uninstall localavd com.example.app  refused: ')" == 1 \
      && "$(J jobs | grep -c -- '-avd-uninstall-')" == 1 ]]
then echo "PASS M-6: avd uninstall is a job: a refused uninstall has its record; words that do not pass make none"
else echo "FAIL M-6: avd uninstall's records: $(J jobs | grep -- -avd-uninstall-)"; fails=$((fails + 1)); fi
# avd list / images / create / delete: reuse first, then a new AVD within the host's limits
I35=system-images/android-35/google_apis/x86_64
# the SDK Command-line Tools: without android, a refusal with words (never a crash) and a status line
check "status: the SDK command-line tools"      0 "sdk command-line tools: (android, avdmanager)" status
chmod -x "$T/sdk/cmdline-tools/latest/bin/android"
check "status: a missing android tool named"    0 "sdk command-line tools: no android in $T/sdk/cmdline-tools/latest/bin" status
check "avd images without the android tool: refused" 2 "avd images needs the Android SDK Command-line Tools (latest) on $(hostname), and $T/sdk/cmdline-tools/latest/bin has no android: nothing done" avd images
check "sdk list without it: refused"            2 "sdk list needs the Android SDK Command-line Tools" sdk list
check "sdk install without it: refused"         2 "sdk install needs the Android SDK Command-line Tools" sdk install platforms/android-35
check "avd create without it: refused"          2 "avd create needs the Android SDK Command-line Tools" avd create t9 "$I35"
chmod +x "$T/sdk/cmdline-tools/latest/bin/android"
check "sdk list: the tool's own headings, installed first" 0 "Installed packages:
  cmake/3.31.6  1.0.0  A package
  platforms/android-33  1.0.0  A package  (not found in this SDK)" sdk list
check "sdk list: system images left out (avd images lists them)" 0 "Available packages:
  ndk/27.0.1  1.0.0  A package
  platforms/android-36" sdk list
check "sdk list <filter>: each heading stays, says when none match" 0 "Installed packages: none matching 'ndk'
Available packages:
  ndk/27.0.1  1.0.0  A package" sdk list ndk
if grep -q 'ERROR lsk-job' "$T/home/lsk/logs/errors.log" 2>/dev/null; then echo "FAIL the command-line tools checks: a crash was logged"; fails=$((fails + 1))
else echo "PASS the command-line tools checks: refusals, no crash"; fi
check "avd list: settings, disk and the memory to run" 0 "needs 2560 MB to run (RAM 2560: the emulator's least)" avd list
check "avd list: avd create is on by default"   0 "avd create: on  made by CLIENTs 0/4" avd list
check "status: update from CLIENTs is off by default" 0 "update from CLIENTs: off (only" status
check "status: lsk-server's start, none here"   0 "lsk-server: no running server found in its pid file" status
if command -v bwrap >/dev/null && bwrap --ro-bind / / --unshare-net true 2>/dev/null; then
  check "status: networks of their own probed (bwrap --unshare-net works here)" 0 "a network of their own possible here: box yes, AVD " status
else
  check "status: networks of their own probed (no bwrap --unshare-net here)" 0 "a network of their own possible here: box no (" status
fi
cp "$T/local.conf" "$T/local.keep2"; printf 'lsk_remote_update = ON\n' >> "$T/local.conf"
check "settings: keys and on/off in any case (lsk_remote_update = ON is on)" 0 "update from CLIENTs: on (lsk-client.sh update takes what is pushed)" status
cp "$T/local.keep2" "$T/local.conf"; printf 'LSK_SANDBOX=ON\n' >> "$T/local.conf"
check "settings: LSK_SANDBOX=ON keeps the sandbox on (only 0 or off turn it off)" 0 "sandbox: on (bubblewrap box per peer;" status
cp "$T/local.keep2" "$T/local.conf"; printf 'Lsk_Sandbox=Off\n' >> "$T/local.conf"
check "settings: Lsk_Sandbox=Off turns it off"  0 "sandbox: OFF" status
# avd create downloads an image only while no AVD runs (a download can update the AVD tool under it): fakeavd's state
# is set aside for the creates below, and back for the checks that read it running
mv "$T/home/lsk/emus/fakeavd.json" "$T/fakeavd.json.aside"
cp "$T/local.keep2" "$T/local.conf"; printf 'LSK_AVD_CREATE=Off\n' >> "$T/local.conf"
check "avd list: whether avd create is on"      0 "avd create: off (orders are written down for $(hostname)'s user)" avd list
check "avd create: off: the order is written down" 2 "has turned avd create off (LSK_AVD_CREATE=off in lsk.local.conf): not created; the order is written down" \
  avd create t1 "$I35" device=pixel_4 ram=3072
check "avd create: the same order once"         2 "already written down" avd create t1 "$I35" device=pixel_4 ram=3072
if [[ "$(grep -c "^avd create t1 $I35 device=pixel_4 ram=3072  # a CLIENT's test AVD; asked by lsktest" "$T/home/lsk/setup-requests.txt")" == 1 ]]
then echo "PASS avd create: setup-requests.txt holds the order once, with who asked"
else echo "FAIL avd create: setup-requests.txt: $(cat "$T/home/lsk/setup-requests.txt" 2>&1)"; fails=$((fails + 1)); fi
check "avd create: a bad image refused"         2 "usage: avd create <name> system-images/android-N/<tag>/<abi>" avd create t1 'android-35;x86_64'
check "avd create: an image for another CPU refused" 2 "runs x86_64 or x86 system images, not arm64-v8a" \
  avd create t1 system-images/android-35/google_apis/arm64-v8a
check "avd create: a setting out of range refused" 2 "ram must be 1024-16384" avd create t1 "$I35" ram=99
check "avd create: an unknown setting refused"  2 "usage: avd create" avd create t1 "$I35" gpu=host
check "avd create: an existing name refused"    2 "avd fakeavd already exists" avd create fakeavd "$I35"
check "avd create: an AVD that fits is reused, not made" 2 "avd fakeavd on $(hostname) already has system-images/android-36/google_apis/x86_64: use it (avd start fakeavd)" \
  avd create t2 system-images/android-36/google_apis/x86_64
cp "$T/local.keep2" "$T/local.conf"; printf 'LSK_AVD_MIN_FREE_GB=99999999\n' >> "$T/local.conf"
check "avd create: no room left: refused"       2 "not enough disk on $(hostname) for this AVD" avd create t1 "$I35"
printf 'LSK_AVD_MIN_FREE_GB=0\n' >> "$T/local.conf"
check "avd create: an unknown device profile refused" 2 "no device profile pixel_99" avd create t1 "$I35" device=pixel_99
check "avd create: an image that does not download" 2 "was not installed (no system.img after the download); nothing created" \
  avd create t1 system-images/android-99/google_apis/x86_64
cp "$T/local.conf" "$T/local.keep4"; printf 'LSK_SDK_STALL_MIN=0.02\n' >> "$T/local.conf"
out="$(J avd create t1 system-images/android-91/google_apis/x86_64)"; rc=$?
if [[ $rc == 2 && "$(grep '^REFUSE ' <<< "$out")" == "REFUSE system-images/android-91/google_apis/x86_64 was not installed: the SDK tool was stopped after 1s (stalled); nothing created" \
      && "$(tail -2 <<< "$out" | head -1)" == "RESULT "*"-avd-create-"*" aborted refused: system-images/android-91/google_apis/x86_64 was not installed"* \
      && "$out" == *"download of system-images/android-91/google_apis/x86_64: stopped after 1s: no new output"* \
      && "$out" == *"left behind: system-images/android-91/google_apis/x86_64 holds .installer (0 files, 0 MB)"* && ! -e "$T/avdhome/t1.ini" ]]
then echo "PASS L-27: avd create: an image download that stalls is stopped, refused, nothing created"
else echo "FAIL L-27: avd create, a stalled download (exit $rc): $(tail -4 <<< "$out")"; fails=$((fails + 1)); fi
rm -rf "$T/sdk/system-images/android-91"; cp "$T/local.keep4" "$T/local.conf"
out="$(J avd create t1 "$I35" device=pixel_4 ram=3072 data=4096 cores=2 keyboard=yes)"; rc=$?
cid="$(sed -n 's/^RESULT \([0-9]*-[0-9]*-avd-create-[0-9]*\) pass avd create t1 .*/\1/p' <<<"$out")"
if [[ $rc == 0 && "$out" == *"created avd t1 on $(hostname): device=pixel_4 ram=3072 data=4096M cores=2 keyboard=yes"* && -n "$cid" \
      && "$out" == *$'\n'"RESULT $cid pass avd create t1 $I35"$'\n'"detail: results in workspace _out/$cid/"* ]] \
   && J jobs | grep -q "^$cid  pass     lsktest    avd create t1 $I35 device=pixel_4"
then echo "PASS avd create: downloads the image, makes the AVD, sets its settings; a job (M-6): its RESULT, jobs lists it"
else echo "FAIL avd create (exit $rc, id '$cid'): $(tail -4 <<<"$out")"; fails=$((fails + 1)); fi
if ! J jobs | grep -q -- "-avd-create-[0-9]*  [a-z]* *lsktest    avd create t1 android-35;x86_64"; then
  echo "PASS M-6: avd create words that do not pass (a bad image) make no job record"
else echo "FAIL M-6: a record for avd create's bad words: $(J jobs | grep -- -avd-create-)"; fails=$((fails + 1)); fi
if grep -q "install $I35" "$T/sdk/cmdline-tools/latest/bin/android.calls" \
   && grep -q -- "create avd -n t1 -k system-images;android-35;google_apis;x86_64 -p $T/avdhome/t1.avd -d pixel_4" "$T/sdk/cmdline-tools/latest/bin/avdmanager.calls" \
   && [[ -f "$T/home/lsk/created/t1.json" ]] && grep -q " t1 avd create t1 $I35" "$T/home/lsk/logs/avd-changes.log"
then echo "PASS avd create: the SDK tools ran with the image, name, folder and profile; recorded and logged"
else echo "FAIL avd create: calls/record: $(tail -2 "$T/sdk/cmdline-tools/latest/bin/avdmanager.calls")"; fails=$((fails + 1)); fi
check "avd list: made by the CLIENT, may be wiped and changed" 0 "made by lsktest (avd create)  wipe allowed  uninstall allowed" avd list
check "L-33: avd list: its own RAM when more than the emulator's least" 0 "needs 3072 MB to run (RAM 3072: hw.ramSize)" avd list
check "avd create: the same AVD again is refused: reuse it" 2 "avd t1 on $(hostname) already has $I35, device pixel_4 and these settings: use it" \
  avd create t3 "$I35" device=pixel_4 ram=3072
check "avd images: installed, downloadable, profiles" 0 "device profiles (device=): medium_phone pixel_4 pixel_7" avd images
check "avd images: what is installed needs no download" 0 "no download): $I35" avd images android-35
check "avd images: only this CPU's images to download" 0 "(1-2 GB each): system-images/android-36/google_apis_playstore/x86_64" avd images
printf 'LSK_AVD_CREATE_MAX=1\n' >> "$T/local.conf"
check "avd create: at most LSK_AVD_CREATE_MAX made by CLIENTs" 2 "already has 1 AVDs made by CLIENTs (max 1): t1(lsktest)" \
  avd create t4 "$I35" ram=4096
check "status: avd create and the disk"         0 "avd create: on  made by CLIENTs 1/1  disk free GB: SDK" status
check "avd delete: an AVD not made by avd create refused" 2 "avd fakeavd was not made by avd create" avd delete fakeavd
out="$(HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=otherpeer python3 -I "$JOB" avd delete t1 2>&1)"
if [[ "$out" == *"avd t1 was made by another CLIENT: only that CLIENT deletes it"* && "$out" != *lsktest* ]]
then echo "PASS avd delete: another CLIENT's AVD refused, that CLIENT not named (S-8)"
else echo "FAIL avd delete: another CLIENT: $out"; fails=$((fails + 1)); fi
check "avd delete: removes its folder and .ini"  0 "deleted avd t1" avd delete t1
if [[ ! -e "$T/avdhome/t1.avd" && ! -e "$T/avdhome/t1.ini" && ! -e "$T/home/lsk/created/t1.json" ]]; then echo "PASS avd delete: nothing of t1 left"
else echo "FAIL avd delete: t1 left behind"; fails=$((fails + 1)); fi
# M-6: avd create cancelled while avdmanager runs (its folder and .ini made, no record yet): what it made goes, so the
# same name is created afterwards (before, avd delete and avd create both refused it, and only the SERVER's user could)
AM="$T/sdk/cmdline-tools/latest/bin"; touch "$AM/avdmanager.slow"; rm -f "$AM/avdmanager.slowpid"
env HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I "$JOB" avd create half "$I35" ram=4096 cores=3 data=2048 > "$T/half.out" 2>&1 & JPID=$!
for _ in $(seq 100); do [[ -s "$AM/avdmanager.slowpid" ]] && break; sleep 0.1; done
made="$(ls -d "$T/avdhome/half.avd" "$T/avdhome/half.ini" 2>/dev/null | wc -l)"
kill -TERM "$JPID"; wait "$JPID"; rc=$?; kill "$(cat "$AM/avdmanager.slowpid")" 2>/dev/null; rm -f "$AM/avdmanager.slow" "$AM/avdmanager.slowpid"
out="$(J avd create half "$I35" ram=4096 cores=3 data=2048)"; rc2=$?
if [[ $made == 2 && $rc == 130 && "$(cat "$T/half.out")" == "RESULT "*"-avd-create-"*" aborted cancelled"$'\n'"detail: "* \
      && $rc2 == 0 && "$out" == *"created avd half on $(hostname)"* && -f "$T/home/lsk/created/half.json" ]]
then echo "PASS M-6: avd create cancelled mid-create removes the folder and .ini it made; the same name is created after"
else echo "FAIL M-6: avd create cancelled (made $made, exit $rc, again $rc2): $(tail -3 "$T/half.out") / $(tail -2 <<<"$out")"; fails=$((fails + 1)); fi
check "M-6: ... and avd delete removes it"      0 "deleted avd half" avd delete half
cp "$T/local.keep2" "$T/local.conf"
mv "$T/fakeavd.json.aside" "$T/home/lsk/emus/fakeavd.json"
# this host's user makes a written-down order (server/install.sh setup): LSK_AVD_CREATE off, made for the CLIENT
printf 'LSK_AVD_CREATE=off\nLSK_AVD_MIN_FREE_GB=0\n' >> "$T/local.conf"
mkdir -p "$T/home/lsk/emus/ram"; printf '{"avd": "t5", "ram_mb": 8192}' > "$T/home/lsk/emus/ram/t5.json"   # an earlier t5's (L-33)
out="$(HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=local LSK_ASKED_BY=newpc python3 -I "$JOB" avd create t5 "$I35" ram=2048 2>&1)"
if [[ "$out" == *"created avd t5"* ]] && grep -q '"peer": "newpc"' "$T/home/lsk/created/t5.json"
then echo "PASS avd create by this host's user (setup): made with avd create off, for the CLIENT that asked"
else echo "FAIL avd create by this host's user: $out"; fails=$((fails + 1)); fi
if [[ ! -e "$T/home/lsk/emus/ram/t5.json" ]]; then echo "PASS L-33: avd create: the RAM an earlier AVD of that name was measured at goes"
else echo "FAIL L-33: avd create kept an earlier AVD's RAM record"; fails=$((fails + 1)); fi
check "S-8: avd list: made for another CLIENT, not named" 0 "made by another CLIENT (avd create)" avd list
out="$(HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=local python3 -I "$JOB" avd list 2>&1)"
if [[ "$out" == *"made by newpc (avd create)"* ]]; then echo "PASS avd list: this host's user sees the CLIENT it was made for"
else echo "FAIL avd list as local: $out"; fails=$((fails + 1)); fi
out="$(HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=newpc python3 -I "$JOB" avd list 2>&1)"
if [[ "$out" == *"made by newpc (avd create)"* && "$out" == *"fakeavd  running for another CLIENT  image"* && "$out" != *emulator-5554* \
      && "$out" != *lsktest* && "$out" != *webview=* ]]
then echo "PASS S-8: avd list for the CLIENT it was made for: its own in full, another's run only as running for another CLIENT"
else echo "FAIL S-8: avd list as newpc: $out"; fails=$((fails + 1)); fi
check "avd wipe: another CLIENT's AVD refused"  2 "avd t5 was made for another CLIENT (avd create): only that CLIENT changes it for good" avd wipe t5
rm -rf "$T/avdhome/t5.avd" "$T/avdhome/t5.ini"          # deleted by hand on the SERVER (Device Manager)
check "avd create: an AVD deleted by hand no longer counts" 0 "made by CLIENTs 0/" avd list
cp "$T/local.keep2" "$T/local.conf"
mkdir -p "$T/home/lsk/ws/lsktest/GProj"
printf '#!/usr/bin/env bash\necho "GRADLEW $*" >> "%s/gradlew.calls"\necho "BUILD SUCCESSFUL"\n' "$T" \
  > "$T/home/lsk/ws/lsktest/GProj/gradlew"
printf 'LSK_SANDBOX=0\nLSK_QUEUE_MIN=0\n' >> "$T/local.conf"
printf 'gradle|1234abcd-0000|99|/home/u/LocalProj|gradle chain pid 77 in /home/u/LocalProj\n' > "$T/busy-gradle"
check "gradle in local use: refused after the wait, job aborted" 2 "busy: $(hostname)/gradle in local use: a Gradle build of this host's user" \
  gradle GProj :app:assembleDebug
if [[ ! -e "$T/gradlew.calls" ]]; then echo "PASS a refused build never runs gradlew"
else echo "FAIL a refused build ran gradlew"; fails=$((fails + 1)); fi
last="$(ls -t "$T/home/lsk/jobs" | grep -m1 '\.json$')"     # its record (its .changes ends after it)
if grep -q '"status": "aborted"' "$T/home/lsk/jobs/$last"; then echo "PASS the refused build ends as aborted"
else echo "FAIL the refused build's record: $(cat "$T/home/lsk/jobs/$last")"; fails=$((fails + 1)); fi
# L-22: queue=no: this host's own Gradle use refuses at once, before an ACK, where the job would wait (a minute here)
cp "$T/local.conf" "$T/local.keep22"; printf 'LSK_QUEUE_MIN=1\n' >> "$T/local.conf"
out="$(J gradle GProj queue=no :app:assembleDebug)"; rc=$?
if [[ $rc == 2 && "$out" == "REFUSE busy (queue=no): $(hostname)/gradle in local use: a Gradle build of this host's user"* \
      && "$out" != *"chain pid 77"* && "$out" != *ACK* && "$out" != *QUEUED* ]]
then echo "PASS L-22: queue=no: local use refused at once, before an ACK, never QUEUED"
else echo "FAIL L-22: queue=no, local use (exit $rc): $out"; fails=$((fails + 1)); fi
cp "$T/local.keep22" "$T/local.conf"
rm "$T/busy-gradle"
out="$(J gradle GProj :app:assembleDebug)"; rc=$?
re="$LOAD_RE 1 build of Lanstoke at once${NL}(hashes: [^${NL}]*${NL})?RESULT [^${NL}]* pass "
if [[ $rc == 0 && "$out" =~ $re ]]
then echo "PASS gradle with no local use runs"; echo "PASS L-36: gradle: the host's load over the build, its own build counted, before RESULT"
else echo "FAIL gradle with no local use runs, its load line (exit $rc): $(grep -E '^(load|RESULT)' <<< "$out")"; fails=$((fails + 1)); fi
if tail -1 "$T/gradlew.calls" | grep -qE -- "--max-workers=[0-9]+$"; then echo "PASS gradle: a build without --max-workers gets one sized now"
else echo "FAIL gradle workers: $(tail -1 "$T/gradlew.calls")"; fails=$((fails + 1)); fi
J gradle GProj :app:assembleDebug --max-workers=1 >/dev/null
if [[ "$(tail -1 "$T/gradlew.calls" | grep -o -- '--max-workers=[0-9]*')" == "--max-workers=1" ]]; then echo "PASS gradle: the caller's --max-workers is kept, once"
else echo "FAIL gradle caller's workers: $(tail -1 "$T/gradlew.calls")"; fails=$((fails + 1)); fi
# M-5: AGP's count lines, one a test (as AGP may print them): the answer shows the device's first, the first in each
# further fifth and its last (before Gradle's Finished line); the job's log keeps all 200
mkdir -p "$T/home/lsk/ws/lsktest/AProj"
cat > "$T/home/lsk/ws/lsktest/AProj/gradlew" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "> Task :app:connectedDebugAndroidTest" "Starting 200 tests on fakeavd(AVD) - 14"
for ((i = 1; i <= 200; i++)); do echo "fakeavd(AVD) - 14 Tests $i/200 completed. (0 skipped) ($(( i >= 57 )) failed)"; done
printf '%s\n' "Finished 200 tests on fakeavd(AVD) - 14" "BUILD SUCCESSFUL"
EOF
out="$(J gradle AProj :app:connectedDebugAndroidTest)"; rc=$?
aid="$(sed -n 's/^RESULT \([^ ]*\) .*/\1/p' <<<"$out")"
if [[ $rc == 0 && "$(grep ' Tests [0-9]*/200 completed' <<<"$out" | sed 's/.* Tests \([0-9]*\)\/.*/\1/' | tr '\n' ' ')" == "1 40 80 120 160 200 " \
      && "$out" == *$'\nfakeavd(AVD) - 14 Tests 200/200 completed. (0 skipped) (1 failed)\nFinished 200 tests on fakeavd(AVD) - 14\n'* \
      && "$(grep -c ' Tests [0-9]*/200 completed' "$T/home/lsk/logs/$aid.log")" == 200 ]]
then echo "PASS M-5: AGP's 200 count lines fold to 6 in the answer (first, each fifth, the last before Finished); the log keeps 200"
else echo "FAIL M-5: AGP's count lines folded (exit $rc, log $aid): $(grep ' Tests [0-9]*/200' <<<"$out" | tr '\n' '|')"; fails=$((fails + 1)); fi
mkdir -p "$T/home/lsk/ws/lsktest/EProj"
printf '#!/usr/bin/env bash\necho "GRADLEW $*" >> "%s/gradlew.calls"\necho "FIXTURES=${FIXTURES:-unset} HOME=$HOME"\necho "BUILD SUCCESSFUL"\n' "$T" \
  > "$T/home/lsk/ws/lsktest/EProj/gradlew"
check "gradle: env= reaches the build"              0 "FIXTURES=src/x HOME=$T/home/lsk/box/lsktest/home" gradle EProj env=FIXTURES=src/x :a:test
if ! tail -1 "$T/gradlew.calls" | grep -q 'env='; then echo "PASS gradle: env words are not passed to gradlew"
else echo "FAIL gradle: env word reached gradlew: $(tail -1 "$T/gradlew.calls")"; fails=$((fails + 1)); fi
check "gradle: env=HOME refused"                   2 "REFUSE env HOME not allowed" gradle EProj env=HOME=/tmp :a:test
check "L-38: a CLIENT's env=JAVA_TOOL_OPTIONS stays refused" 2 "REFUSE env JAVA_TOOL_OPTIONS not allowed" \
  gradle EProj env=JAVA_TOOL_OPTIONS=-Dhttp.proxyHost=192.0.2.1 :a:test
check "test: env= words alone keep the default task" 0 "FIXTURES=src/y" test EProj fakeavd env=FIXTURES=src/y
# L-32: test (and itest, which runs it) counts the same line in its run's logcat
printf '%s\n' "12-19 10:00:01.100  4242  4260 $NULLSHOT" > "$T/sdk/platform-tools/adb.logcat"
check "L-32: test: a null screenshot in the run's logcat, said" 0 $'screenshots: 1 null (busy)\ndevice logs: _out/' test EProj fakeavd
rm -f "$T/sdk/platform-tools/adb.logcat"
if tail -1 "$T/gradlew.calls" | grep -q -- "connectedDebugAndroidTest"; then echo "PASS test: the default task runs beside env words"
else echo "FAIL test default task with env: $(tail -1 "$T/gradlew.calls")"; fails=$((fails + 1)); fi
# an AVD name that reaches outside emus/ (../): refused before any path is built from it, whatever job names it; a
# file it would name (one that reads as a record, one that is broken and old) stays as it was
printf '{"some": "setting"}' > "$T/home/victim-ok.json"; printf '{ // a comment\n "a": 1 }\n' > "$T/home/victim-comments.json"
touch -d '2 hours ago' "$T/home/victim-comments.json"
for v in ../../victim-ok ../../victim-comments; do
  check "names: test (itest) with avd $v refused" 2 "REFUSE bad avd name" test EProj "$v"
  check "names: test queue=no with avd $v refused" 2 "REFUSE bad avd name" test EProj "$v" queue=no
  check "names: avd start $v refused" 2 "REFUSE bad avd name" avd start "$v"
  check "names: device $v refused" 2 "REFUSE bad avd name" device "$v" screenshot
  check "names: avd stop $v refused" 2 "REFUSE bad avd name" avd stop "$v"
  check "names: avd wipe $v refused" 2 "REFUSE bad avd name" avd wipe "$v"
  check "names: avd uninstall $v refused" 2 "REFUSE bad avd name" avd uninstall "$v" com.example.app
done
if [[ "$(cat "$T/home/victim-ok.json")" == '{"some": "setting"}' && -f "$T/home/victim-comments.json" ]] \
   && ! ls "$T/home" | grep -q '\.broken$'
then echo "PASS names: the files a ../ name would reach are untouched"
else echo "FAIL names: a file outside emus/ was touched: $(ls "$T/home")"; fails=$((fails + 1)); fi
rm -f "$T/home/victim-ok.json" "$T/home/victim-comments.json"
# L-29: CPUs, with fakeavd running and no CPU to spare: a build beside it is refused after its wait (none here), an AVD
# beside it at once; a test's build beside its own AVD alone is not held back
cp "$T/local.conf" "$T/local.keep29"; printf 'LSK_CPUS_PER_AVD=999\n' >> "$T/local.conf"
RUNNER=JH check "L-29: a build beside a running AVD without CPU room: refused" 2 \
  "busy: $(hostname)/gradle no CPU room: Lanstoke runs 1 AVD and 0 builds, 999 of 4 cpus at 999 each, and one more needs 999 (LSK_CPUS_PER_AVD)" \
  gradle GProj :app:assembleDebug
RUNNER=JH check "L-29: a test's build beside its own AVD alone: not held back" 0 " pass exit=0" test EProj fakeavd
RUNNER=JH check "L-29: an AVD beside a running one without CPU room: refused at once" 2 \
  "REFUSE busy: $(hostname) has no CPU room: Lanstoke runs 1 AVD and 0 builds" avd start localavd
RUNNER=JH check "L-29: can start now names the CPUs"     0 "can start now: gradle 0 (cpus), emulators 0 (cpus)" status
RUNNER=JH check "L-29: the capacity line counts CPUs per AVD" 0 "capacity: cpus 4 (999 for each AVD, and for a build beside one)  load 0.5 " status
# L-22: queue=no where the CPUs would hold the build back: refused at once; a test's AVD is never started for it
: > "$T/sdk/emulator/emulator.calls"
RUNNER=JH check "L-22: queue=no: a build without CPU room refused, naming why" 2 \
  "REFUSE busy (queue=no): $(hostname)/gradle no CPU room: Lanstoke runs 1 AVD and 0 builds" gradle GProj queue=no :app:assembleDebug
out="$(JH test EProj localavd queue=no)"; rc=$?
if [[ $rc == 2 && "$out" == "REFUSE busy (queue=no): $(hostname)/gradle no CPU room: "* && "$out" != *ACK* ]] \
   && ! grep -q -- "-avd localavd" "$T/sdk/emulator/emulator.calls"
then echo "PASS L-22: test queue=no: refused before its AVD starts, before an ACK"
else echo "FAIL L-22: test queue=no (exit $rc): $out"; fails=$((fails + 1)); fi
# L-29: a test's AVD is started only with room for its build too: half the CPUs each fits one more, never both
cp "$T/local.keep29" "$T/local.conf"
printf 'LSK_CPUS_PER_AVD=2\n' >> "$T/local.conf"; : > "$T/sdk/emulator/emulator.calls"
RUNNER=JH check "L-29: on 4 cpus at 2 each, a second AVD is refused at once: a build beside both would have no room" 2 \
  "REFUSE busy: $(hostname) has no CPU room: Lanstoke runs 1 AVD and 0 builds, 2 of 4 cpus at 2 each, and an AVD and a build beside it need 4 (LSK_CPUS_PER_AVD)" \
  avd start localavd
out="$(JH test EProj localavd)"; rc=$?
if [[ $rc == 2 && "$out" == "REFUSE busy: $(hostname) has no CPU room: Lanstoke runs 1 AVD and 0 builds, 2 of 4 cpus at 2 each, and an AVD and its build need 4 (LSK_CPUS_PER_AVD)"* ]] \
   && ! grep -q -- "-avd localavd" "$T/sdk/emulator/emulator.calls"
then echo "PASS L-29: a test whose AVD and build do not both fit: refused before its AVD starts"
else echo "FAIL L-29: a test's AVD and build (exit $rc): $out"; fails=$((fails + 1)); fi
cp "$T/local.keep29" "$T/local.conf"
check "L-22: gradle queue=no with nothing busy runs" 0 " pass exit=0" gradle GProj queue=no :app:assembleDebug
if ! tail -1 "$T/gradlew.calls" | grep -q 'queue=no'; then echo "PASS L-22: queue=no is Lanstoke's word, never passed to Gradle"
else echo "FAIL L-22: queue=no reached gradlew: $(tail -1 "$T/gradlew.calls")"; fails=$((fails + 1)); fi
check "L-22: test queue=no with nothing busy runs" 0 " pass exit=0" test EProj fakeavd queue=no
if tail -1 "$T/gradlew.calls" | grep -q -- "connectedDebugAndroidTest" && ! tail -1 "$T/gradlew.calls" | grep -q 'queue='
then echo "PASS L-22: test queue=no alone keeps the default task, never passed to Gradle"
else echo "FAIL L-22: test queue=no: $(tail -1 "$T/gradlew.calls")"; fails=$((fails + 1)); fi
check "L-22: gradle with queue=no and no task is incomplete" 2 "unknown or incomplete job" gradle GProj queue=no
# L-22: a queue=no test refused after it booted its AVD (here this host's own Gradle started meanwhile): the AVD it
# booted is stopped again, the job has a record, and the refusal says so
touch "$T/sdk/emulator/emulator.stay"
printf 'gradle|1234abcd-0000|99|/home/u/LocalProj|gradle chain pid 77 in /home/u/LocalProj\n' > "$T/sdk/emulator/emulator.busygradle"
out="$(J test EProj localavd queue=no)"; rc=$?
jid="$(grep -oE 'job [0-9]{8}-[0-9]{6}-test-[0-9]+' <<<"$out" | tail -1 | cut -d' ' -f2)"
if [[ $rc == 2 && -n "$jid" && "$out" == *"booted as emulator-"* && "$out" != *ACK* \
      && "$out" == *"REFUSE busy (queue=no): $(hostname)/gradle in local use: a Gradle build of this host's user; avd localavd, which this test booted, was stopped again (job $jid)"* \
      && ! -e "$T/home/lsk/emus/localavd.json" ]] \
   && grep -q "the queue=no test that booted it (job $jid) was refused: busy (queue=no)" "$T/home/lsk/emus/stopped/localavd.json" \
   && J jobs | grep -q "^$jid  aborted .*test EProj localavd queue=no  refused: busy (queue=no)"
then echo "PASS L-22: a queue=no test refused after its boot stops the AVD it booted, with a job record, and says so"
else echo "FAIL L-22: queue=no refused after the boot (exit $rc): $out"; fails=$((fails + 1)); fi
rm -f "$T/sdk/emulator/emulator.busygradle" "$T/busy-gradle"
# L-22/L-29: a queue=no test that boots its own AVD and passes: its build takes the slot and the room reserved at its
# AVD's start, and no reservation is left behind (the in-process checks show a load its boot raised)
out="$(CPUS=8 JH test EProj localavd queue=no)"; rc=$?
if [[ $rc == 0 && "$out" == *"avd localavd booted as emulator-"* && "$out" == *" pass exit=0"* ]] \
   && [[ -z "$(ls -A "$T/home/lsk/locks/reserved" 2>/dev/null)" ]]
then echo "PASS L-22: a queue=no test that boots its AVD passes, its build in the room reserved for it, none left"
else echo "FAIL L-22: queue=no test booting its AVD (exit $rc): $out; $(ls -A "$T/home/lsk/locks/reserved" 2>&1)"; fails=$((fails + 1)); fi
J avd stop localavd >/dev/null
# M-6: a job of this CLIENT that finds its AVD booting under another of its jobs waits for that boot, with a stage line,
# then goes on (before, avd start answered "already running" at once, and a test built against a guest still booting):
# while avd start boots localavd (its Android starts late: 2 more looks, 5 s apart), a second avd start, a test and a
# device action each wait (the test's ACK, its build, only after the boot), and state, asked as each returns, shows the
# AVD booted; a queue=no test is refused at once, and the boot it did not make goes on
printf '2\n' > "$T/sdk/platform-tools/adb.bootlate"
J avd start localavd > "$T/boot1.out" 2>&1 & b1=$!
st=""; for ((w = 0; w < 100; w++)); do
  st="$(J state | grep -o 'avd localavd booting as [^ ]* for lsktest: stage=[a-z-]*')"; [[ -n "$st" ]] && break; sleep 0.1; done
J avd start localavd > "$T/boot2.out" 2>&1 & b2=$!
out5="$(J test EProj localavd queue=no)"; rc5=$?
J test EProj localavd > "$T/boot4.out" 2>&1 & b4=$!
out3="$(J device localavd logcat-clear)"; rc3=$?
after3="$(J state | grep -o 'avd localavd [a-z]* as ')"
wait "$b2"; rc2=$?; after2="$(J state | grep -o 'avd localavd [a-z]* as ')"
wait "$b4"; rc4=$?; wait "$b1"; rc1=$?; out1="$(cat "$T/boot1.out")"; out2="$(cat "$T/boot2.out")"; out4="$(cat "$T/boot4.out")"
bid="$(sed -n 's/^ACK \([^ ]*\) starting avd localavd$/\1/p' <<<"$out1")"
wl="avd localavd stage=[a-z-]* t=[0-9]*s: another job of yours boots it ($bid); waiting for that boot"
order4="$(grep -e "^$wl\$" -e "^avd localavd already running as emulator-" -e "^ACK " <<<"$out4" | cut -c1-24 | tr '\n' '|')"
if [[ -n "$st" && -n "$bid" && $rc1 == 0 && $rc2 == 0 && $rc3 == 0 && $rc4 == 0 && "$after2" == "avd localavd running as " \
      && "$after3" == "avd localavd running as " && "$out1" == *"avd localavd booted as emulator-"* \
      && "$(grep -c "^$wl$" <<<"$out2")" == 1 && "$(grep -c "^$wl$" <<<"$out3")" == 1 \
      && "$out2" == *$'\n'"avd localavd already running as emulator-"* && "$out3" == *$'\n'"avd localavd already running as emulator-"* \
      && "$order4" == "avd localavd stage="*"|avd localavd already run|ACK "*"-test|" ]]
then echo "PASS M-6: a second avd start, a test and a device action that find the AVD booting under another job wait for that boot (a stage line), then go on"
else echo "FAIL M-6: jobs that find the AVD booting under another job ('$st'; exits $rc1 $rc2 $rc4 $rc3; state after: '$after2' '$after3'; test: $order4):"
     printf '%s\n' "$out2" "--" "$out4" "--" "$out3" | sed 's/^/     /'; fails=$((fails + 1)); fi
if [[ $rc5 == 2 && "$out5" == "REFUSE busy (queue=no): $(hostname)/avd:localavd is booting under another job of yours" \
      && "$out1" == *"avd localavd booted as emulator-"* && $rc1 == 0 ]]
then echo "PASS M-6: a queue=no test that finds its AVD booting under another job is refused at once; that boot goes on"
else echo "FAIL M-6: queue=no test during another job's boot (exit $rc5): $out5"; fails=$((fails + 1)); fi
J avd stop localavd >/dev/null
# M-6: a boot whose job was killed (SIGKILL) before its boot ended: the next job takes that boot over (watched to its
# end, settled, its stage gone), never uses the guest as it is; a job that waited for that boot takes it over too
kboot() {   # avd start localavd in the background, killed once state shows its boot; its job id in $kid
  env HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
    LSK_PEER=lsktest python3 -I "$JOB" avd start localavd > "$T/kboot.out" 2>&1 & kp=$!
  for ((w = 0; w < 100; w++)); do J state | grep -q '^avd localavd booting as ' && break; sleep 0.1; done
}
kdie() { kill -KILL "$kp"; wait "$kp" 2>/dev/null; kid="$(sed -n 's/^ACK \([^ ]*\) starting avd localavd$/\1/p' "$T/kboot.out")"; kids+=("$kid"); }
kids=()
tl() { echo "avd localavd stage=[a-z-]* t=[0-9]*s: the job that booted it ($kid) ended before its boot did; this job takes that boot over"; }
printf '3\n' > "$T/sdk/platform-tools/adb.bootlate"
kboot; kdie
out="$(J avd start localavd)"; rc=$?; rec="$(cat "$T/home/lsk/emus/localavd.json" 2>/dev/null)"
if [[ -n "$kid" && $rc == 0 && "$(grep -c "^$(tl)$" <<<"$out")" == 1 && "$out" == *$'\n'"avd localavd booted as emulator-"*"settled"* \
      && "$(grep -A1 "^$(tl)$" <<<"$out" | sed -n 2p)" == "avd localavd stage="*" t="* \
      && "$out" != *"already running"* && -n "$rec" && "$rec" != *'"stage"'* ]]
then echo "PASS M-6: avd start takes over a boot whose job was killed: its stage said again, watched to booted and settled, its stage gone"
else echo "FAIL M-6: avd start after a boot's job was killed (exit $rc, job '$kid'):"; sed 's/^/     /' <<<"$out"; fails=$((fails + 1)); fi
J avd stop localavd >/dev/null
# ... one whose job was killed longer ago than a boot's 10 min (its guest booted meanwhile): looked at once, then
# settled and used, never stopped for its age
printf '3\n' > "$T/sdk/platform-tools/adb.bootlate"
kboot; kdie; rm -f "$T/sdk/platform-tools/adb.bootlate"
python3 -I - "$T/home/lsk/emus/localavd.json" <<'EOF'
import json, os, sys
d = json.load(open(sys.argv[1])); d["started"] -= 700; tmp = sys.argv[1] + ".tmp"
json.dump(d, open(tmp, "w")); os.replace(tmp, sys.argv[1])
EOF
out="$(J avd start localavd)"; rc=$?; rec="$(cat "$T/home/lsk/emus/localavd.json" 2>/dev/null)"
if [[ -n "$kid" && $rc == 0 && "$(grep -c "^$(tl)$" <<<"$out")" == 1 && "$out" == *$'\n'"avd localavd booted as emulator-"* \
      && "$out" != *"did not boot"* && -n "$rec" && "$rec" != *'"stage"'* ]]
then echo "PASS M-6: a boot taken over past its 10 min (its job killed long ago) is looked at once and used once booted"
else echo "FAIL M-6: a boot taken over past its 10 min (exit $rc, job '$kid'):"; sed 's/^/     /' <<<"$out"; fails=$((fails + 1)); fi
J avd stop localavd >/dev/null
printf '3\n' > "$T/sdk/platform-tools/adb.bootlate"
kboot
J device localavd logcat-clear > "$T/kwait.out" 2>&1 & wp=$!
for ((w = 0; w < 100; w++)); do grep -q 'waiting for that boot$' "$T/kwait.out" && break; sleep 0.1; done
kdie; wait "$wp"; rc=$?; out="$(cat "$T/kwait.out")"; rec="$(cat "$T/home/lsk/emus/localavd.json" 2>/dev/null)"
order="$(grep -e 'waiting for that boot$' -e "^$(tl)$" -e '^avd localavd booted as ' <<<"$out" | cut -c1-40 | tr '\n' '|')"
if [[ -n "$kid" && $rc == 0 && "$order" == "avd localavd stage="*"|avd localavd stage="*"|avd localavd booted as emulator-"*"|" \
      && "$(grep -c "^$(tl)$" <<<"$out")" == 1 && -n "$rec" && "$rec" != *'"stage"'* ]]
then echo "PASS M-6: a device job waiting for a boot whose job is then killed takes that boot over, then runs"
else echo "FAIL M-6: a device job waiting when the boot's job was killed (exit $rc, job '$kid', order '$order'):"; sed 's/^/     /' <<<"$out"; fails=$((fails + 1)); fi
rm -f "$T/sdk/platform-tools/adb.bootlate"
J avd stop localavd >/dev/null
# the killed jobs' records still say running: later checks take the running job by that status
for k in "${kids[@]}"; do [[ -n "$k" ]] && rm -f "$T/home/lsk/jobs/$k".*; done
rm -f "$T/sdk/emulator/emulator.stay"
# I-1: a build's packages with their sha256 (and SHA256SUMS); a test job also names the APKs it did not rebuild
H="$T/home/lsk/ws/lsktest/HProj"; mkdir -p "$H/app/build/outputs/apk/androidTest/debug"
printf '#!/bin/sh\nmkdir -p app/build/outputs/apk/debug\necho fresh-app > app/build/outputs/apk/debug/app-debug.apk\necho BUILD SUCCESSFUL\n' > "$H/gradlew"
echo old-test > "$H/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk"
touch -d 2020-01-01 "$H/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk"
out="$(J test HProj fakeavd)"; id="$(grep -o '^RESULT [^ ]*' <<< "$out" | cut -d' ' -f2)"
a1="$(echo fresh-app | sha256sum | cut -d' ' -f1)"; a2="$(echo old-test | sha256sum | cut -d' ' -f1)"
if [[ "$out" == *"artifact: _out/$id/HProj/app/build/outputs/apk/debug/app-debug.apk (0.0 MB) sha256=$a1"* \
      && "$out" == *"apk from an earlier job (not rebuilt now): HProj/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk (0.0 MB) sha256=$a2"* \
      && "$out" == *"hashes: 2 files, "* && "$(grep '^RESULT' <<< "$out")" == *" sha256=${a1:0:12},${a2:0:12}" ]]
then echo "PASS test: the built APK and the one not rebuilt, with their sha256, in the answer and RESULT"
else echo "FAIL test hashes: $(grep -E '^(artifact|apk from|hashes|RESULT)' <<< "$out")"; fails=$((fails + 1)); fi
if (cd "$T/home/lsk/ws/lsktest/_out/$id" && sha256sum -c --quiet SHA256SUMS) >/dev/null 2>&1 \
   && [[ "$(wc -l < "$T/home/lsk/ws/lsktest/_out/$id/SHA256SUMS")" == 1 ]]
then echo "PASS build: _out/<id>/SHA256SUMS checks with sha256sum -c"
else echo "FAIL SHA256SUMS: $(cat "$T/home/lsk/ws/lsktest/_out/$id/SHA256SUMS" 2>&1)"; fails=$((fails + 1)); fi
# L-17: a job's own APK installs from where its artifact: line says, no pull and upload
check "install: a job's artifact straight from _out/<id>/" 0 "RESULT device install pass exit=0 sha256=$a1" \
  device fakeavd install "_out/$id/HProj/app/build/outputs/apk/debug/app-debug.apk"
out="$(J gradle HProj :app:assembleDebug)"
if [[ "$out" != *"apk from an earlier job"* && "$out" == *"artifact: "*"sha256=$a1"* ]]; then echo "PASS build: only a test job names APKs it did not rebuild"
else echo "FAIL build earlier APKs: $(grep -E '^(artifact|apk from)' <<< "$out")"; fails=$((fails + 1)); fi
# L-16: the tests of test tasks Gradle did not run now (UP-TO-DATE, FROM-CACHE) are counted apart, never twice
U="$T/home/lsk/ws/lsktest/UProj"; mkdir -p "$U/lib/build/test-results/test" "$U/app/build/test-results/testDebugUnitTest"
echo '<testsuite name="a" tests="4" failures="0" errors="0"></testsuite>' > "$U/lib/build/test-results/test/TEST-a.xml"
echo '<testsuite name="b" tests="3" failures="0" errors="0"></testsuite>' > "$U/app/build/test-results/testDebugUnitTest/TEST-b.xml"
touch -d 2020-01-01 "$U/lib/build/test-results/test/TEST-a.xml" "$U/app/build/test-results/testDebugUnitTest/TEST-b.xml"
cat > "$U/gradlew" <<'EOF'
#!/bin/sh
echo "> Task :lib:test UP-TO-DATE"
echo "> Task :app:testDebugUnitTest FROM-CACHE"
touch app/build/test-results/testDebugUnitTest/TEST-b.xml          # the build cache gives its files back now
echo "> Task :..:test UP-TO-DATE"
[ "$MODE" = all-old ] && { echo "BUILD SUCCESSFUL"; exit 0; }
echo "> Task :core:test"
mkdir -p core/build/test-results/test
echo '<testsuite name="c" tests="2" failures="0" errors="0"></testsuite>' > core/build/test-results/test/TEST-c.xml
echo "BUILD SUCCESSFUL"
EOF
check "tests: up-to-date and cached test tasks counted apart" 0 \
  "tests: 2 run, 0 failed; 7 more in 2 test tasks Gradle did not run now (up to date or from the build cache; they passed when they last ran)" \
  gradle UProj :lib:test :app:testDebugUnitTest :core:test
if grep -q "^RESULT .* pass exit=0 .* tests=2 failed=0 uptodate=7$" "$T/home/lsk/logs/$(ls -t "$T/home/lsk/logs" | grep -m1 gradle)"
then echo "PASS tests: RESULT tests=2 failed=0 uptodate=7"
else echo "FAIL tests RESULT: $(grep ^RESULT "$T/home/lsk/logs/$(ls -t "$T/home/lsk/logs" | grep -m1 gradle)")"; fails=$((fails + 1)); fi
touch -d 2020-01-01 "$U/core/build/test-results/test/TEST-c.xml"          # from a job long ago
check "tests: a job whose test tasks were all up to date still counts" 0 " tests=0 failed=0 uptodate=7" \
  gradle UProj env=MODE=all-old :lib:test :app:testDebugUnitTest
# S-4: a folder where lsk-job reads a file (a TEST-*.xml, the project's gradle.properties) is skipped, never a failed job
mkdir -p "$U/core/build/test-results/test/TEST-dir.xml" "$U/gradle.properties"
check "S-4: folders named TEST-*.xml and gradle.properties: the build passes, its tests counted" 0 \
  "tests: 2 run, 0 failed; 7 more" gradle UProj :lib:test :app:testDebugUnitTest :core:test
rmdir "$U/core/build/test-results/test/TEST-dir.xml" "$U/gradle.properties"
# L-18: a test job with install=replace: AGP's install meets the app signed with another key; Lanstoke uninstalls it for the
# session and runs the test once more (install=replace is Lanstoke's word: never passed to Gradle)
R="$T/home/lsk/ws/lsktest/RProj"; mkdir -p "$R"
printf '#!/bin/sh
echo "GRADLEW $*" >> "%s/replace.calls"
if [ -e "%s/sdk/platform-tools/adb.incompatible" ]; then
  echo "com.android.ddmlib.InstallException: INSTALL_FAILED_UPDATE_INCOMPATIBLE: Package a.b signatures do not match previously installed version; ignoring!"
  echo "BUILD FAILED in 1s"; exit 1
fi
echo "BUILD SUCCESSFUL"
' "$T" "$T" > "$R/gradlew"
touch "$T/sdk/platform-tools/adb.incompatible"
check "test install=replace: the other key's app uninstalled, the test run once more" 0 \
  "replace: a.b on fakeavd was signed with another key; uninstalled it for this session (the AVD boots -read-only: an app stored in it is back after avd stop): Success; testing again" \
  test RProj fakeavd install=replace
if [[ "$(grep -c GRADLEW "$T/replace.calls")" == 2 ]] && ! grep -q "install=replace" "$T/replace.calls" && grep -q connectedDebugAndroidTest "$T/replace.calls"
then echo "PASS test install=replace: two Gradle runs, the default task kept, the word never reaches Gradle"
else echo "FAIL test install=replace: $(cat "$T/replace.calls")"; fails=$((fails + 1)); fi
touch "$T/sdk/platform-tools/adb.incompatible"; : > "$T/replace.calls"
check "test without install=replace: the failure stands, Gradle runs once" 1 \
  "hint: a.b on the AVD is signed with another key: add install=replace to uninstall it" test RProj fakeavd
[[ "$(grep -c GRADLEW "$T/replace.calls")" == 1 ]] && echo "PASS test without install=replace: one Gradle run" \
  || { echo "FAIL test without install=replace: $(cat "$T/replace.calls")"; fails=$((fails + 1)); }
# as seen on the SERVER after a failed run: the other key's app was gone already (DELETE_FAILED_INTERNAL_ERROR)
touch "$T/sdk/platform-tools/adb.incompatible" "$T/sdk/platform-tools/adb.uninstall-missing"
check "test install=replace: the other key's app already gone after the failed run: tested again, pass" 0 \
  "replace: a.b on fakeavd was signed with another key and is no longer installed: nothing to uninstall; testing again" \
  test RProj fakeavd install=replace
touch "$T/sdk/platform-tools/adb.incompatible" "$T/sdk/platform-tools/adb.listed"; : > "$T/replace.calls"
check "test install=replace: an uninstall that fails while the app is still listed: not tested again" 1 \
  "uninstalling it failed: Failure [DELETE_FAILED_INTERNAL_ERROR]; not testing again" test RProj fakeavd install=replace
[[ "$(grep -c GRADLEW "$T/replace.calls")" == 1 ]] && echo "PASS test install=replace, uninstall failed: one Gradle run" \
  || { echo "FAIL test install=replace, uninstall failed: $(cat "$T/replace.calls")"; fails=$((fails + 1)); }
rm -f "$T/sdk/platform-tools/adb.incompatible" "$T/sdk/platform-tools/adb.listed" "$T/sdk/platform-tools/adb.uninstall-missing"
# SDK packages: installed means package.xml (or source.properties); a folder an install left with only
# .installer is "unfinished": not listed as installed, moved aside (sdk-half/) before installing it again,
# never while it may still be written (changed in the last 30 minutes)
mkdir -p "$T/sdk/platforms/android-40/.installer" "$T/sdk/platforms/android-41/.installer"
touch -d 2020-01-01 "$T/sdk/platforms/android-40/.installer" "$T/sdk/platforms/android-40"
out="$(J status)"
if [[ "$out" == *"unfinished installs, not usable: platforms/android-40 platforms/android-41"* \
      && "$(grep '^sdk: platforms:' <<< "$out")" != *android-40* ]]
then echo "PASS status: unfinished SDK installs are named apart, not as installed"
else echo "FAIL status, unfinished SDK installs: $(grep '^sdk' <<< "$out")"; fails=$((fails + 1)); fi
# no AVD tool in the SDK (its emulator binary removed): status and avd list say so, each in its answer, never a crash
mv "$T/sdk/emulator/emulator" "$T/sdk/emulator/emulator.away"
st="$(J status 2>&1)"; rc1=$?; out="$(J avd list 2>&1)"; rc2=$?
mv "$T/sdk/emulator/emulator.away" "$T/sdk/emulator/emulator"
if [[ $rc1 == 0 && $rc2 == 0 && "$st" == *"avds: (none) (the SDK's AVD tool is missing: no emulator binary at $T/sdk/emulator/emulator;"* \
      && "$out" == *$'\n'"the SDK's AVD tool is missing: no emulator binary at "* \
      && "$st$out" != *Traceback* && "$st$out" != *"ERROR lsk-job"* ]]
then echo "PASS status, avd list with no AVD tool in the SDK: a line says it is missing (no crash)"
else echo "FAIL no AVD tool ($rc1 $rc2): $(grep -i 'avd tool\|Error\|Trace' <<< "$st$out" | head -5)"; fails=$((fails + 1)); fi
# sdk install never changes the AVD tool or a running AVD's system image under it: the emulator package refused while
# any AVD runs, the image a running AVD boots from refused, another image and every other package not; with no AVD
# running nothing is; an AVD that starts while the install waits for the sdk lock is seen once it has it. (A CLIENT's
# sdk install names neither package: SDK_PKG refuses them; this is sdk_install itself, which every install goes through.)
mkdir -p "$T/sdkguard/run1.avd" "$T/sdkguard/run2.avd"
printf 'image.sysdir.1=system-images/android-36/google_apis/x86_64/\n' > "$T/sdkguard/run1.avd/config.ini"
printf 'image.sysdir.1=system-images/android-35/google_apis/x86_64/\n' > "$T/sdkguard/run2.avd/config.ini"
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/sdkguard" \
  LSK_PEER=lsktest python3 -I -B - "$JOB" <<'PY' || fails=$((fails + 1))
import importlib.machinery, importlib.util, sys
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
spec.loader.exec_module(importlib.util.module_from_spec(spec))
from lsk_job import emu, jobio, sdk, settings
bad = 0
def ok(name, cond):
    global bad
    print(("PASS " if cond else "FAIL ") + name)
    bad += 0 if cond else 1
def refusal(rel):
    try:
        sdk.sdk_install(rel)
    except jobio.Refuse as e:
        return str(e)
    return ""
I36, I35, I34 = (f"system-images/android-{v}/google_apis/x86_64" for v in (36, 35, 34))
up = {"run1"}                                    # run1: Lanstoke's; run2: started outside it (seen in /proc)
emu.lsk_avd_names = lambda: sorted(up & {"run1"})
emu.emu_state = lambda n: {"avd": n} if n in up else None
emu.avd_names = lambda: ["run1", "run2"]
emu.avd_emulator_pid = lambda n: "4242" if n in up and n == "run2" else ""
r_emu, r_img = refusal("emulator"), refusal(I36)
ok(f"sdk install guard: the emulator package refused while an AVD runs: {r_emu}",
   r_emu.startswith("sdk install emulator: not while the AVD run1 runs on it on ") and "avd stop <avd> first" in r_emu)
ok("sdk install guard: the system image a running AVD boots from refused",
   r_img.startswith(f"sdk install {I36}: not while the AVD run1 runs on it"))
ok("sdk install guard: another image, another package: not refused",
   sdk.under_running_avd(I35) == "" and sdk.under_running_avd(I34) == "" and sdk.under_running_avd("platforms/android-40") == "")
up.add("run2")
r2 = sdk.under_running_avd("emulator")
ok("sdk install guard: an AVD started outside Lanstoke counts too", "AVDs run1 run2 run on it" in r2
   and sdk.under_running_avd(I35).startswith(f"sdk install {I35}: not while the AVD run2 runs"))
dl, dl36 = sdk.image_download_refusal(I34), sdk.image_download_refusal(I36)
ok(f"avd create guard: no image download while any AVD runs (it can update the AVD tool): {dl}",
   dl.startswith(f"{I34} not downloaded while AVDs run1 run2 run on ") and "an image download can update the AVD tool" in dl
   and "avd stop <avd> first" in dl and dl.endswith("; nothing created") and dl36.startswith(f"sdk install {I36}: not while the AVD run1"))
up.clear()
ok("sdk install guard: no AVD running: nothing refused",
   all(sdk.under_running_avd(p) == "" for p in ("emulator", I36, I35, "platforms/android-40"))
   and sdk.image_download_refusal(I34) == "")
looks = []                                       # an AVD that starts while the install waits for the lock
real = sdk.running_avds
sdk.running_avds = lambda: (looks.append(1), [] if len(looks) == 1 else ["run1"])[1]
r_late = refusal("emulator")
sdk.running_avds = real
ok("sdk install guard: looked at again under the sdk lock: an AVD started meanwhile refuses it",
   len(looks) == 2 and r_late.startswith("sdk install emulator: not while the AVD run1"))
names = ["a" * 32 + str(i) for i in range(5)]
sdk.running_avds = lambda: names
wide = sdk.under_running_avd("system-images/android-36/google_apis_playstore_ps16k/x86_64") or sdk.under_running_avd("emulator")
ok(f"sdk install guard: the widest refusal, one line within 240 bytes ({len(('REFUSE ' + wide).encode())})",
   "+2 more" in wide and "\n" not in wide and len(("REFUSE " + wide + "\n").encode()) <= 240)
sys.exit(1 if bad else 0)
PY
rm -rf "$T/sdkguard"
check "status: sdk auto install on by default"      0 "sdk auto install: on" status
check "sdk install: an unfinished one is moved aside and installed" 0 " pass sdk install platforms/android-40" \
  sdk install platforms/android-40
if ls -d "$T/home/lsk/sdk-half/platforms_android-40."*/.installer >/dev/null 2>&1 && [[ -f "$T/sdk/platforms/android-40/package.xml" ]]
then echo "PASS sdk install: the unfinished folder is kept in sdk-half/, the package is complete"
else echo "FAIL sdk install of an unfinished package: $(ls -R "$T/home/lsk/sdk-half" "$T/sdk/platforms/android-40" 2>&1 | head)"; fails=$((fails + 1)); fi
check "sdk install: one being installed now is left alone" 1 "being installed on $(hostname) right now" \
  sdk install platforms/android-41
check "sdk install: a broken-off install fails"   1 "the SDK has only an unfinished platforms/android-97" sdk install platforms/android-97
check "sdk install: an installed one is not installed again" 0 "platforms/android-40: already installed" sdk install platforms/android-40
# L-27: the SDK tool's output is read as it comes; nothing moving for LSK_SDK_STALL_MIN (here 1.2 s) stops it
cp "$T/local.conf" "$T/local.keep5"; printf 'LSK_SDK_STALL_MIN=0.02\n' >> "$T/local.conf"
AB="$T/sdk/cmdline-tools/latest/bin"
out="$(J sdk install ndk/90.0.1)"; rc=$?
if [[ $rc == 0 && "$out" == *" pass sdk install ndk/90.0.1"* && "$out" == *"[=============] 91%"* \
      && "$out" == *"sdk install ndk/90.0.1: "*" so far, 0 MB on disk; the SDK tool: ["* ]]
then echo "PASS L-27: a slow install that keeps moving is never cut, and says how far it got"
else echo "FAIL L-27: a slow install (exit $rc): $(tail -4 <<< "$out")"; fails=$((fails + 1)); fi
rm -rf "$T/sdk/ndk/90.0.1"; cp "$T/local.conf" "$T/local.keep6"; printf 'LSK_SDK_MAX_MIN=0.01\n' >> "$T/local.conf"
out="$(J sdk install ndk/90.0.1)"; rc=$?
if [[ $rc == 1 && "$(tail -2 <<< "$out" | head -1)" == "RESULT "*" aborted too-long: sdk install ndk/90.0.1 after="*"s on-disk=0MB" \
      && "$out" == *"still running after 0s, the most a sdk install ndk/90.0.1 may take (LSK_SDK_MAX_MIN)"* ]]
then echo "PASS L-27: an install still moving at LSK_SDK_MAX_MIN is stopped: aborted too-long"
else echo "FAIL L-27: an install past LSK_SDK_MAX_MIN (exit $rc): $(tail -4 <<< "$out")"; fails=$((fails + 1)); fi
rm -rf "$T/sdk/ndk/90.0.1"; cp "$T/local.keep6" "$T/local.conf"
touch "$AB/android.stall"
out="$(J sdk install ndk/91.0.1)"; rc=$?
if [[ $rc == 1 && "$(tail -2 <<< "$out" | head -1)" == "RESULT "*" aborted stalled: sdk install ndk/91.0.1 after=1s on-disk=0MB" \
      && "$out" == *"sdk install ndk/91.0.1: stopped after 1s: no new output from the SDK tool, no new bytes in its folders and next to nothing written by it for 1s (LSK_SDK_STALL_MIN=0.02)"* \
      && "$out" == *"the SDK tool's last lines:"$'\n'"  Downloading ndk/91.0.1"* \
      && "$out" == *"left behind: no ndk/91.0.1 folder; sending the same sdk install again starts over"* && "$out" != *Traceback* \
      && "$out" != *"ERROR lsk-job"* ]] && ls -d "$T/home/lsk/sdk-half/ndk_91.0.1."*/.installer >/dev/null 2>&1
then echo "PASS L-27: a stalled install is stopped: aborted stalled, the tool's last lines, its .installer moved aside"
else echo "FAIL L-27: a stalled install (exit $rc): $(tail -6 <<< "$out")"; fails=$((fails + 1)); fi
if ! kill -0 "$(cat "$AB/android.pid")" 2>/dev/null; then echo "PASS L-27: the stalled tool is gone (it never writes the SDK after the lock is free)"
else echo "FAIL L-27: the stalled tool still runs"; kill "$(cat "$AB/android.pid")"; fails=$((fails + 1)); fi
rm -f "$AB/android.stall"
check "L-27: the same install again starts over"  0 " pass sdk install ndk/91.0.1" sdk install ndk/91.0.1
check "L-27: a stalled install that left more than .installer: left, the next one said" 1 \
  "left behind: ndk/92.0.1 holds .installer, source.part (1 files, 0 MB); sending the same sdk install again waits until that folder has been still for 30 minutes" \
  sdk install ndk/92.0.1
check "L-27: ... and the same install again waits"  1 "ndk/92.0.1: being installed on $(hostname) right now" sdk install ndk/92.0.1
rm -rf "$T/sdk/ndk/91.0.1" "$T/sdk/ndk/92.0.1" "$T/sdk/ndk/90.0.1"
touch "$AB/android.hang"
out="$(J sdk list)"; rc=$?
if [[ $rc == 1 && "$(tail -1 <<< "$out")" == "RESULT sdk list fail stalled after=1s" && "$out" == *"  Downloading --all"* \
      && "$out" != *"ERROR lsk-job"* ]]
then echo "PASS L-27: a stalled sdk list ends with a fail line, the tool's last lines before it"
else echo "FAIL L-27: a stalled sdk list (exit $rc): $(tail -4 <<< "$out")"; fails=$((fails + 1)); fi
check "L-27: avd images with a stalled list: the downloadable images unknown" 0 \
  "can be downloaded by avd create (1-2 GB each): unknown: the SDK tool's list was stopped after 1s: no new output" avd images
rm -f "$AB/android.hang"; cp "$T/local.keep5" "$T/local.conf"
rm -rf "$T/sdk/platforms/android-41" "$T/sdk/platforms/android-97"
# a build that lacks an SDK package: named, and with LSK_SDK_AUTO_INSTALL=on (default) installed, then built again
mkdir -p "$T/home/lsk/ws/lsktest/SdkProj"
cat > "$T/home/lsk/ws/lsktest/SdkProj/gradlew" <<EOF
#!/bin/sh
echo "SDKBUILD" >> "$T/sdkbuild.calls"
if [ -f "\$ANDROID_HOME/platforms/android-50/package.xml" ] && [ -z "\$NEED_NDK" ]; then echo "BUILD SUCCESSFUL"; exit 0; fi
echo "FAILURE: Build failed with an exception."
echo "* What went wrong:"
echo "Could not determine the dependencies of task ':app:compileDebugJavaWithJavac'."
echo "> Failed to install the following SDK components:"
if [ -n "\$NEED_NDK" ]; then echo "      ndk;27.0.1 NDK (Side by side) 27.0.1"; else echo "      platforms;android-50 Android SDK Platform 50"; fi
echo "  The SDK directory is not writable (\$ANDROID_HOME)"
echo "BUILD FAILED in 1s"
exit 1
EOF
cp "$T/local.conf" "$T/local.keep3"; echo "LSK_SDK_AUTO_INSTALL=off" >> "$T/local.conf"
check "gradle: a missing SDK package is named, with how to get it" 1 \
  "missing on $(hostname): the build needs platforms/android-50, which $(hostname)'s SDK does not have. The box's SDK is read-only" \
  gradle SdkProj :app:assembleDebug
check "gradle: with auto install off it says so"  1 "LSK_SDK_AUTO_INSTALL is off" gradle SdkProj :app:assembleDebug
[[ -e "$T/sdk/platforms/android-50" ]] && { echo "FAIL auto install off: the package was installed"; fails=$((fails + 1)); } \
  || echo "PASS gradle: with auto install off nothing is installed"
cp "$T/local.keep3" "$T/local.conf"; rm -f "$T/sdkbuild.calls"
check "gradle: auto install installs the missing platform" 0 "platforms/android-50: installed" gradle SdkProj :app:assembleDebug
if [[ "$(grep -c SDKBUILD "$T/sdkbuild.calls")" == 2 && -f "$T/sdk/platforms/android-50/package.xml" ]] \
   && grep -q "building again" "$T/home/lsk/logs/$(ls -t "$T/home/lsk/logs" | grep -m1 'gradle')"
then echo "PASS gradle: built again once, after the install"
else echo "FAIL gradle auto install: $(cat "$T/sdkbuild.calls" 2>&1)"; fails=$((fails + 1)); fi
last="$(ls -t "$T/home/lsk/jobs" | grep -m1 '\.json$')"     # its record (its .changes ends after it)
if grep -q '"status": "pass"' "$T/home/lsk/jobs/$last"; then echo "PASS gradle: the job passes after the second build"
else echo "FAIL gradle auto install record: $(cat "$T/home/lsk/jobs/$last")"; fails=$((fails + 1)); fi
rm -f "$T/sdkbuild.calls"
check "gradle: an NDK is not installed by a build, only named" 1 "the build needs ndk/27.0.1" \
  gradle SdkProj env=NEED_NDK=1 :app:assembleDebug
if [[ "$(grep -c SDKBUILD "$T/sdkbuild.calls")" == 1 && ! -e "$T/sdk/ndk/27.0.1" ]]; then echo "PASS gradle: no install, no second build for an NDK"
else echo "FAIL gradle NDK: $(cat "$T/sdkbuild.calls")"; fails=$((fails + 1)); fi
mkdir -p "$T/home/lsk/ws/lsktest/TProj"
printf '#!/bin/sh\necho "Unable to download toolchain matching the requirements ({languageVersion=29})"\nexit 1\n' \
  > "$T/home/lsk/ws/lsktest/TProj/gradlew"
check "gradle: a missing JDK gets a hint naming the box's JDKs" 1 "hint: the build wants a JDK the box does not have" \
  gradle TProj :app:assembleDebug
check "gradle: a missing JDK is written down for the SERVER's user" 1 "missing: jdk 29, already written down for $(hostname)'s user" \
  gradle TProj :app:assembleDebug
if [[ "$(grep -c "^jdk 29  # a CLIENT's build asked for it" "$T/home/lsk/setup-requests.txt")" == 1 ]]
then echo "PASS gradle: setup-requests.txt holds the JDK once"
else echo "FAIL gradle: setup-requests.txt: $(cat "$T/home/lsk/setup-requests.txt")"; fails=$((fails + 1)); fi
# Local use beside Lanstoke's own builds: hold names only its first match; when that is a Lanstoke build (a dir in
# the workspaces), lsk-job looks for other Gradle wrappers itself.
printf 'gradle|unknown||?|gradle chain pid 99999 in %s\n' "$(realpath "$T/home/lsk/ws/lsktest/SlowProj" 2>/dev/null || echo "$T/home/lsk/ws/lsktest/SlowProj")" > "$T/busy-gradle"
check "gradle: another Lanstoke build is not local use" 0 "RESULT" gradle GProj :app:assembleDebug
mkdir -p "$T/elsewhere"; (cd "$T/elsewhere" && exec sleep 30) & LOCALPID=$!
sleep 0.3; echo "$LOCALPID" > "$T/sdk/platform-tools/pgrep.pids"
check "gradle: a local build behind Lanstoke's own is local use" 2 "in local use: a Gradle build of this host's user" \
  gradle GProj :app:assembleDebug
kill "$LOCALPID" 2>/dev/null; rm -f "$T/sdk/platform-tools/pgrep.pids" "$T/busy-gradle"
# S-7: a build that prints without end: its answer and its log keep their first and their last part, and say what was
# dropped between them; its RESULT still comes
mkdir -p "$T/home/lsk/ws/lsktest/FloodProj"
printf '#!/bin/sh\necho FIRST-LINE-OF-THE-BUILD\nyes "a build line that goes on" | head -c 3000000\necho LAST-LINE-OF-THE-BUILD\necho BUILD SUCCESSFUL\n' \
  > "$T/home/lsk/ws/lsktest/FloodProj/gradlew"
cp "$T/local.conf" "$T/local.flood"; printf 'LSK_LOG_MAX_MB=1\n' >> "$T/local.conf"
out="$(J gradle FloodProj :a:b)"; rc=$?; cp "$T/local.flood" "$T/local.conf"
id="$(grep -oE '^RESULT [^ ]+' <<<"$out" | cut -d' ' -f2)"; lf="$T/home/lsk/logs/$id.log"
if [[ $rc == 0 && ${#out} -lt 1100000 && "$out" == *FIRST-LINE-OF-THE-BUILD*"dropped: "*" bytes of this output here (it passed LSK_LOG_MAX_MB=1): its first "*LAST-LINE-OF-THE-BUILD*"RESULT $id pass"* ]] \
   && [[ -f "$lf" && $(stat -c %s "$lf") -lt 1100000 ]] && grep -q "^dropped: " "$lf" && grep -q LAST-LINE-OF-THE-BUILD "$lf"
then echo "PASS S-7: a flood of build output: the answer and the job log stop at LSK_LOG_MAX_MB, first and last part kept, RESULT after"
else echo "FAIL S-7: build output flood (exit $rc, answer ${#out} bytes, log $(stat -c %s "$lf" 2>/dev/null))"; echo "$out" | grep -E '^(dropped|RESULT)' | sed 's/^/     /'; fails=$((fails + 1)); fi
# M-3 step 2: a job's change lines (jobs/<id>.changes, what follow sends): a build of 2,000 tasks. The first run has
# no run like it before: its phases only, and its record keeps its task count. The second (the same words) counts its
# tenths against that, stalls once (quiet after 1.2 s here) and runs past 1.5 times the first's time: late. Each ends
# with its RESULT line, written last (its job.log in _out by then)
mkdir -p "$T/home/lsk/ws/lsktest/FollowProj"
printf '#!/bin/sh\ni=0\nwhile [ $i -lt 2000 ]; do i=$((i+1)); echo "> Task :app:t$i"; [ $((i %% 200)) = 0 ] && sleep 0.15; done\n[ -e "%s/follow.stall" ] && sleep 4\necho BUILD SUCCESSFUL\n' \
  "$T" > "$T/home/lsk/ws/lsktest/FollowProj/gradlew"
chg() { cat "$T/home/lsk/jobs/$1.changes" 2>/dev/null; }
out="$(LSK_WATCH_QUIET_S=1.2 J gradle FollowProj :app:assembleDebug)"; rc=$?
id1="$(grep -oE '^RESULT [^ ]+' <<<"$out" | cut -d' ' -f2)"; c1="$(chg "$id1")"
if [[ $rc == 0 && "$(jq -r .tasks "$T/home/lsk/jobs/$id1.json")" == 2000 ]] && grep -q "^job $id1 phase=queue t=" <<<"$c1" \
   && grep -qE "^job $id1 phase=build t=[0-9]+s$" <<<"$c1" && grep -q "^job $id1 phase=report t=" <<<"$c1" \
   && ! grep -qE 'tasks=|eta~' <<<"$c1" && [[ "$(tail -1 <<<"$c1")" == "RESULT $id1 pass exit=0 "* ]] \
   && [[ $(grep -c '^RESULT ' <<<"$c1") == 1 && -e "$T/home/lsk/ws/lsktest/_out/$id1/job.log" ]]
then echo "PASS M-3: a job's change lines: its phases; no tenths or ETA without a run like it; its record counts its 2000 tasks; its RESULT last"
else echo "FAIL M-3: first run's change lines (exit $rc): $c1 / tasks=$(jq -r .tasks "$T/home/lsk/jobs/$id1.json" 2>&1)"; fails=$((fails + 1)); fi
touch "$T/follow.stall"
out="$(LSK_WATCH_QUIET_S=1.2 J gradle FollowProj :app:assembleDebug)"; rc=$?; rm -f "$T/follow.stall"
id2="$(grep -oE '^RESULT [^ ]+' <<<"$out" | cut -d' ' -f2)"; c2="$(chg "$id2")"
if [[ $rc == 0 && $(wc -l <<<"$c2") -le 19 ]] && grep -qE "^job $id2 phase=build t=[0-9]+s tasks=[0-9]+/~2000 eta~[0-9]+s$" <<<"$c2" \
   && (( $(grep -cE "^job $id2 tasks=[0-9]+/~2000 t=" <<<"$c2") >= 3 )) && grep -q "^job $id2 tasks=2000/~2000 t=" <<<"$c2" \
   && grep -qE "^job $id2 stalled quiet=[0-9]+s phase=build last=> Task :app:t2000$" <<<"$c2" \
   && grep -qE "^job $id2 late t=[0-9]+s ran=[0-9]+s usual~[0-9]+s$" <<<"$c2" && [[ "$(tail -2 <<<"$c2" | head -1)" == "job $id2 phase=report t="* ]] \
   && [[ "$(tail -1 <<<"$c2")" == "RESULT $id2 pass exit=0 "* ]]
then echo "PASS M-3: a run like one before: its tenths against its 2000 tasks, an ETA, one stall, late, its RESULT; at most 19 lines ($(wc -l <<<"$c2"))"
else echo "FAIL M-3: second run's change lines (exit $rc):"; sed 's/^/     /' <<<"$c2"; fails=$((fails + 1)); fi
# lsk-logcap: what keeps a box's log at its size, outside the box; the box's side of it is a pipe
LC="$(dirname "$JOB")/lsk-logcap"
python3 -I "$LC" "$T/cap.log" 100000 -- sh -c 'echo BOX-FIRST; yes "a box line" | head -c 1000000; echo; echo BOX-LAST; exit 3'; rc=$?
if [[ $rc == 3 && $(stat -c %s "$T/cap.log") -lt 100300 && "$(head -1 "$T/cap.log")" == BOX-FIRST && "$(tail -1 "$T/cap.log")" == BOX-LAST ]] \
   && grep -q "^dropped: [0-9]* bytes of this log here" "$T/cap.log"
then echo "PASS S-7: lsk-logcap: first part, a dropped line, last part; its command's exit code"
else echo "FAIL S-7: lsk-logcap (exit $rc, $(stat -c %s "$T/cap.log") bytes)"; fails=$((fails + 1)); fi
python3 -I "$LC" "$T/cap2.log" 100000 -- sh -c 'yes "reopened" | head -c 999999 > /proc/self/fd/1; readlink /proc/self/fd/1 | sed "s/:.*//" > /proc/$$/fd/1'
if [[ $(stat -c %s "$T/cap2.log") -lt 100300 && "$(tail -1 "$T/cap2.log")" == pipe ]] && grep -q "^dropped: " "$T/cap2.log"
then echo "PASS S-7: lsk-logcap: a command that reopens its stdout (/proc/self/fd/1) reaches only the pipe, never the log file"
else echo "FAIL S-7: lsk-logcap reopened stdout: $(stat -c %s "$T/cap2.log") bytes, last line $(tail -1 "$T/cap2.log")"; fails=$((fails + 1)); fi
python3 -I "$LC" "$T/cap.log" 100000 -- echo AGAIN
if [[ "$(cat "$T/cap.log")" == AGAIN && "$(tail -1 "$T/cap.log.1")" == BOX-LAST ]]
then echo "PASS S-7: lsk-logcap: a log already at its size moves to .1 at the next start"
else echo "FAIL S-7: lsk-logcap rotation: $(head -c 200 "$T/cap.log")"; fails=$((fails + 1)); fi
head -c 30000 /dev/zero | tr '\0' z > "$T/cap3.log"; echo >> "$T/cap3.log"          # an earlier run's, with room left
python3 -I "$LC" "$T/cap3.log" 100000 -- sh -c 'echo RUN2-FIRST; yes "a box line" | head -c 200000; echo; echo RUN2-LAST'
if [[ $(stat -c %s "$T/cap3.log") -lt 100300 && "$(head -c 5 "$T/cap3.log.1")" == zzzzz && "$(tail -1 "$T/cap3.log")" == RUN2-LAST ]] \
   && grep -q "^dropped: " "$T/cap3.log"
then echo "PASS S-7: lsk-logcap counts what earlier runs left: it moves the log to .1 before a write would pass its size"
else echo "FAIL S-7: lsk-logcap with an earlier run's log: $(stat -c %s "$T/cap3.log") bytes, .1 $(head -c 20 "$T/cap3.log.1" 2>&1)"; fails=$((fails + 1)); fi
head -c 100000 /dev/zero | tr '\0' z > "$T/cap4.log"
python3 -I "$LC" "$T/cap4.log" 100000 -- sleep 2 2>>"$T/cap4.log" & LP=$!
sleep 1; err="$(readlink "/proc/$LP/fd/2")"; wait "$LP"
if [[ "$err" == "$T/cap4.log" && -e "$T/cap4.log.1" ]]; then echo "PASS S-7: lsk-logcap's own stderr follows its log to the new file"
else echo "FAIL S-7: lsk-logcap's stderr after a rotation: $err"; fails=$((fails + 1)); fi
# Gradle slots (LSK_MAX_GRADLE) and the project lock
mkdir -p "$T/home/lsk/ws/lsktest/SlowProj"
printf '#!/bin/sh\ntouch "%s/slow.started"\nsleep 4\necho BUILD SUCCESSFUL\n' "$T" > "$T/home/lsk/ws/lsktest/SlowProj/gradlew"
slow() { rm -f "$T/slow.started"; J gradle SlowProj :a:b > "$T/slow.out" & SLOW=$!
         for _ in $(seq 1 50); do [[ -e "$T/slow.started" ]] && break; sleep 0.2; done; }
cp "$T/local.conf" "$T/local.slots"; printf 'LSK_MAX_GRADLE=2\nLSK_GRADLE_MIN_MB=1\n' >> "$T/local.conf"
slow
check "slots: a second build runs beside the first (LSK_MAX_GRADLE=2)" 0 " pass exit=0" gradle GProj :app:assembleDebug
check "slots: never two jobs in one project"   2 "busy: $(hostname)/proj@lsktest@SlowProj held by lsktest" gradle SlowProj :a:b
check "slots: status counts the running build" 0 "gradle jobs 1/2 running" status
wait "$SLOW"; if grep -q " pass exit=0" "$T/slow.out"; then echo "PASS slots: the first build ends normally"
else echo "FAIL slots: first build: $(tail -2 "$T/slow.out")"; fails=$((fails + 1)); fi
# two builds started at once, two slots, no wait (LSK_QUEUE_MIN=0): both run, three times over, and with queue=no (the
# memory beside a build that took a slot meanwhile: in process, "taken meanwhile")
for p in TwinA TwinB; do mkdir -p "$T/home/lsk/ws/lsktest/$p"; printf '#!/bin/sh\nsleep 0.5\necho BUILD SUCCESSFUL\n' > "$T/home/lsk/ws/lsktest/$p/gradlew"; done
twins() {   # <words after the project>: TwinA and TwinB at once, ROUNDS (3) times; per round: how many passed, the first REFUSE
  local i a b out=""
  for i in $(seq 1 "${ROUNDS:-3}"); do
    CPUS=16 MEM=1000 JH gradle TwinA "$@" > "$T/twinA.out" & a=$!
    CPUS=16 MEM=1000 JH gradle TwinB "$@" > "$T/twinB.out" & b=$!
    wait "$a" "$b"
    out+="$(cat "$T/twinA.out" "$T/twinB.out" | grep -c ' pass exit=0') $(cat "$T/twinA.out" "$T/twinB.out" | grep -m1 '^REFUSE')|"
  done
  echo "$out"
}
out="$(twins :a:b)"
[[ "$out" == "2 |2 |2 |" ]] && echo "PASS slots: two builds started at once (LSK_MAX_GRADLE=2, LSK_QUEUE_MIN=0): both run, 3 times" \
  || { echo "FAIL slots: two builds at once: $out"; fails=$((fails + 1)); }
out="$(twins queue=no :a:b)"
[[ "$out" == "2 |2 |2 |" ]] && echo "PASS slots: two queue=no builds started at once: both run, 3 times" \
  || { echo "FAIL slots: two queue=no builds at once: $out"; fails=$((fails + 1)); }
# the race of looks and takes: the same 20 times, while 3 other processes look at the slots (lock_held) in a tight
# loop, as status and other jobs do. A look holds a free slot for a moment against a take: a take that fails is tried
# again for about TAKE_S, and looks never see each other as a holder, so both builds run every round. (The code before,
# exclusive looks and each slot tried once a round: a build refused in 5 of 60 such rounds, in each of 3 runs of 20.)
cat > "$T/prober.py" <<'EOF'
import importlib.util, sys, time
from pathlib import Path
pkg = Path(sys.argv[1]).parent / "lsk_job"
spec = importlib.util.spec_from_file_location("lsk_job", pkg / "__init__.py", submodule_search_locations=[str(pkg)])
sys.modules["lsk_job"] = mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
from lsk_job import locks
end = time.monotonic() + float(sys.argv[2])
while time.monotonic() < end:
    for slot in locks.gradle_slots():
        locks.lock_held(slot)
EOF
probers=()
for _ in 1 2 3; do
  HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" LSK_PEER=lsktest python3 -I -B "$T/prober.py" "$JOB" 300 \
    > /dev/null 2>&1 & probers+=($!)
done
out="$(ROUNDS=20 twins :a:b)"
kill "${probers[@]}" 2>/dev/null; wait "${probers[@]}" 2>/dev/null
[[ "$out" == "$(printf '2 |%.0s' $(seq 1 20))" ]] \
  && echo "PASS slots: two builds at once, 20 rounds, 3 other processes looking at the slots in a tight loop: both run every round" \
  || { echo "FAIL slots: two builds at once beside looks: $(tr '|' '\n' <<<"$out" | grep -v '^2 $' | head -3 | tr '\n' '|')"; fails=$((fails + 1)); }
printf 'LSK_GRADLE_MIN_MB=99999999\n' >> "$T/local.conf"
slow
check "slots: a build beside another needs LSK_GRADLE_MIN_MB" 2 "a build beside them needs 99999999 MB" gradle GProj :app:assembleDebug
wait "$SLOW"
cp "$T/local.slots" "$T/local.conf"
slow
check "slots: one slot (the default): the second build is refused" 2 "busy: $(hostname)/gradle held by lsktest" gradle GProj :app:assembleDebug
wait "$SLOW"
# L-22: queue=no: where the job would wait (its project, a Gradle slot; a minute here), refused at once, before an ACK
printf 'LSK_QUEUE_MIN=1\n' >> "$T/local.conf"
slow
out="$(J gradle SlowProj queue=no :a:b)"; rc=$?
if [[ $rc == 2 && "$out" == "REFUSE busy (queue=no): $(hostname)/proj@lsktest@SlowProj held by lsktest"* && "$out" != *ACK* ]]
then echo "PASS L-22: queue=no: the project held: refused at once, before an ACK"
else echo "FAIL L-22: queue=no, project (exit $rc): $out"; fails=$((fails + 1)); fi
out="$(J gradle GProj :app:assembleDebug queue=no)"; rc=$?
if [[ $rc == 2 && "$out" == "REFUSE busy (queue=no): $(hostname)/gradle held by lsktest"* && "$out" != *QUEUED* ]]
then echo "PASS L-22: queue=no anywhere among the words: every Gradle slot held: refused at once"
else echo "FAIL L-22: queue=no, slot (exit $rc): $out"; fails=$((fails + 1)); fi
wait "$SLOW"
cp "$T/lsk.conf.base" "$T/local.conf"
# remove: a project, the results of finished jobs, uploads; never while it builds, never through a link
W="$T/home/lsk/ws/lsktest"
cp "$T/local.slots" "$T/local.conf"          # no sandbox here, as for the slot checks
slow
SID="$(python3 -I -c 'import glob, json, sys
print(next(d["id"] for d in map(lambda f: json.load(open(f)), glob.glob(sys.argv[1] + "/*.json")) if d["status"] == "running"))' \
  "$T/home/lsk/jobs")"
check "remove: refused while a job builds in the project" 2 "busy: $(hostname)/proj@lsktest@SlowProj" remove SlowProj
check "remove _out <a running job>: refused"   2 "job $SID is running" remove _out "$SID"
check "remove _out: the finished jobs' results go" 0 "kept those of your running jobs: $SID" remove _out
wait "$SLOW"
if [[ "$(ls "$W/_out")" == "$SID" ]] && grep -q "^RESULT $SID pass" "$W/_out/$SID/job.log"
then echo "PASS remove _out: a running job's folder stays; its job.log ends with its RESULT"
else echo "FAIL remove _out: $(ls "$W/_out" | head -3) $(tail -2 "$W/_out/$SID/job.log" 2>&1)"; fails=$((fails + 1)); fi
mkdir -p "$W/RmProj/app/build" "$T/home/lsk/pushed/lsktest"; head -c 3000000 /dev/zero > "$W/RmProj/app/build/big"
touch "$T/home/lsk/pushed/lsktest/RmProj"
check "remove: a project, with its size"       0 "removed project RmProj from your workspace on $(hostname) (3 MB)" remove RmProj
if [[ ! -e "$W/RmProj" && ! -e "$T/home/lsk/pushed/lsktest/RmProj" ]]; then echo "PASS remove: the project and its push stamp are gone"
else echo "FAIL remove: RmProj is still there"; fails=$((fails + 1)); fi
check "remove: no such project"                2 "no project 'RmProj'" remove RmProj
check "remove: not a project name"             2 "usage: remove" remove ../GProj
check "remove: _out takes one job id at most"  2 "usage: remove" remove _out a b
check "remove: _in takes no more words"        2 "usage: remove" remove _in x
mkdir -p "$T/victim"; echo keep > "$T/victim/keep"; ln -s "$T/victim" "$W/LinkProj"
mkdir -p "$T/victim/app/build"; echo > "$T/victim/gradlew"; chmod 600 "$T/victim/gradlew"
check "S-4: a project that is a link is refused (gradle)" 2 "'LinkProj' in your workspace is a link, not a project folder" gradle LinkProj :a
check "S-4: a project that is a link is refused (clean)" 2 "'LinkProj' in your workspace is a link, not a project folder" clean LinkProj
if [[ -d "$T/victim/app/build" && "$(stat -c %a "$T/victim/gradlew")" == 600 ]] && ! J projects | grep -q '^LinkProj '
then echo "PASS S-4: the folder a project link names keeps its builds and modes; projects does not list the link"
else echo "FAIL S-4: the folder a project link names was changed, or listed"; fails=$((fails + 1)); fi
rm -rf "$T/victim/app" "$T/victim/gradlew"
check "remove: a project that is a symlink: only the link goes" 0 "removed the link LinkProj" remove LinkProj
mv "$W/_out" "$W/_out.real"; ln -s "$T/victim" "$W/_out"
check "remove _out: a symlink is refused"      2 "_out is a symlink" remove _out
rm "$W/_out"; mv "$W/_out.real" "$W/_out"
if [[ -e "$T/victim/keep" ]]; then echo "PASS remove: nothing behind a link was deleted"
else echo "FAIL remove: deleted through a link"; fails=$((fails + 1)); fi
mkdir -p "$W/_in"; echo x > "$W/_in/a.apk"
check "remove _in: uploads"                    0 "upload(s) from _in/" remove _in
if [[ -z "$(ls -A "$W/_in")" ]]; then echo "PASS remove _in: _in is empty"; else echo "FAIL remove _in: $(ls "$W/_in")"; fails=$((fails + 1)); fi
cp "$T/lsk.conf.base" "$T/local.conf"

HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I -B - "$JOB" <<'PY' || fails=$((fails + 1))
import hashlib, importlib, importlib.machinery, importlib.util, json, os, sys, time, types
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
entry = importlib.util.module_from_spec(spec); spec.loader.exec_module(entry)   # loads the package lsk_job
MODS = [importlib.import_module(f"lsk_job.{n}") for n in sys.modules["lsk_job"].MODULES]
class Modules:
    """m.<name>: lsk-job's name, read from and patched in the one module that defines it, so a patch
    reaches every caller (the modules call each other as <module>.<name>)."""
    def _home(self, name):
        for mod in MODS:
            if name in vars(mod) and not isinstance(vars(mod)[name], types.ModuleType):
                return mod
        for mod in MODS:                     # a standard module (m.time.sleep = ...): one object everywhere
            if name in vars(mod):
                return mod
        raise AttributeError(name)
    def __getattr__(self, name):
        return getattr(self._home(name), name)
    def __setattr__(self, name, value):
        setattr(self._home(name), name, value)
m = Modules()
bad = 0
def ok(name, cond):
    global bad
    print(("PASS " if cond else "FAIL ") + name); bad += 0 if cond else 1
proj = m.WS / "Proj"; (proj / "app" / "build" / "outputs" / "apk").mkdir(parents=True)
(proj / "gradlew").write_text("")
(proj / "app" / "build" / "outputs" / "apk" / "in-tree.apk").write_text("x")
root = m.box_tmp() / "myapp-build-abc"
(root / "app-android" / "outputs" / "apk" / "full" / "debug").mkdir(parents=True)
(root / "app-android" / "outputs" / "apk" / "full" / "debug" / "app.apk").write_text("apk")
(root / "app-android" / "intermediates" / "deep" / "a" / "b" / "test-results").mkdir(parents=True)
(root / "core-lib" / "test-results" / "test").mkdir(parents=True)
(root / "core-lib" / "test-results" / "test" / "TEST-x.xml").write_text(
    '<testsuite name="x" tests="5" failures="1" errors="0"><testcase name="t1" classname="a.X"><failure/></testcase></testsuite>')
os.symlink("/etc", root / "evil")
m.JOB_ID = "test-job"; (m.OUT / m.JOB_ID).mkdir(parents=True, exist_ok=True)
names = sorted(str(n) for _, n in m.build_dirs(proj))
ok("build dirs: in-tree and relocated, no deep or symlinked ones",
   names == ["Proj/app/build", "_tmp/myapp-build-abc/app-android", "_tmp/myapp-build-abc/core-lib"])
arts = m.collect(proj, time.time() - 5)
ok("collect returns both APKs", len(arts) == 2 and any("_tmp/myapp-build-abc/app-android" in a for a, _, _ in arts))
ok("collect: each package's sha256 and size, from the copy in _out",
   all(h == hashlib.sha256((m.WS / a).read_bytes()).hexdigest() and n == (m.WS / a).stat().st_size
       for a, h, n in arts))
# Step 1.8: a release build's R8 mapping and native debug symbols come back too, for the Play upload (files, not packages)
rel = proj / "app" / "build" / "outputs"
(rel / "mapping" / "release").mkdir(parents=True); (rel / "mapping" / "release" / "mapping.txt").write_text("a.B -> a:\n")
(rel / "native-debug-symbols" / "release").mkdir(parents=True)
(rel / "native-debug-symbols" / "release" / "native-debug-symbols.zip").write_bytes(b"PK\x05\x06" + bytes(18))
arts = m.collect(proj, time.time() - 5)
got = m.OUT / "test-job" / "Proj" / "app" / "build" / "outputs"
ok("collect: a release's outputs/mapping (mapping.txt) and outputs/native-debug-symbols come back, as no artifact: line",
   (got / "mapping" / "release" / "mapping.txt").read_text() == "a.B -> a:\n"
   and (got / "native-debug-symbols" / "release" / "native-debug-symbols.zip").read_bytes()[:4] == b"PK\x05\x06"
   and len(arts) == 2 and not any("mapping" in a or "native-debug" in a for a, _, _ in arts))
ok("test summary reads the relocated XML", m.test_summary(proj, time.time() - 5) == (5, 1, ["a.X#t1"]))
agp = m.WS / "TEST-agp.xml"     # AGP's connected tests: one file a device, a <testsuites> root over each class
agp.write_text('<?xml version="1.0"?>\n<testsuites tests="9" failures="1" errors="0" skipped="2">\n'
               '  <testsuite name="a.A" tests="2" failures="0" errors="0"><testcase name="t" classname="a.A" /></testsuite>\n'
               '  <testsuite name="b.B" tests="7" failures="1" errors="0">\n'
               '    <testcase name="u" classname="b.B" time="1">\n      <failure>boom</failure></testcase></testsuite>\n</testsuites>\n')
ok("test counts: a <testsuites> root's totals, not its first class's", m.suite_counts(agp) == (9, 1, ["b.B#u"]))
agp.write_text('<testsuites><testsuite name="a" tests="2" failures="0" errors="1"/>'
               '<testsuite name="b" tests="3" failures="1" errors="0"/></testsuites>')
ok("test counts: a root without totals sums every <testsuite>", m.suite_counts(agp)[:2] == (5, 2))
nr = m.not_run_tests(proj, "> Task :core-lib:test UP-TO-DATE\n> Task :x:..:test UP-TO-DATE\n> Task :evil:test UP-TO-DATE\n")
ok("L-16: a relocated build's up-to-date test task is matched by its last name, never through .. or a link",
   nr[:3] == (5, 1, 1) and m.test_summary(proj, time.time() - 5, skip=nr[3]) == (0, 0, []))
# S-4: what the box can plant in a build's path, or under _out, is never followed
outside = m.HOME / "outside"; (outside / "apk" / "debug").mkdir(parents=True)
(outside / "apk" / "debug" / "stolen.apk").write_text("another peer's")
(proj / "lib" / "build").mkdir(parents=True); os.symlink(outside, proj / "lib" / "build" / "outputs")
(outside / "app" / "build").mkdir(parents=True); os.symlink(outside, outside / "app" / "build" / "outputs")
os.symlink(outside, m.WS / "LinkProj")
arts = m.collect(proj, time.time() - 5) + m.collect(m.WS / "LinkProj", time.time() - 5)
in_tree = sorted(a for a, _, _ in arts if "/_tmp/" not in a)        # build_dirs adds the box's /tmp builds each time
ok("S-4: collect never copies through a link in a build's path or at the project's name",
   in_tree == ["_out/test-job/Proj/app/build/outputs/apk/in-tree.apk"] and not list(m.OUT.glob("*/**/stolen.apk")))
if in_tree != ["_out/test-job/Proj/app/build/outputs/apk/in-tree.apk"]:
    print("     collected:", [a for a, _, _ in arts])
m.JOB_ID = "s4-job"; (m.OUT / "s4-job").mkdir()
os.symlink(outside, m.OUT / "s4-job" / "sub"); os.symlink(outside / "target.txt", m.OUT / "s4-job" / "f.txt")
m.out_write("sub/x.txt", "data"); m.out_write("f.txt", b"new")
ok("S-4: a link under _out/<id>/ is replaced by a folder or a file, its target untouched",
   not (outside / "x.txt").exists() and not (outside / "target.txt").exists()
   and (m.OUT / "s4-job" / "sub").is_dir() and not (m.OUT / "s4-job" / "sub").is_symlink()
   and (m.OUT / "s4-job" / "f.txt").read_text() == "new" and not (m.OUT / "s4-job" / "f.txt").is_symlink())
fifo = proj / "app" / "build" / "outputs" / "apk" / "fifo.apk"; os.mkfifo(fifo)
t0 = time.time(); r = m.out_copy(fifo.relative_to(m.WS), "fifo.apk", root=m.WS, want_hash=True)
ok("S-4: a FIFO at an APK's name is skipped, never waited on", r is None and time.time() - t0 < 5)
fifo.unlink(); m.JOB_ID = "test-job"
# S-4: every file lsk-job reads from the workspace (test reports, gradle.properties) is read following no link
tr = root / "core-lib" / "test-results" / "test"
(outside / "TEST-o.xml").write_text('<testsuite name="o" tests="40" failures="3" errors="0"></testsuite>')
os.symlink(outside / "TEST-o.xml", tr / "TEST-link.xml")
os.mkfifo(tr / "TEST-fifo.xml")
(outside / "results" / "test").mkdir(parents=True); (outside / "results" / "test" / "TEST-d.xml").write_text(
    '<testsuite name="d" tests="50" failures="5" errors="0"></testsuite>')
(proj / "app" / "build" / "test-results").unlink() if (proj / "app" / "build" / "test-results").is_symlink() else None
os.symlink(outside / "results", proj / "app" / "build" / "test-results")
t0 = time.time()
ok("S-4: test reports: a linked TEST-*.xml, a linked test-results folder and a FIFO are not read",
   m.test_summary(proj, time.time() - 3600) == (5, 1, ["a.X#t1"]) and time.time() - t0 < 5)
ok("S-4: suite_counts of a linked file or a FIFO: nothing", m.suite_counts(tr / "TEST-link.xml") == (0, 0, [])
   and m.suite_counts(tr / "TEST-fifo.xml") == (0, 0, []) and m.suite_counts(outside / "TEST-o.xml") == (0, 0, []))
nr = m.not_run_tests(proj, "> Task :app:test UP-TO-DATE\n")
ok("S-4: an up-to-date task's results through a linked test-results folder: not counted", nr[:3] == (0, 0, 0))
(tr / "TEST-link.xml").unlink(); (tr / "TEST-fifo.xml").unlink(); (proj / "app" / "build" / "test-results").unlink()
(outside / "gradle.properties").write_text("org.gradle.java.home=/opt/elsewhere-17\n")
os.symlink(outside / "gradle.properties", proj / "gradle.properties")
ok("S-4: a gradle.properties that is a link is not read", m.pinned_java_home(proj) is None)
(proj / "gradle.properties").unlink(); (proj / "gradle.properties").write_text("org.gradle.java.home=/opt/jdk-17\n")
ok("S-4: a gradle.properties of the project's own is read", m.pinned_java_home(proj) == "/opt/jdk-17")
(proj / "gradle.properties").unlink()
(outside / "victim.sh").write_text("x"); os.chmod(outside / "victim.sh", 0o600)
(proj / "gradlew").unlink(); os.symlink(outside / "victim.sh", proj / "gradlew")
ok("S-4: chmod of a gradlew that is a link: the file it names keeps its mode",
   not m.chmod_under(proj / "gradlew", 0o755) and (os.stat(outside / "victim.sh").st_mode & 0o777) == 0o600)
(proj / "gradlew").unlink(); (proj / "gradlew").write_text(""); os.chmod(proj / "gradlew", 0o600)
ok("S-4: chmod of the project's own gradlew", m.chmod_under(proj / "gradlew", 0o755)
   and (os.stat(proj / "gradlew").st_mode & 0o777) == 0o755)
(outside / "x" / "build").mkdir(parents=True); (proj / "sw").mkdir(); (proj / "sw" / "build").mkdir()
victim_build = proj / "sw" / "build"
os.rename(proj / "sw", proj / "sw-real"); os.symlink(outside / "x", proj / "sw")   # the box swaps a folder for a link
ok("S-4: removing a build folder whose path the box swapped for a link removes nothing",
   not m.remove_under(victim_build) and (outside / "x" / "build").is_dir())
ok("S-4: removing a build folder of the project's own", m.remove_under(proj / "sw-real" / "build")
   and not (proj / "sw-real" / "build").exists())
(proj / "sw").unlink(); os.rmdir(proj / "sw-real")
# a folder where a file is read: its type is checked on the fd before any read, and the fd is closed
fds = lambda: len(os.listdir("/proc/self/fd"))
(tr / "TEST-dir.xml").mkdir(); (proj / "gradle.properties").mkdir(); (proj / "dir.apk").mkdir()
n_fds = fds()
ok("S-4: a folder named TEST-*.xml is skipped, the verdict counted", m.test_summary(proj, time.time() - 3600) == (5, 1, ["a.X#t1"]))
ok("S-4: a folder named gradle.properties pins no JDK", m.pinned_java_home(proj) is None)
ok("S-4: copy_under of a folder: nothing copied", m.copy_under(proj / "dir.apk", m.HOME / "dir-copy.apk") is None
   and not (m.HOME / "dir-copy.apk").exists())
ok("S-4: read_under, copy_under and sha256_file of a folder leave no fd open", m.read_under(proj / "dir.apk") is None
   and fds() == n_fds)
try:
    m.sha256_file(proj / "dir.apk", root=m.WS); sha_dir = "hashed"
except OSError:
    sha_dir = "refused"
ok("S-4: sha256_file of a folder: refused, no fd left open", sha_dir == "refused" and fds() == n_fds)
(tr / "TEST-dir.xml").rmdir(); (proj / "gradle.properties").rmdir(); (proj / "dir.apk").rmdir()
# a path below the workspace that leads out of it through ..
(m.WS.parent.parent / "dotdot.txt").write_text("another peer's"); (proj / "own.txt").write_text("own")
ok("S-4: read_under of <workspace>/../../x: nothing read", m.read_under(m.WS / ".." / ".." / "dotdot.txt") is None
   and m.read_under(proj / ".." / "Proj" / "own.txt") is None and m.read_under(proj / "own.txt")[0] == b"own")
(proj / "own.txt").unlink()
ok("S-4: remove_under of <workspace>/../../x: nothing removed",
   not m.remove_under(m.WS / ".." / ".." / "dotdot.txt") and (m.WS.parent.parent / "dotdot.txt").exists())
(m.WS.parent.parent / "dotdot.txt").unlink()
# test_summary reads only what was written since the job started: an older file is not read at all
old_x = tr / "TEST-old.xml"; old_x.write_text('<testsuite name="old" tests="7" failures="0" errors="0"></testsuite>')
os.utime(old_x, (time.time() - 7200, time.time() - 7200))
ok("L-16: read_under(since=...) of a file written before: not read", m.read_under(old_x, since=time.time() - 60) is None
   and m.read_under(old_x)[0].startswith(b"<testsuite"))
old_x.unlink()
ok("gradle args drop --console=plain, keep --max-workers",
   m.gradle_args(["--console=plain", "--max-workers=2", ":app:test"]) == ["--max-workers=2", ":app:test"])
env, rest = m.split_env(["env=FIXTURES=src/x", ":a:test", "env=MODE=fast"])
ok("env words: split from the gradle words", env == {"FIXTURES": "src/x", "MODE": "fast"} and rest == [":a:test"])
for w in ("env=PATH=/x", "env=HOME=/x", "env=TMPDIR=/x", "env=JAVA_TOOL_OPTIONS=-x", "env=JDK_JAVA_OPTIONS=-x",
          "env=JAVA_OPTS=-x", "env=LD_PRELOAD=/x",
          "env=ANDROID_SERIAL=emulator-5556", "env=GRADLE_OPTS=-x", "env=ADB_VENDOR_KEYS=/x", "env=LSK_PEER=x",
          "env=lower=x", "env=A", "env=A=b c"):
    try:
        m.split_env([w]); ok(f"env word refused: {w}", False)
    except m.Refuse:
        pass
ok("env words: the box's own, JVM, loader, adb and Lanstoke names refused", True)
be = m.box_env(None, {"FOO": "1", "HOME": "/x"})
ok("env words: kept, and the box's own settings win", be["FOO"] == "1" and be["HOME"] != "/x")
try:
    m.split_env([f"env=V{i}=x" for i in range(17)]); ok("env words: at most 16", False)
except m.Refuse:
    ok("env words: at most 16", True)
ok("gradle args: a bare -P<name> (a switch) and --rerun are kept",
   m.gradle_args(["-Pdesktop", ":a:test", "--rerun", "-Pk=v"]) == ["-Pdesktop", ":a:test", "--rerun", "-Pk=v"])
try:
    m.gradle_args(["-Pa;b", ":a:b"]); ok("a bad -P word refused with the accepted form", False)
except m.Refuse as e:
    ok("a bad -P word refused with the accepted form", "-P<name> or -P<name>=<value>" in str(e))
try:
    m.gradle_args(["--max-workers=999", ":a:b"]); ok("--max-workers above the CPU count refused", False)
except m.Refuse:
    ok("--max-workers above the CPU count refused", True)
os.chmod(m.BOX_TMP, 0o755); m.box_tmp()
ok("box /tmp forced back to 0700", (os.stat(m.BOX_TMP).st_mode & 0o777) == 0o700)
log = ("> Task :x:compileKotlin FAILED\ne: file:///A.kt:1:1 Unresolved reference 'foo'.\nw: file:///B.kt:1:1 deprecated\n"
       "T > m FAILED\nFAILURE: Build failed with an exception.\n\n* What went wrong:\nExecution failed for task ':x'.\n"
       "> Compilation error.\n\n* Try:\n> Run with --stacktrace\nBUILD FAILED in 1s")
_, errs = m.build_errors(log)
ok("build errors keep e:, the failed task and test, the What went wrong block",
   any(l.startswith("e: ") for l in errs) and "T > m FAILED" in errs and "> Compilation error." in errs)
ok("build errors drop warnings and the Try block", not any(l.startswith(("w: ", "> Run with")) for l in errs))
seq, said = ["gradle chain pid 7", "gradle chain pid 7", ""], []
m.local_user = lambda res: seq.pop(0)
m.say = lambda *a: said.append(" ".join(map(str, a)))
m.time.sleep = lambda s: None
m.wait_local("gradle", 600)
ok("local use: one QUEUED line while busy, goes on when free", sum("QUEUED" in s for s in said) == 1 and not seq)
# Gradle slots in one process: two slots, a third refused; a stale .owner without its lock is not a build
m.CONF.update(LSK_MAX_GRADLE="2", LSK_GRADLE_MIN_MB="1")
(m.LOCKS / "gradle-2.owner").write_text("ghost x - 00:00:00\n")
ok("slots: a leftover .owner file alone is not a running build", m.building_peers() == [])
with m.GradleSlot(0) as a, m.GradleSlot(0) as b:
    ok("slots: two slots taken", {a.name, b.name} == {"gradle", "gradle-2"} and m.building_peers() == ["lsktest", "lsktest"])
    try:
        with m.GradleSlot(0):
            ok("slots: a third is refused", False)
    except m.Refuse as e:
        ok("slots: a third is refused, naming the holders", "held by lsktest" in str(e))
ok("slots: released", m.building_peers() == [])
# two builds started together: the slot this one found free is taken before its own take (here another open file holds
# "gradle", and the first look at it comes before that). Never refused while a slot is free: it takes "gradle-2"; and
# beside the build that took "gradle" it still needs LSK_GRADLE_MIN_MB (the look after its take counts that build)
import fcntl as _fcntl
real_held, looks = m.lock_held, []
def stale(name):
    looks.append(name)
    return False if name == "gradle" and looks.count("gradle") <= 1 else real_held(name)
other = open(m.LOCKS / "gradle.lock", "a+"); _fcntl.flock(other, _fcntl.LOCK_EX | _fcntl.LOCK_NB)
m.lock_held = stale
try:
    with m.GradleSlot(0) as a:
        ok("slots: the slot found free was taken meanwhile: the next free one is taken, no refusal", a.name == "gradle-2")
except m.Refuse as e:
    ok(f"slots: the slot found free was taken meanwhile: refused ({e})", False)
looks.clear(); keep_mem = m.mem_avail_mb; m.mem_avail_mb = lambda: 1000; m.CONF.update(LSK_GRADLE_MIN_MB="99999999")
try:
    with m.GradleSlot(0):
        ok("slots: taken meanwhile, too little memory beside that build: refused", False)
except m.Refuse as e:
    ok("slots: taken meanwhile, too little memory beside that build: refused for memory",
       "1 build(s) running and 1000 MB available; a build beside them needs 99999999 MB" in str(e))
m.lock_held, m.mem_avail_mb = real_held, keep_mem; m.CONF.update(LSK_GRADLE_MIN_MB="1")
_fcntl.flock(other, _fcntl.LOCK_UN); other.close()
ok("slots: released again", m.building_peers() == [])
# taking is the check: a slot is taken by its own flock, no look first. Every slot held for a moment (here by other
# open files, which the looks do not see): tried again after a short jittered pause, and taken; held for good: refused
# after about TAKE_S
peeks = [open(m.LOCKS / f"{n}.lock", "a+") for n in ("gradle", "gradle-2")]
for p in peeks:
    _fcntl.flock(p, _fcntl.LOCK_EX | _fcntl.LOCK_NB)
real_sleep, pauses = m.time.sleep, []
def let_go(sec):
    pauses.append(sec)
    for p in peeks:
        _fcntl.flock(p, _fcntl.LOCK_UN)
m.lock_held, m.time.sleep = (lambda name: False), let_go
with m.GradleSlot(0) as a:
    ok("slots: every slot held for a moment: taken after one short jittered pause",
       a.name == "gradle" and len(pauses) == 1 and m.TAKE_PAUSE_S[0] <= pauses[0] <= m.TAKE_PAUSE_S[1])
for p in peeks:
    _fcntl.flock(p, _fcntl.LOCK_EX | _fcntl.LOCK_NB)
m.time.sleep = real_sleep
t0 = m.time.monotonic()
try:
    with m.GradleSlot(0):
        ok("slots: every slot held for good: refused", False)
except m.Refuse as e:
    ok("slots: every slot held for good (the looks see none): refused after about TAKE_S",
       "held by another job that just started" in str(e) and m.TAKE_S <= m.time.monotonic() - t0 < m.TAKE_S + 1)
m.lock_held = real_held
for p in peeks:
    p.close()
ok("slots: released at last", m.building_peers() == [])
# a look (lock_held) is shared: another job's look in progress (a shared lock) is no holder, a holder's lock is; the
# slots count each holder once
look = open(m.LOCKS / "gradle.lock", "a+"); _fcntl.flock(look, _fcntl.LOCK_SH | _fcntl.LOCK_NB)
ok("slots: another job's look at a slot is not a holder", not m.lock_held("gradle") and m.building_peers() == [])
_fcntl.flock(look, _fcntl.LOCK_UN); _fcntl.flock(look, _fcntl.LOCK_EX | _fcntl.LOCK_NB)
ok("slots: a holder is one, however often looked at (two slots: the other is free)", m.lock_held("gradle")
   and m.lock_held("gradle") and m.building_peers() == ["?"] and "held by" not in m.GradleSlot(0).why_not())
_fcntl.flock(look, _fcntl.LOCK_UN); look.close()
# can start now: what the capacity line tells a CLIENT it may send at once (one emulator runs: fakeavd)
keep = dict(m.CONF), m.mem_avail_mb, m.local_user
m.CONF.update(LSK_MAX_GRADLE="2", LSK_GRADLE_MIN_MB="4000", LSK_MAX_EMUS="3", LSK_EMU_MIN_MB="3000")
m.local_user = lambda res: ""
def now(mb):
    m.mem_avail_mb = lambda: mb
    return m.capacity().split("can start now: ")[1]
ok("can start now: plenty of memory: every free slot", now(100000) == "gradle 2, emulators 2")
ok("can start now: memory for one build beside another, one emulator", now(5000) == "gradle 1 (memory), emulators 1 (memory)")
ok("can start now: an idle host starts its first build whatever the memory", now(1000) == "gradle 1 (memory), emulators 0 (memory)")
with m.GradleSlot(0):
    ok("can start now: a build running, memory for the next", now(100000) == "gradle 1, emulators 2")
    ok("can start now: a build running, too little memory beside it", now(3000) == "gradle 0 (memory), emulators 1 (memory)")
    m.mem_avail_mb = lambda: 100000
    with m.GradleSlot(0):
        ok("can start now: every Gradle slot taken", now(100000) == "gradle 0 (slots full), emulators 2")
m.CONF.update(LSK_MAX_EMUS="1")
ok("can start now: every emulator slot taken", now(100000).endswith("emulators 0 (slots full)"))
m.local_user = lambda res: "gradle chain pid 7 in /home/u/P (no Claude session known)"
ok("can start now: this host's own Gradle running: no build", now(100000).startswith("gradle 0 (local use), "))
def failing(res):
    raise m.Refuse("cannot check local use of gradle")
m.local_user = failing
ok("can start now: the local-use check failing: no build", now(100000).startswith("gradle 0 (local use not checked), "))
m.CONF.clear(); m.CONF.update(keep[0]); m.mem_avail_mb, m.local_user = keep[1], lambda res: ""
# L-29: CPUs: each AVD and build of Lanstoke's running takes LSK_CPUS_PER_AVD; a build more, or an AVD more and a build
# beside it, must fit in the CPUs and under the load; only beside other work (an AVD beside an AVD, a build beside an
# AVD not its own test's)
keep = dict(m.CONF), m.load1, m.cpus, m.avds_up, m.builds_running, m.emus_running, m.mem_avail_mb, m.local_user
m.CONF.update(LSK_CPUS_PER_AVD="2", LSK_MAX_GRADLE="2", LSK_GRADLE_MIN_MB="1", LSK_MAX_EMUS="4", LSK_EMU_MIN_MB="1")
m.cpus, m.load1, m.mem_avail_mb, m.local_user = (lambda: 4), (lambda: 0.5), (lambda: 100000), (lambda res: "")
def lsk_runs(*names, builds=0):
    m.avds_up, m.emus_running, m.builds_running = (lambda: list(names)), (lambda: [{"avd": n} for n in names]), (lambda: builds)
def cpu_now():
    return m.capacity().split("can start now: ")[1]
lsk_runs()
ok("L-29: an idle host: a first AVD, a test's AVD with its build, and builds are not held back by CPUs",
   m.cpu_room("avd") == "" and m.cpu_room("test") == "" and m.cpu_room("build") == "")
ok("L-29: can start now: one AVD, a second would leave the load no room (0.5 + 2 x 2 > 4 cpus)", cpu_now() == "gradle 2, emulators 1 (cpus)")
lsk_runs("a1")
ok("L-29: one AVD running on 4 cpus: no second one, which would leave a build beside them no room (2 + 2 x 2 > 4)",
   m.cpu_room("avd") == "no CPU room: Lanstoke runs 1 AVD and 0 builds, 2 of 4 cpus at 2 each, and an AVD and a build "
   "beside it need 4 (LSK_CPUS_PER_AVD)")
ok("L-29: ... so a build beside both never waits for them: one beside that AVD fits", m.cpu_room("build") == "")
ok("L-29: a test's build beside its own AVD alone: no CPU check", m.cpu_room("build", own_avd="a1") == "")
ok("L-29: a test's AVD and its build beside a running AVD: room for both, or its AVD is not started",
   m.cpu_room("test") == "no CPU room: Lanstoke runs 1 AVD and 0 builds, 2 of 4 cpus at 2 each, and an AVD and its build "
   "need 4 (LSK_CPUS_PER_AVD)")
m.cpus = lambda: 6
ok("L-29: ... with room for both: started (another AVD too)", m.cpu_room("test") == "" and m.cpu_room("avd") == "")
# a test of another job whose AVD boots: its build is counted from its AVD's start, until it holds its slot
sleeper = m.subprocess.Popen(["sleep", "60"])
m.reserved_dir().mkdir(mode=0o700, exist_ok=True)
other = m.reserved_dir() / f"{sleeper.pid}.json"
m.write_record(other, {"avd": "a1", "peer": "lsktest", **m.proc_stamp(sleeper.pid)})
ok("L-29: a build another test reserved while its AVD boots is counted: no AVD more beside it",
   m.cpu_room("avd") == "no CPU room: Lanstoke runs 1 AVD and 1 build, 4 of 6 cpus at 2 each, and an AVD and a build "
   "beside it need 4 (LSK_CPUS_PER_AVD)" and cpu_now().endswith(", emulators 0 (cpus)"))
m.reserve_build("a2")
ok("L-29: a job's own reservation is never counted against it", len(m.reserved_builds()) == 1
   and m.cpu_room("build", own_avd="a2") == "")
with m.GradleSlot(0, own_avd="a2"):
    ok("L-29: ... and it goes once its build holds a slot", not (m.reserved_dir() / f"{m.os.getpid()}.json").exists())
sleeper.kill(); sleeper.wait()
ok("L-29: a reservation whose job ended is not counted, and goes", m.cpu_room("avd") == "" and not other.exists())
m.cpus = lambda: 8
m.load1 = lambda: 6.5
ok("L-29: the load leaves too little: another AVD refused, named",
   m.cpu_room("avd") == "no CPU room: the load is 6.5 on 8 cpus, and an AVD and a build beside it need 4 free (LSK_CPUS_PER_AVD)")
ok("L-29: ... a build beside that AVD too", m.cpu_room("build").startswith("no CPU room: the load is 6.5"))
ok("L-29: ... but never a test's build beside its own AVD alone", m.cpu_room("build", own_avd="a1") == "")
ok("L-29: can start now: 0 (cpus) for both", cpu_now() == "gradle 0 (cpus), emulators 0 (cpus)")
m.reserve_build("a2")
ok("L-29: a test's build whose room was reserved at its AVD's start: not checked again on the load its boot raised",
   m.GradleSlot(0, own_avd="a2").why_not() == "")
m.unreserve()
ok("L-29: ... one without a reservation is", m.GradleSlot(0, own_avd="a2").why_not().startswith("no CPU room: the load is 6.5"))
m.load1 = lambda: None
ok("L-29: no load read: the CPU count alone", m.cpu_room("avd") == "")
m.load1, m.cpus = (lambda: 0.5), (lambda: 4)
lsk_runs("a1", "a2")
ok("L-29: two AVDs take 4 of 4 cpus: a third refused, counted",
   m.cpu_room("avd") == "no CPU room: Lanstoke runs 2 AVDs and 0 builds, 4 of 4 cpus at 2 each, and an AVD and a build "
   "beside it need 4 (LSK_CPUS_PER_AVD)")
ok("L-29: a test's build beside its own AVD and another: held back", m.cpu_room("build", own_avd="a1") != "")
try:
    with m.GradleSlot(0, own_avd="a1"):
        ok("L-29: a build without CPU room is refused after its wait", False)
except m.Refuse as e:
    ok("L-29: a build without CPU room is refused after its wait", str(e).startswith(f"busy: {m.HOST}/gradle no CPU room: "))
lsk_runs("a1")
with m.GradleSlot(0, own_avd="a1") as s:
    ok("L-29: a test's build beside its own AVD takes its slot", s.name is not None)
lsk_runs(builds=1)
ok("L-29: a build running, no AVD: a second build is not held back by CPUs", m.cpu_room("build") == "")
m.cpus = lambda: 3
ok("L-29: a first AVD beside builds: never held back by CPUs (a test's build then waits for its slot)",
   m.cpu_room("avd") == "" and m.cpu_room("test") == "")
ok("L-29: ... and can start now counts it", cpu_now().endswith(", emulators 1 (cpus)"))
m.CONF["LSK_CPUS_PER_AVD"] = "0"
lsk_runs("a1", "a2", builds=3)
ok("L-29: LSK_CPUS_PER_AVD=0: CPUs not counted", m.cpu_room("avd") == "" and m.cpu_room("build") == ""
   and cpu_now() == "gradle 2, emulators 2")
m.CONF.clear(); m.CONF.update(keep[0])
m.load1, m.cpus, m.avds_up, m.builds_running, m.emus_running, m.mem_avail_mb, m.local_user = keep[1:]
# L-31: booted means settled: the host's 1-min load below its CPUs + 1 and the launcher in front, within LSK_EMU_SETTLE_S;
# a 'not responding' dialog met meanwhile is closed and named
keep = dict(m.CONF), m.load1, m.cpus
m.CONF["LSK_EMU_SETTLE_S"] = "180"
m.cpus, m.load1 = (lambda: 4), (lambda: 1.5)
notes = []
ok("L-31: load below the CPUs, the launcher in front: settled at once",
   m.settle("emulator-5554", notes) == ", settled after 0 s (load 1.5 on 4 cpus, the launcher in front)" and notes == [])
loads = iter([6.0, 5.0, 4.9])
m.load1 = lambda: next(loads, 4.9)
ok("L-31: a load at or over the CPUs + 1: waited for", m.settle("emulator-5554", notes).startswith(", settled after ")
   and next(loads, None) is None)
m.load1 = lambda: 4.5
ok("L-31: a load at the CPUs, below them + 1 (it trails the boot by a minute): settled",
   m.settle("emulator-5554", notes) == ", settled after 0 s (load 4.5 on 4 cpus, the launcher in front)")
m.load1 = lambda: 7.0
ok("L-31: a load that stays high: not settled, named, and going on",
   m.settle("emulator-5554", notes) == ", not settled after 0 s: load 7.0 on 4 cpus; going on")
m.load1 = lambda: None
ok("L-31: a load that cannot be read: said", m.settle("emulator-5554", notes).endswith(": the host's load could not be read; going on"))
m.load1 = lambda: 1.0
m.CONF["LSK_EMU_SETTLE_S"] = "10"
adbdir = m.SDK / "platform-tools"
(adbdir / "adb.nolauncher").write_text("")
ok("L-31: another window in front of the launcher: not settled, its package named",
   m.settle("emulator-5554", notes) == ", not settled after 0 s: the launcher is not in front (focus: com.example.wizard); going on")
(adbdir / "adb.nohome").write_text("")
ok("L-31: no launcher known (HOME resolves to none): the window in front counts",
   m.settle("emulator-5554", notes) == ", settled after 0 s (load 1.0 on 4 cpus, com.example.wizard in front)")
for f in ("adb.nolauncher", "adb.nohome"):
    (adbdir / f).unlink()
(adbdir / "adb.anr").write_text("")
ok("L-31: a 'not responding' dialog met while settling: closed, named, then settled",
   m.settle("emulator-5554", notes).startswith(", settled after ") and not (adbdir / "adb.anr").exists()
   and notes == ["a 'not responding' dialog of com.android.systemui had the focus: closed (CLOSE_SYSTEM_DIALOGS, HOME)"])
notes.clear()
(adbdir / "adb.keyguard").write_text("")
ok("L-31: the lock screen met while settling: dismissed (wm dismiss-keyguard), named, then settled",
   m.settle("emulator-5554", notes).startswith(", settled after ") and not (adbdir / "adb.keyguard").exists()
   and notes == ["the lock screen had the focus: dismissed (wm dismiss-keyguard)"])
notes.clear()
for f in ("adb.keyguard", "adb.keyguardstays"):
    (adbdir / f).write_text("")
ok("L-31: a lock screen that stays: not settled, named",
   m.settle("emulator-5554", notes) == ", not settled after 0 s: the lock screen has the focus; going on")
for f in ("adb.keyguard", "adb.keyguardstays"):
    (adbdir / f).unlink()
m.CONF["LSK_EMU_SETTLE_S"] = "0"
ok("L-31: LSK_EMU_SETTLE_S=0: no wait, no clause", m.settle("emulator-5554", notes) == "")
m.CONF.clear(); m.CONF.update(keep[0]); m.load1, m.cpus = keep[1:]
# L-22: queue=no at each wait itself (what queue_check found free may be taken first): refused at once, never QUEUED
said.clear()
keep = dict(m.CONF), m.local_user
m.CONF.update(LSK_MAX_GRADLE="1", LSK_CPUS_PER_AVD="0")
with m.Lock("q22", wait_s=600):
    try:
        with m.Lock("q22", wait_s=600, no_queue=True):
            ok("L-22: a held lock with queue=no: refused at once", False)
    except m.Refuse as e:
        ok("L-22: a held lock with queue=no: refused at once", str(e).startswith(f"busy (queue=no): {m.HOST}/q22 held by lsktest"))
with m.GradleSlot(0):
    try:
        with m.GradleSlot(600, no_queue=True):
            ok("L-22: every Gradle slot held, queue=no: refused at once", False)
    except m.Refuse as e:
        ok("L-22: every Gradle slot held, queue=no: refused at once", str(e).startswith(f"busy (queue=no): {m.HOST}/gradle held by lsktest"))
m.local_user = lambda res: "gradle chain pid 7 in /home/u/P (no Claude session known)"
try:
    m.wait_local("gradle", 600, no_queue=True)
    ok("L-22: this host's own Gradle use, queue=no: refused at once", False)
except m.Refuse as e:
    ok("L-22: this host's own Gradle use, queue=no: refused at once",
       str(e) == f"busy (queue=no): {m.HOST}/gradle in local use: gradle chain pid 7 in /home/u/P (no Claude session known)")
with m.Lock("emus", wait_s=60):
    try:
        m.emu_start("localavd", no_queue=True)
        ok("L-22: another AVD's start in progress, queue=no: refused at once", False)
    except m.Refuse as e:
        ok("L-22: another AVD's start in progress, queue=no: refused at once",
           str(e).startswith(f"busy (queue=no): {m.HOST}/emus held by lsktest"))
real_alive = m.box_alive
m.box_alive = lambda: False
with m.Lock(f"box@{m.PEER}", wait_s=60):
    try:
        m.box_start(no_queue=True)
        ok("L-22: this CLIENT's box being started by another job, queue=no: refused at once", False)
    except m.Refuse as e:
        ok("L-22: this CLIENT's box being started by another job, queue=no: refused at once",
           str(e).startswith(f"busy (queue=no): {m.HOST}/box@lsktest held by lsktest"))
m.box_alive = real_alive
# another job's look at a free lock (lock_held) holds it for a moment: a queue=no job tries again for about a second
real_sleep, looks = m.time.sleep, []
import fcntl as _fcntl
peek = open(m.LOCKS / "q22b.lock", "a+"); _fcntl.flock(peek, _fcntl.LOCK_EX | _fcntl.LOCK_NB)
def let_go(s):
    looks.append(s)
    _fcntl.flock(peek, _fcntl.LOCK_UN)
m.time.sleep = let_go
with m.Lock("q22b", wait_s=600, no_queue=True):
    ok("L-22: a lock held for a moment (another job's look), queue=no: taken after one short jittered pause",
       len(looks) == 1 and m.TAKE_PAUSE_S[0] <= looks[0] <= m.TAKE_PAUSE_S[1])
# so is any lock (a project's, box@, emus): one held for a moment is taken without a QUEUED line, wait or not
looks.clear(); _fcntl.flock(peek, _fcntl.LOCK_EX | _fcntl.LOCK_NB)
with m.Lock("q22b", wait_s=600):
    ok("locks: a lock held for a moment: taken after one short pause, no QUEUED line", len(looks) == 1
       and not any("QUEUED" in s for s in said))
looks.clear(); _fcntl.flock(peek, _fcntl.LOCK_EX | _fcntl.LOCK_NB)
with m.Lock("q22b", wait_s=0):
    ok("locks: ... and one that waits for nothing (wait_s=0) is not refused for it", len(looks) == 1)
m.time.sleep = real_sleep; peek.close()
ok("L-22: ... and a refusal is decided on tries over about a second", m.recheck(lambda: "busy") == "busy"
   and m.NO_QUEUE_TRIES * m.NO_QUEUE_EVERY_S == 1.0 and m.TAKE_S == 1.0)
# an AVD start that met a lock an earlier emulator left (L-14), queue=no: the emus lock of its retry refuses at once too
real_once = m.start_once
def stale(*a, **k):
    raise m.StaleLock("the emulator found its lock held")
m.start_once = stale
with m.Lock("emus", wait_s=60):
    try:
        m.emu_start("localavd", no_queue=True)
        ok("L-22: a stale AVD lock's retry, queue=no: refused at once", False)
    except m.Refuse as e:
        ok("L-22: a stale AVD lock's retry, queue=no: refused at once", str(e).startswith(f"busy (queue=no): {m.HOST}/emus held by"))
m.start_once = real_once
# a queue=no test: its project held from before its AVD boots through its build; refused after that, an AVD it found
# running already stays (only one it booted is stopped)
real = m.emu_start, m.do_gradle, m.emu_stop, m.close_anr
seen, stops = {}, []
m.local_user = lambda res: ""
(m.WS / "QProj").mkdir(exist_ok=True); (m.WS / "QProj" / "gradlew").write_text("")
def fake_start(avd, quiet=False, gpu=None, change=None, no_queue=False, kind="avd"):
    seen.update(held=m.lock_held(f"proj@{m.PEER}@QProj"), kind=kind, no_queue=no_queue)
    return "emulator-5554"
def fake_gradle(proj, words, **k):
    seen.update(proj_lock=k.get("proj_lock") is not None)
    raise m.Refuse("busy (queue=no): x/gradle in local use: y")
m.emu_start, m.do_gradle, m.close_anr = fake_start, fake_gradle, (lambda serial: "")
m.emu_stop = lambda avd, **k: stops.append(avd) or True
try:
    m.main(["test", "QProj", "fakeavd", "queue=no"])
    ok("L-22: a queue=no test holds its project from before its AVD boots", False)
except m.Refuse as e:
    ok("L-22: a queue=no test holds its project from before its AVD boots, through its build",
       seen == {"held": True, "kind": "test", "no_queue": True, "proj_lock": True} and not m.lock_held(f"proj@{m.PEER}@QProj"))
    ok("L-22: ... refused after it, an AVD it found running is never stopped", stops == []
       and str(e) == "busy (queue=no): x/gradle in local use: y")
m.emu_start, m.do_gradle, m.emu_stop, m.close_anr = real
# a queue=no test's Gradle slot, reserved while its AVD boots: every other job counts it as held
keep_g = dict(m.CONF)
m.CONF.update(LSK_MAX_GRADLE="1", LSK_CPUS_PER_AVD="0")
sleeper = m.subprocess.Popen(["sleep", "60"])
m.reserved_dir().mkdir(mode=0o700, exist_ok=True)
other = m.reserved_dir() / f"{sleeper.pid}.json"
m.write_record(other, {"avd": "a1", "peer": "lsktest", "slot": True, **m.proc_stamp(sleeper.pid)})
try:
    with m.GradleSlot(0, no_queue=True):
        ok("L-22: a slot a queue=no test reserved while its AVD boots is held for it", False)
except m.Refuse as e:
    ok("L-22: a slot a queue=no test reserved while its AVD boots is held for it",
       str(e) == f"busy (queue=no): {m.HOST}/gradle held by lsktest (reserved for a queue=no test whose AVD boots)")
sleeper.kill(); sleeper.wait()
with m.GradleSlot(0, no_queue=True) as s:
    ok("L-22: ... until that job ends", s.name == "gradle" and not other.exists())
m.CONF.clear(); m.CONF.update(keep_g)
ok("L-22: queue=no never printed QUEUED", not any("QUEUED" in s for s in said))
m.CONF.clear(); m.CONF.update(keep[0]); m.local_user = keep[1]
said.clear()
with m.Lock("proj@other@SecretProj"), m.Lock("proj@lsktest@MyProj"):
    m.status()
ok("status: my project lock shown, another peer's project name never", "proj@lsktest@MyProj" in "\n".join(said)
   and "SecretProj" not in "\n".join(said))
m.CONF.update(LSK_MAX_GRADLE="1")
# a serial no AVD of Lanstoke runs as (it stopped mid-job): never this host's adb server, where another emulator may
# have taken that serial; no console word either
(m.SDK / "platform-tools" / "adb.calls").write_text("")
try:
    m.adb_argv("emulator-5590", "shell", "input", "keyevent", "82")
    ok("adb for a serial Lanstoke does not run: refused", False)
except m.Refuse as e:
    ok("adb for a serial Lanstoke does not run: refused, never this host's server", "no AVD of Lanstoke runs as emulator-5590" in str(e)
       and m.adb_state("emulator-5590") == "" and m.console("emulator-5590", "kill")[0] == 1
       and "emulator-5590" not in (m.SDK / "platform-tools" / "adb.calls").read_text())
# L-19: whatever stops an AVD writes why before it goes (emus/stopped/, not a running AVD's emus/*.json);
# a later refusal for that serial or AVD quotes it
import subprocess
sp = subprocess.Popen(["sleep", "30"], start_new_session=True)
m.emu_save("stopme", {"avd": "stopme", "peer": "lsktest", **m.proc_stamp(sp.pid), "port": 5562, "serial": "emulator-5562",
                      "started": time.time() - 60, "last_used": time.time()})
m.emu_stop("stopme", wait_s=1, why="avd stop"); sp.wait()
try:
    m.adb_argv("emulator-5562", "shell", "id"); ok("L-19: a refusal for a stopped serial quotes why", False)
except m.Refuse as e:
    ok("L-19: a refusal for a stopped serial quotes why it stopped and when",
       "no AVD of Lanstoke runs as emulator-5562 (any more): avd stopme stopped at " in str(e)
       and str(e).endswith(" by CLIENT lsktest: avd stop; avd start stopme again"))
ok("L-19: the stop record is not a running AVD's state", not (m.EMUS / "stopme.json").exists()
   and all(m.emu_state(f.stem) is None or f.stem != "stopme" for f in m.EMUS.glob("*.json")))
# L-14: an emulator Lanstoke had to kill leaves its pid locks; emu_stop removes them once its processes are gone
(m.HOME / "avdk").mkdir(); (m.HOME / "avdk" / "x.lock").write_bytes(b"4\0")
sp = subprocess.Popen(["sleep", "30"], start_new_session=True)
m.emu_save("stopme", {"avd": "stopme", "peer": "lsktest", **m.proc_stamp(sp.pid), "port": 5562, "serial": "emulator-5562",
                      "started": time.time() - 60, "last_used": time.time()})
keep_dir, m.avd_dir = m.avd_dir, (lambda avd: m.HOME / "avdk" if avd == "stopme" else keep_dir(avd))
ok("L-14: after a kill, emu_stop removes the emulator's pid locks", m.emu_stop("stopme", wait_s=1) == "killed"
   and not (m.HOME / "avdk" / "x.lock").exists()
   and "stopme stale emulator locks removed (Lanstoke killed its emulator" in (m.LOGS / "avd-changes.log").read_text())
m.avd_dir = keep_dir; sp.wait()
# an AVD of its own network: killed, its namespace's first process (here a sleeper of this test's) still runs: its
# locks stay until that one is gone, and clear_stale_locks refuses meanwhile
(m.HOME / "avdk" / "x.lock").write_bytes(b"4\0")
sp, nsp = (subprocess.Popen(["sleep", "30"], start_new_session=True) for _ in range(2))
m.emu_save("stopns", {"avd": "stopns", "peer": "lsktest", **m.proc_stamp(sp.pid), "port": 5564, "serial": "emulator-5564",
                      "started": time.time() - 60, "last_used": time.time(), "adb": str(m.EMUS / "stopns.d" / "adb.sock"),
                      "ctl": str(m.EMUS / "stopns.d" / "ctl.sock")})
m.PIDNS.mkdir(exist_ok=True)
m.write_record(m.PIDNS / "avd-stopns.json", {"what": "avd-stopns", **m.proc_stamp(nsp.pid), "ns": 1, "ns_dev": 1})
keep_dir, m.avd_dir = m.avd_dir, (lambda avd: m.HOME / "avdk" if avd == "stopns" else keep_dir(avd))
keep_wait, m.NS_GONE_WAIT_S = m.NS_GONE_WAIT_S, 1
r = m.emu_stop("stopns", wait_s=1)
held = m.clear_stale_locks("stopns", "a test")
ok("emu_stop: after a kill, an AVD's namespace that still runs keeps its locks (logged); clear_stale_locks refuses",
   r == "killed" and (m.HOME / "avdk" / "x.lock").exists() and held[0] == [] and "PID namespace still runs" in held[1]
   and "its PID namespace still ran after 1s" in (m.LOGS / "errors.log").read_text())
nsp.kill(); nsp.wait(); sp.wait()
ok("clear_stale_locks: once that namespace is gone, its locks go", m.clear_stale_locks("stopns", "a test")[0] == ["x.lock"]
   and not (m.HOME / "avdk" / "x.lock").exists())
m.avd_dir, m.NS_GONE_WAIT_S = keep_dir, keep_wait; (m.PIDNS / "avd-stopns.json").unlink()
gone = subprocess.Popen(["true"]); gone.wait()                 # an emulator that ended with nobody asking Lanstoke
elog = m.LOGS / "emu-selfexit.log"; elog.write_text("ERROR    | from an earlier start\n")
off = elog.stat().st_size
with open(elog, "a") as f:
    f.write("ERROR    | Failed to bind to texture: invalid color buffer\n2026-12-15 10:00:00 lsk-emud: the emulator exited 0\n")
m.emu_save("selfexit", {"avd": "selfexit", "peer": "lsktest", "pid": gone.pid, "port": 5564, "serial": "emulator-5564",
                        "started": time.time(), "last_used": time.time(), "log_from": off})
first = m.emu_state("selfexit") is None and m.last_stop("selfexit")
again = m.emu_save("selfexit", {"avd": "selfexit", "pid": gone.pid, "serial": "emulator-5564", "started": 0}) or m.emu_state("selfexit")
r = m.last_stop("selfexit")
ok("L-19: an AVD that ended by itself: said so, its exit code, its last errors since this start, in errors.log",
   bool(first) and r == first and "exited without a stop from Lanstoke" in r["why"] and "exit code 0" in r["why"]
   and "Failed to bind to texture" in r["why"] and "earlier start" not in r["why"]
   and "lsk-job AVD peer=lsktest" in (m.LOGS / "errors.log").read_text()
   and "avd selfexit (emulator-5564, lsktest) the emulator exited without a stop" in (m.LOGS / "errors.log").read_text())
# a log that lsk-logcap moved to .1 since its mark (Step 2b): the rest of .1, then the new file from its first byte
rl = m.LOGS / "emu-rot.log"; rl.write_text("old\n")
mark = m.log_mark(rl)
with open(rl, "a") as f:
    f.write("A in .1\n")
os.replace(rl, f"{rl}.1"); rl.write_text("B in the new file\n")
ok("a log moved to .1 since its mark: .1 from the mark, then the new file from 0; no mark: the file from 0",
   m.log_mark(m.LOGS / "none.log") == (0, None) and m.log_since(rl, *mark) == "A in .1\nB in the new file\n"
   and m.log_since(rl, 0, None) == "B in the new file\n" and m.log_since(m.LOGS / "none.log", 0, 1) == "")
os.replace(rl, f"{rl}.1"); rl.write_text("C\n")
ok("a log moved twice: .1 is another file, so only the new one; an offset past its end (a mark from before): its tail",
   m.log_since(rl, *mark) == "C\n" and m.log_since(rl, 999, None) == "C\n" and m.log_since(rl, 2, None, 10) == "")
# the same with lsk-logcap's own moves (the log of an AVD of its own network): a log with no room left moves to .1 as it
# starts; one with room moves once this start's lines would pass it, part of them already in it (4096 bytes: 2816 kept)
def logcap_run(name, before, cmd):
    lp = m.LOGS / name; lp.write_text("e" * (before - 1) + "\n"); (lp.parent / f"{lp.name}.1").unlink(missing_ok=True)
    mk = m.log_mark(lp)
    rc = subprocess.run(["/usr/bin/python3", "-I", str(m.HERE / "lsk-logcap"), str(lp), "4096", "--", "/bin/sh", "-c", cmd],
                        timeout=30).returncode
    return rc, m.log_since(lp, *mk), (lp.parent / f"{lp.name}.1").exists()
at_start = logcap_run("emu-cap1.log", 3000, "echo this start")
mid_run = logcap_run("emu-cap2.log", 2000, "echo first; sleep 0.5; printf '%01000d\\n' 0")
ok("log_since with lsk-logcap's own moves to .1: at its start (no room left), and during the run (its first lines in .1, "
   "the rest in the new file): exactly this run's lines",
   at_start == (0, "this start\n", True) and mid_run == (0, "first\n" + "0" * 1000 + "\n", True)
   and "first" in (m.LOGS / "emu-cap2.log.1").read_text())
gone2 = subprocess.Popen(["true"]); gone2.wait()
rl.write_text("ERROR    | from an earlier start\n"); mark = m.log_mark(rl)
os.replace(rl, f"{rl}.1"); rl.write_text("ERROR    | after the move\n")
m.emu_save("rot", {"avd": "rot", "peer": "lsktest", "pid": gone2.pid, "port": 5566, "serial": "emulator-5566",
                   "started": time.time(), "last_used": time.time(), "log_from": mark[0], "log_ino": mark[1]})
r = m.emu_state("rot") is None and m.last_stop("rot")
ok("L-19: an AVD that ended by itself after its log moved to .1: its errors from the new file, none from before",
   bool(r) and "after the move" in r["why"] and "earlier start" not in r["why"])
if m.emu_state("localavd") is None:
    m.note_stop("localavd", {"serial": "emulator-5560", "peer": "lsktest", "started": 0}, "stopped by Lanstoke: a test reason")
    try:
        m.my_emu("localavd"); ok("L-19: a device job on a stopped AVD quotes why it stopped", False)
    except m.Refuse as e:
        ok("L-19: a device job on a stopped AVD quotes why it stopped", "is not running (avd start localavd); avd localavd "
           "stopped at " in str(e) and "a test reason" in str(e))
# an AVD whose guest never accepts this host's adb key: refused with the cause, stopped, not 10 min of waiting
(m.SDK / "platform-tools" / "adb.state").write_text("unauthorized\n")
(m.SDK / "emulator" / "emulator.stay").write_text("")
m.AUTH_WAIT_S = 0
m.local_user = lambda res: ""
for f in ("platform-tools/adb.calls", "emulator/emulator.calls"):
    (m.SDK / f).write_text("")
try:
    keep_wipe = m.CONF["LSK_WIPE_AVDS"]
    m.CONF["LSK_WIPE_AVDS"] = ""
    try:
        m.emu_start("localavd")
        ok("avd start: a device that stays unauthorized is refused", False)
    except m.Refuse as e:
        ok("avd start: a device that stays unauthorized is refused, named, and stopped",
           "device unauthorized" in str(e) and not (m.EMUS / "localavd.json").exists())
        ok("avd start: unauthorized, wipe not allowed: the SERVER's user is named for the fix",
           "The SERVER's user makes the AVD on this host, or wipes its data once" in str(e))
        launches = [l for l in (m.SDK / "emulator" / "emulator.calls").read_text().splitlines() if l.startswith("EMU ")]
        ok("avd start: unauthorized: one boot, then the refusal (a second boot with -skip-adb-auth did not help for real)",
           len(launches) == 1 and "-skip-adb-auth" not in launches[0] and "skip-adb-auth" not in str(e))
    m.CONF["LSK_WIPE_AVDS"] = "localavd"
    try:
        m.emu_start("localavd")
        ok("avd start: unauthorized, wipe allowed: refused", False)
    except m.Refuse as e:
        ok("avd start: unauthorized, wipe allowed: the refusal names avd wipe <avd>",
           "You may wipe it: avd wipe localavd (erases its data" in str(e))
    m.CONF["LSK_WIPE_AVDS"] = keep_wipe
finally:
    for f in ("platform-tools/adb.state", "emulator/emulator.stay"):
        (m.SDK / f).unlink(missing_ok=True)
emu_calls = (m.SDK / "emulator" / "emulator.calls").read_text()
ok("avd start: adb's server runs before the AVD is launched", "-avd localavd" in emu_calls and "ADB-UP" in emu_calls)
ok("avd start: read-only and cold (no snapshot load or save), never -wipe-data",
   all(f in emu_calls for f in ("-read-only", "-no-snapshot-load", "-no-snapshot-save")) and "-wipe-data" not in emu_calls)
# M-5: AGP's count lines in Gradle's output (one cut between two chunks, two devices); a Gradle build's TEST-*.xml so
# far; what state says of them
w5 = m.Watch("20990101-000000-test-1", "test")
w5.saw(b"emulator-5554 - 14 Tests 9/9 completed. (0 skipped) (0 failed)\n")     # a phase that counts no tests: none
nop5 = w5.snapshot().get("tests")
w5.cur = m.Phase("build", True, None, (), True, probe=lambda: None)            # a Gradle build's phase, without its write
for chunk in (b"> Task :app:connectedDebugAndroidTest\nemulator-5554 - 14 Tests 26/209 com", b"pleted. (3 skipped) (1 failed)\n",
              b"emulator-5556 - 14 Tests 4/10 completed. (0 skipped) (0 failed)\r\n"):
    w5.saw(chunk)
t5 = w5.snapshot().get("tests") or {}
ok("M-5: AGP's count lines (one cut between two chunks, two devices) sum into the progress file; never in a phase "
   "that counts no tests (a guest's own output)",
   nop5 is None and (t5.get("done"), t5.get("total"), t5.get("skipped"), t5.get("failed")) == (30, 219, 3, 1))
ok("M-5: ... and state says them: for= since the count last moved",
   m.tests_text(dict(t5, moved_mono=time.monotonic() - 70), time.monotonic()) == "tests=30/219 failed=1 skipped=3 for=1m10s")
# M-5: each run of connected tests counts apart (the task named last, the device): a unit-test task's TEST-*.xml
# (1840 tests, 3 failed), then module a's run (150, 2 failed), then module b's on the same device: state shows b's
# run with every failure so far; --parallel: a line after another task's name continues its device's open run
wr1 = m.Watch("20990101-000000-test-7", "test")
wr1.cur = m.Phase("build", True, None, (), True, probe=lambda: {"classes": 212, "done": 1840, "failed": 3})
wr1.sample()
xmlr = dict(wr1.snapshot().get("tests") or {})
for chunk in (b"> Task :a:connectedDebugAndroidTest\nd1 - 14 Tests 1/150 completed. (0 skipped) (0 failed)\n",
              b"d1 - 14 Tests 150/150 completed. (0 skipped) (2 failed)\nFinished 150 tests on d1 - 14\n",
              b"> Task :b:connectedDebugAndroidTest\nd1 - 14 Tests 3/60 completed. (0 skipped) (0 failed)\n"):
    wr1.saw(chunk)
tr1 = wr1.snapshot().get("tests") or {}
wr2 = m.Watch("20990101-000000-test-8", "test")
wr2.cur = m.Phase("build", True, None, (), True, probe=lambda: None)
for chunk in (b"> Task :a:connectedDebugAndroidTest\nd1 - 14 Tests 10/150 completed. (0 skipped) (1 failed)\n",
              b"> Task :b:connectedDebugAndroidTest\nd2 - 15 Tests 5/60 completed. (0 skipped) (0 failed)\n",
              b"d1 - 14 Tests 20/150 completed. (0 skipped) (1 failed)\n"):
    wr2.saw(chunk)
tr2 = wr2.snapshot().get("tests") or {}
ok("M-5: each run of connected tests counts apart: a second module's run on the same device keeps the first's "
   "failures and the TEST-*.xml's (failed-all), and a run is never counted twice under --parallel",
   (xmlr.get("done"), xmlr.get("failed")) == (1840, 3)
   and (tr1.get("done"), tr1.get("total"), tr1.get("failed"), tr1.get("failed_all")) == (3, 60, 0, 5)
   and m.tests_text(dict(tr1, moved_mono=time.monotonic()), time.monotonic()) == "tests=3/60 failed=0 failed-all=5 for=0s"
   and (tr2.get("done"), tr2.get("total"), tr2.get("failed")) == (20, 150, 1) and len(wr2.agp) == 2)
if (tr1.get("done"), tr1.get("failed_all"), tr2.get("done")) != (3, 5, 20):
    print("     ", xmlr, tr1, tr2, wr2.agp)
# M-5: state's cut text is cut by bytes and printable: a test now of 200 two-byte characters (120 bytes, not 120
# characters), the last output line with ESC, U+0085 and U+2028 (none of them), a job's words and summary
sn = m.tests_text({"done": 1, "total": 2, "failed": 0, "now": "ż" * 200, "now_mono": time.monotonic()}, time.monotonic())
sl = m.progress_text({"mono": time.monotonic(), "phase": "test", "phase_mono": time.monotonic(), "state": "moving",
                      "moved_mono": time.monotonic(), "moved": "output",
                      "last": "\x1b[31mred\x1b[0m\u0085next\u2028sep " + "ł" * 100}, time.monotonic())[1]
sj = m.job_line({"id": "20990101-000000-test-9", "status": "pass", "start": time.time() - 60, "end": time.time() - 30,
                 "cmd": ["test", "Proj", "ą" * 100], "summary": "ę" * 200}, m.Clock())
sl_last = sl.split(": ", 1)[1] if ": " in sl else sl
ok("M-5: state's text is cut by bytes, at a character's end, printable only: now= 120 bytes of 200 two-byte "
   "characters, the last output line 80 bytes without ESC, U+0085 or U+2028, a job's words 80 and summary 120",
   sn.split(" now=")[1].split(" for=")[0] == "ż" * 60 and len(sl_last.encode()) <= 80
   and not any(c in sl for c in "\x1b\u0085\u2028") and sl_last.startswith(" [31mred [0m next sep ł")
   and sj.split(": ", 1)[1] == "test Proj " + "ą" * 35 + "; " + "ę" * 60)
if sn.split(" now=")[1].split(" for=")[0] != "ż" * 60 or not sj.endswith("ę" * 60):
    print("     ", sn, sl, sj)
# M-6: a boot's stage line is said once a stage, adb-unauthorized again when its refuse-at moved (unauthorized,
# offline, unauthorized again: a new 2 min); the same refuse-at, not again
n = len(said)
stg, t0g = m.Stages("nostate", -1, time.time()), time.time()
for name, at in (("adb-unauthorized", t0g + 120), ("adb-offline", None), ("adb-unauthorized", t0g + 140),
                 ("adb-offline", None), ("adb-unauthorized", t0g + 140), ("booting", None)):
    stg.enter(name, refuse_at=at)
stg_said = [x.split(" t=")[0] + (" " + x.split(" ")[-1] if "refuse-at" in x else "") for x in said[n:]]; del said[n:]
ok("M-6: a stage line once a stage, adb-unauthorized again when its refuse-at moved", stg_said == [
   "avd nostate stage=adb-unauthorized refuse-at=120s", "avd nostate stage=adb-offline",
   "avd nostate stage=adb-unauthorized refuse-at=140s", "avd nostate stage=booting"])
if len(stg_said) != 4:
    print("     ", stg_said)
n = len(said)
stf, t0f = m.Stages("flaps", -1, time.time()), time.time()
for i in range(30):                                     # unauthorized and offline, by turns, for 10 min
    stf.enter("adb-unauthorized", refuse_at=t0f + 120 + 20 * i); stf.enter("adb-offline")
flap_said = [x.split(" t=")[0] for x in said[n:]]; del said[n:]
ok("M-6: a guest that flaps between unauthorized and offline: its moved refuse-at said again twice a boot at most",
   flap_said == ["avd flaps stage=adb-unauthorized", "avd flaps stage=adb-offline", "avd flaps stage=adb-unauthorized",
                 "avd flaps stage=adb-unauthorized"])
if len(flap_said) != 4:
    print("     ", flap_said)
# M-5: the Orchestrator runs each test alone (numtests=1 each): no total, tests=<done>
orch = m.TestRun()
for i in range(1, 4):
    for x in ("class=a.B", f"test=t{i}", "numtests=1", "current=1"):
        orch.feed(f"INSTRUMENTATION_STATUS: {x}\n".encode())
    orch.feed(b"INSTRUMENTATION_STATUS_CODE: 1\n"); orch.feed(b"INSTRUMENTATION_STATUS_CODE: 0\n")
ok("M-5: under the Orchestrator (numtests=1 for each test) no total: tests=3",
   orch.counts()["total"] == 0 and m.tests_text(orch.counts(), time.monotonic()).startswith("tests=3 failed=0"))
tp, t05 = m.WS / "M5Proj", time.time() - 60
base5 = m.TestFiles(tp, t05)() or {"classes": 0, "done": 0, "failed": 0}    # the box's /tmp holds a build of earlier checks
plus5 = lambda c, n, f: {"classes": base5["classes"] + c, "done": base5["done"] + n, "failed": base5["failed"] + f}
tr = tp / "lib" / "build" / "test-results" / "testDebugUnitTest"; tr.mkdir(parents=True)
(tr / "TEST-a.A.xml").write_text('<testsuite name="a.A" tests="12" failures="1" errors="0"></testsuite>')
(tr / "TEST-a.B.xml").write_text('<testsuite name="a.B" tests="30" failures="0" errors="1"></testsuite>')
(tr / "TEST-a.Old.xml").write_text('<testsuite name="a.Old" tests="99" failures="0" errors="0"></testsuite>')
os.utime(tr / "TEST-a.Old.xml", (time.time() - 3600, time.time() - 3600))
probe5 = m.TestFiles(tp, t05)
first5 = probe5()
(tr / "TEST-a.C.xml").write_text('<testsuite name="a.C" tests="8" failures="0" errors="0"></testsuite>')
os.symlink(tr / "TEST-a.C.xml", tr / "TEST-a.Link.xml")
second5 = probe5()
ok("M-5: a Gradle build's TEST-*.xml written since it started, counted again as more come (an older one not, a link "
   "not)", first5 == plus5(2, 42, 2) and second5 == plus5(3, 50, 2))
if second5 != plus5(3, 50, 2):
    print("     ", base5, first5, second5)
ok("M-5: ... and state says them", m.tests_text({"classes": 3, "done": 50, "failed": 2}, time.monotonic())
   == "test-classes=3 tests=50 failed=2")
# M-5: a TEST-*.xml written to be slow to count (the CLIENT's build writes them: 4 MB of tags that never end, where a
# regex from each tag scanned to the file's end) is counted in one pass; the live count reads 256 KB of each file
# (the totals a JVM test task writes come first: a 300 KB one counts); a signal (a cancel) while a count runs in
# another thread, as in the watcher's, is handled at once (the regex held the GIL: a cancel waited minutes)
import signal, subprocess, threading
(tr / "TEST-slow.xml").write_text("<testsuite " * (4 * 1024 * 1024 // 11))
(tr / "TEST-slowcase.xml").write_text('<testcase name="a" classname="b" ' * (4 * 1024 * 1024 // 33))
(tr / "TEST-a.Big.xml").write_text('<testsuite name="a.Big" tests="5" failures="1" errors="0">\n<system-out>'
                                   + "x" * 300_000 + "</system-out></testsuite>")
t = time.monotonic(); slow_n = m.suite_counts(tr / "TEST-slow.xml"), m.suite_counts(tr / "TEST-slowcase.xml")
slow_s = time.monotonic() - t
t = time.monotonic(); probe_slow = m.TestFiles(tp, t05)(); probe_s = time.monotonic() - t
sig_at, t_sig = [], time.monotonic()
old_h = signal.signal(signal.SIGUSR1, lambda *a: sig_at.append(time.monotonic()))
big_got = (b"<testsuite " * (20 * 1024 * 1024 // 11), None)
counter = threading.Thread(target=lambda: m.suite_counts(tr / "TEST-slow.xml", big_got), daemon=True)
subprocess.Popen(["sh", "-c", f"sleep 0.3; kill -USR1 {os.getpid()}"]); counter.start()
while not sig_at and time.monotonic() - t_sig < 30:
    time.sleep(0.02)
counter_on = counter.is_alive(); counter.join(60); signal.signal(signal.SIGUSR1, old_h)
ok(f"M-5: TEST-*.xml written to be slow to count: two of 4 MB counted in {slow_s:.2f} s (under 2 s), the live count "
   f"in {probe_s:.2f} s with a 300 KB file's totals; a signal during a count of 20 MB handled after "
   f"{(sig_at or [99])[0] - t_sig:.2f} s (sent at 0.3 s)",
   slow_n == ((0, 0, []), (0, 0, [])) and slow_s < 2 and probe_s < 2 and probe_slow == plus5(6, 55, 3)
   and sig_at and sig_at[0] - t_sig < 1.5 and not counter.is_alive())
if probe_slow != plus5(6, 55, 3):
    print("     ", probe_slow, counter_on)
for f in ("TEST-slow.xml", "TEST-slowcase.xml", "TEST-a.Big.xml"):
    (tr / f).unlink()
# M-5: 1000 small TEST-*.xml are one count (each charged what it read, a page at least), not 32 a count
many = tp / "many" / "build" / "test-results" / "testDebugUnitTest"; many.mkdir(parents=True)
for i in range(1000):
    (many / f"TEST-m.C{i}.xml").write_text(f'<testsuite name="m.C{i}" tests="1" failures="0" errors="0"></testsuite>')
many_n = m.TestFiles(tp, t05)()
ok("M-5: 1000 small TEST-*.xml counted in one count", many_n == plus5(1003, 1050, 2))
if many_n != plus5(1003, 1050, 2):
    print("     ", many_n)
import shutil as shutil5
shutil5.rmtree(tp / "many")
calls5, w6 = [], m.Watch("20990101-000000-test-2", "test")
w6.cur, w6.mstate = m.Phase("build", True, None, (), True,         # as set_phase makes it, without its write
                            probe=lambda: calls5.append(1) or {"classes": 2, "done": 40, "failed": 1}), "moving"
w6.sample(); w6.sample()                                    # the second within TESTS_EVERY_S: no count
p6 = m.progress_path("20990101-000000-test-2")
_, line6 = m.progress_text(json.loads(p6.read_text()), time.monotonic())
def boom5():
    raise OSError("a folder went while it was read")
w7, elogged5, keep_elog = m.Watch("20990101-000000-test-3", "test"), [], m.elog
w7.cur, w7.mstate = m.Phase("build", True, None, (), True, probe=boom5), "moving"
p7 = m.progress_path("20990101-000000-test-3")
m.elog = lambda *a, **k: elogged5.append(a)              # errors.log stays as the status checks below expect it
try:
    w7.sample(); w7.probed_at = 0.0; w7.sample()        # it fails twice, logged once
    sampled7 = p7.is_file() and "tests" not in json.loads(p7.read_text())
except Exception as e:
    sampled7 = repr(e)
m.elog = keep_elog
ok("M-5: a build phase's count goes through the watcher into the progress file and state's line, once each "
   "TESTS_EVERY_S; a count that fails leaves the progress file written, without tests (logged once)",
   calls5 == [1] and "; test-classes=2 tests=40 failed=1" in line6 and sampled7 is True and len(elogged5) == 1)
if not (calls5 == [1] and "; test-classes=2 tests=40 failed=1" in line6 and sampled7 is True):
    print("     ", calls5, line6, sampled7, elogged5)
p6.unlink(); p7.unlink(missing_ok=True)
# M-5: the fold of AGP's count lines, chunk by chunk as the box sends them: cut anywhere, \r\n ends, two devices, a
# device's run that ends (its last line first) and starts again, the run's end (the held lines, the unfinished line)
def fold5(chunks):
    f, got = m.AgpFold(), []
    for c in chunks:
        got.append(f.feed(c))
    return b"".join(got) + f.end()
agp5 = lambda d, i, t: f"{d} Tests {i}/{t} completed. (0 skipped) (0 failed)".encode()
stream5 = b"".join(agp5("A - 14", i, 50) + b"\r\n" + agp5("B - 15", i, 20) + b"\n" for i in range(1, 21)) \
    + b"Finished 20 tests on B - 15\n" + b"".join(agp5("A - 14", i, 50) + b"\r\n" for i in range(21, 51)) \
    + b"> Task :lib:connectedDebugAndroidTest\n" + agp5("B - 15", 1, 3) + b"\n" + b"BUILD SUCCESSFUL in 3s"
whole5 = fold5([stream5])
cut5 = fold5([stream5[i:i + 7] for i in range(0, len(stream5), 7)])
lines5 = whole5.decode().splitlines()
ok("M-5: AGP's count lines fold (first, each fifth, the last before Finished or at the run's end) the same, whole or cut "
   "every 7 bytes; other lines pass", whole5 == cut5 and lines5 == [
       "A - 14 Tests 1/50 completed. (0 skipped) (0 failed)", "B - 15 Tests 1/20 completed. (0 skipped) (0 failed)",
       "B - 15 Tests 4/20 completed. (0 skipped) (0 failed)", "B - 15 Tests 8/20 completed. (0 skipped) (0 failed)",
       "A - 14 Tests 10/50 completed. (0 skipped) (0 failed)", "B - 15 Tests 12/20 completed. (0 skipped) (0 failed)",
       "B - 15 Tests 16/20 completed. (0 skipped) (0 failed)", "A - 14 Tests 20/50 completed. (0 skipped) (0 failed)",
       "B - 15 Tests 20/20 completed. (0 skipped) (0 failed)", "Finished 20 tests on B - 15",
       "A - 14 Tests 30/50 completed. (0 skipped) (0 failed)", "A - 14 Tests 40/50 completed. (0 skipped) (0 failed)",
       "> Task :lib:connectedDebugAndroidTest", "B - 15 Tests 1/3 completed. (0 skipped) (0 failed)",
       "A - 14 Tests 50/50 completed. (0 skipped) (0 failed)", "BUILD SUCCESSFUL in 3s"])
if whole5 != cut5 or len(lines5) != 16:
    print("     ", lines5, cut5 == whole5)
again5 = fold5([b"".join(agp5("A", i, 30) + b"\n" for i in range(1, 20))
                + b"".join(agp5("A", i, 10) + b"\n" for i in range(1, 11))]).decode().splitlines()
ok("M-5: a device's run whose end Gradle did not print ends at the first line of its next run (another total): "
   "its last line, then the next run's first", [x.split(" completed")[0] for x in again5] == [
       "A Tests 1/30", "A Tests 6/30", "A Tests 12/30", "A Tests 18/30", "A Tests 19/30",
       "A Tests 1/10", "A Tests 2/10", "A Tests 4/10", "A Tests 6/10", "A Tests 8/10", "A Tests 10/10"])
# M-6: a boot's stages as adb shows them (offline, unauthorized, offline again, device while Android starts): each said
# once, in its AVD's state record while it boots (state shows it, refuse-at too), gone once it booted
pt = m.SDK / "platform-tools"
(pt / "adb.states").write_text("offline\nunauthorized\noffline\nunauthorized\ndevice\n")
(pt / "adb.bootlate").write_text("2\n")
(m.SDK / "emulator" / "emulator.stay").write_text("")
real_sleep, keep_auth, looked = m.time.sleep, m.AUTH_WAIT_S, []
def look(s):            # each pause of the boot: what another connection's state shows now
    n = len(said)
    m.state_view([])
    looked.extend(said[n:]); del said[n:]
m.time.sleep, m.AUTH_WAIT_S = look, 120
said.clear()
try:
    m.emu_start("localavd")
    booted_rec = m.emu_state("localavd") or {}
    n = len(said); m.state_view([]); after_boot = said[n:]; del said[n:]
finally:
    m.time.sleep, m.AUTH_WAIT_S = real_sleep, keep_auth
    m.emu_stop("localavd")
    for f in (pt / "adb.states", pt / "adb.bootlate", m.SDK / "emulator" / "emulator.stay"):
        f.unlink(missing_ok=True)
stage_lines = [s for s in said if " stage=" in s]
ok("M-6: a boot says each stage once, in order (offline, unauthorized with refuse-at, booting, settling), then booted",
   [s.split(" t=")[0] for s in stage_lines] == [f"avd localavd stage={x}" for x in
                                                 ("adb-offline", "adb-unauthorized", "booting", "settling")]
   and stage_lines[1].endswith(" refuse-at=120s") and said[-1].startswith("avd localavd booted as emulator-"))
if len(stage_lines) != 4:
    print("     ", said)
ok("M-6: state from another connection shows the stage while the AVD boots, its refusal time too",
   any(s.startswith("avd localavd booting as emulator-") and " for lsktest: stage=adb-unauthorized t=" in s
       and " refuse-at=12" in s for s in looked)
   and any(" for lsktest: stage=booting t=" in s for s in looked))
ok("M-6: once booted, its record holds no stage, and state shows it running",
   booted_rec and "stage" not in booted_rec and any(s.startswith("avd localavd running as ") for s in after_boot)
   and not any(" booting as " in s for s in after_boot))
# a stage whose boot's job ended (killed mid-boot): no boot to any reader, and the next use takes it out
ended = subprocess.Popen(["sleep", "30"]); ended_stamp = m.proc_stamp(ended.pid); ended.kill(); ended.wait()
m.emu_save("stale", {"avd": "stale", "peer": "lsktest", **m.proc_stamp(os.getpid()), "port": 5570,
                     "serial": "emulator-5570", "started": time.time(), "last_used": 0,
                     "stage": {"name": "booting", "since": time.time(), "refuse_at": None, "by": ended_stamp}})
n = len(said); m.state_view([]); stale_view = said[n:]; del said[n:]
m.emu_touch("stale")
stale_rec = m.read_record(m.EMUS / "stale.json") or {}
ok("M-6: a stage left by a boot's job that ended is no boot to state, and a use's touch keeps it (the next job takes "
   "that boot over)",
   any(s.startswith("avd stale running as emulator-5570") for s in stale_view) and "stage" in stale_rec
   and stale_rec.get("last_used") == 0 and m.orphan_stage(stale_rec) is not None)
(m.EMUS / "stale.json").unlink(missing_ok=True)
# M-6: a job that waits for another job's boot of its AVD: the boot ends booted (the AVD's record, the stage gone),
# ends otherwise (the record gone: its stop's reason), or its job ends first (a stage of a dead job: half booted)
def waited(then):
    """wait_boot on waitavd, booted by a live other process, whose first pause runs then(rec, booter): (said, what it
    returned or the refusal's text)."""
    booter = subprocess.Popen(["sleep", "30"])
    rec = {"avd": "waitavd", "peer": "lsktest", **m.proc_stamp(os.getpid()), "port": 5572, "serial": "emulator-5572",
           "started": time.time() - 30, "last_used": 0,
           "stage": {"name": "booting", "since": time.time() - 5, "refuse_at": None, "by": m.proc_stamp(booter.pid),
                     "job": "20261220-101010-avd-start-77"}}
    m.emu_save("waitavd", rec)
    real_sleep, n = m.time.sleep, len(said)
    m.time.sleep = lambda s: then(rec, booter)
    try:
        got = m.wait_boot("waitavd", m.emu_state("waitavd"))
    except m.Refuse as e:
        got = str(e)
    finally:
        m.time.sleep = real_sleep
        booter.kill(); booter.wait()
        (m.EMUS / "waitavd.json").unlink(missing_ok=True)
    out = said[n:]; del said[n:]
    return out, got
def booted(rec, booter):
    m.emu_save("waitavd", {k: v for k, v in rec.items() if k != "stage"})
def stopped(rec, booter):
    m.note_stop("waitavd", rec, "it did not boot in 10 min at avd start", by="_system")
    (m.EMUS / "waitavd.json").unlink()
def job_gone(rec, booter):
    booter.kill(); booter.wait()
w_ok, w_rec = waited(booted)
w_stop = waited(stopped)[1]
w_gone = waited(job_gone)[1]
ok("M-6: a job that waits for another job's boot says one stage line (the boot's job named), and gets the AVD once "
   "it booted",
   isinstance(w_rec, dict) and w_rec.get("serial") == "emulator-5572" and len(w_ok) == 1
   and w_ok[0].startswith("avd waitavd stage=booting t=3")
   and w_ok[0].endswith("s: another job of yours boots it (20261220-101010-avd-start-77); waiting for that boot"))
ok("M-6: a boot waited for that ends otherwise refuses with how it ended (its stop record)",
   isinstance(w_stop, str) and w_stop.startswith("avd waitavd: the boot this job waited for ended without it running; "
                                                 "avd waitavd stopped at ")
   and w_stop.endswith(" by Lanstoke: it did not boot in 10 min at avd start"))
ok("M-6: a boot whose job ended before it booted: the job that waited is handed it to take over (None)",
   w_gone is None)
if not (isinstance(w_rec, dict) and isinstance(w_stop, str) and w_gone is None):
    print("     ", w_ok, w_rec, w_stop, w_gone)
# L-28: the guest's network at avd start: its default network waited for (NET_WAIT_S), then a public name looked up;
# what is missing is said in the booted line and logged, and the AVD runs on (D-4: warn)
def net_boot(*flags, wait=0, ping_s=20):
    """The booted line of one avd start of localavd with these fake adb flags (adb.netlate: 2 calls without a
    network), and its adb calls; the AVD is stopped again."""
    m.NET_WAIT_S, m.NET_PING_S = wait, ping_s
    for f in flags:
        (pt / f).write_text("2" if f in ("adb.netlate", "adb.validlate") else "")
    (m.SDK / "emulator" / "emulator.stay").write_text("")
    (pt / "adb.calls").write_text("")
    said.clear()
    try:
        m.emu_start("localavd")
        return next((s for s in said if " booted as " in s), "no booted line"), (pt / "adb.calls").read_text()
    except m.Refuse as e:
        return f"refused: {e}", ""
    finally:
        m.emu_stop("localavd")
        m.NET_WAIT_S, m.NET_PING_S = 30, 20
        for f in flags:
            (pt / f).unlink(missing_ok=True)
        (m.SDK / "emulator" / "emulator.stay").unlink(missing_ok=True)
line, calls = net_boot("adb.netlate", wait=30)
ok("L-28: avd start waits for the guest's default network, then looks a name up: network=ok",
   line.endswith("; network=ok") and calls.count("shell dumpsys connectivity") == 3
   and calls.count("shell ping") == 1 and "shell ping -n -c 1 -W 1 connectivitycheck.gstatic.com" in calls
   and "list-networks" not in calls)
if not line.endswith("; network=ok"):
    print("     ", line)
line, calls = net_boot("adb.nonet")
errs = (m.LOGS / "errors.log").read_text()
ok("L-28: no default network: network=none (no default network), no lookup, logged; the AVD runs on",
   " network=none (no default network)" in line and "shell cmd wifi list-networks" in calls and "shell ping" not in calls
   and "avd localavd (emulator-5" in errs and ", lsktest) booted with no network: none (no default network) (L-28)" in errs)
if " network=none (no default network)" not in line:
    print("     ", line)
line, calls = net_boot("adb.netlate", "adb.nowifi", wait=30)
ok("L-28: no saved Wi-Fi network while the wait began, a default network before its end: network=ok, the saved "
   "networks never asked (only at the deadline)", line.endswith("; network=ok") and "list-networks" not in calls
   and calls.count("shell dumpsys connectivity") == 3)
line, _ = net_boot("adb.nonet", "adb.nowifi")
ok("L-28: no default network and no saved Wi-Fi network (cmd wifi list-networks): said so",
   " network=none (no saved Wi-Fi network)" in line)
if " network=none (no saved Wi-Fi network)" not in line:
    print("     ", line)
# L-28: ping's own words decide: only a lookup that failed is "name lookup failed"; a ping that did not run or end is
# "unknown", whose line is logged too
for flags, want, logged, kw in (
        (("adb.noroute",), "network=none (no route out)", "no network: none (no route out)", {}),
        (("adb.noping", "adb.novalid"), "network=unknown (no ping in the guest)", "network=unknown (no ping in the guest)",
         {}),
        (("adb.pingslow", "adb.novalid"), "network=unknown (ping did not end in 1 s)",
         "network=unknown (ping did not end in 1 s)", {"ping_s": 1}),
        (("adb.pingperm", "adb.novalid"), "network=unknown (ping exited 2: ping: socket: Permission)",
         "network=unknown (ping exited 2: ping: socket: Permission)", {}),
        (("adb.novalid",), "network=ok (not validated)", "network=ok (not validated)", {})):
    line, _ = net_boot(*flags, **kw)
    ok(f"L-28: ping ({', '.join(flags)}): {want}, logged", line.endswith(f"; {want}")
       and f", lsktest) booted with {logged} (L-28)" in (m.LOGS / "errors.log").read_text())
    if not line.endswith(f"; {want}"):
        print("     ", line)
# L-28: VALIDATED on the default network's own line only (network 99's is no proof); one that comes late is waited
# for; with it, a ping that could not tell still means ok (Android's own check resolved a public name)
line, calls = net_boot("adb.validlate", wait=30)
ok("L-28: a network validated late: waited for (3 dumpsys calls), then network=ok",
   line.endswith("; network=ok") and calls.count("shell dumpsys connectivity") == 3)
line, calls = net_boot("adb.noping")
ok("L-28: a VALIDATED default network, no ping in the guest: network=ok", line.endswith("; network=ok"))
line, calls = net_boot("adb.nonai", wait=30)
ok("L-28: a dump with no line for the default network: VALIDATED not seen, so network=ok (not validated), at once",
   line.endswith("; network=ok (not validated)") and calls.count("shell dumpsys connectivity") == 1)
line, calls = net_boot("adb.toybox")
ok("L-28: toybox's ping (no -n, 'Ping' in its first line): asked again without -n; network=ok",
   line.endswith("; network=ok") and "shell ping -n -c 1 -W 1 " in calls and "shell ping -c 1 -W 1 " in calls)
ok("L-28: on this host's network (LSK_NETWORK=shared) avd start leaves the guest's mobile data and Wi-Fi alone",
   "shell svc " not in calls)
# L-28: an AVD of its own network: its mobile data off after the boot (its cellular network carries no HTTPS through
# the filter, and Android may drop Wi-Fi for it), Wi-Fi off and on once when it is not the default network then; a
# change boot (avd wipe) and LSK_AVD_MOBILE_DATA=on do neither. Its boot here marked own (the namespace is the section
# "network of their own"'s)
real_boot = m.boot
def own_boot(*a, **k):
    if len(a) > 6:
        a = (*a[:6], True, *a[7:])
    else:
        k["own"] = True
    return real_boot(*a, **k)
m.boot, m.WIFI_WAIT_S, m.WIFI_CYCLE_S = own_boot, 0, 0
try:
    line, calls = net_boot()
    ok("L-28: own network: avd start turns the guest's mobile data off before the network check; Wi-Fi is the "
       "default network, so no Wi-Fi cycle", line.endswith("; network=ok") and calls.count("shell svc data disable") == 1
       and "shell svc wifi" not in calls and calls.index("shell svc data disable") < calls.index("shell ping"))
    if not line.endswith("; network=ok"):
        print("     ", line)
    n_err = (m.LOGS / "errors.log").read_text().count("Wi-Fi turned off and on again (L-28)")
    line, calls = net_boot("adb.cellular")
    errs = (m.LOGS / "errors.log").read_text()
    ok("L-28: own network: the default network not Wi-Fi after mobile data went off: Wi-Fi off, then on, once; "
       "logged; then network=ok", line.endswith("; network=ok") and calls.count("shell svc wifi disable") == 1
       and calls.count("shell svc wifi enable") == 1
       and calls.index("shell svc data disable") < calls.index("shell svc wifi disable")
       < calls.index("shell svc wifi enable") < calls.index("shell ping")
       and errs.count("Wi-Fi turned off and on again (L-28)") == n_err + 1
       and "its default network was not Wi-Fi after 0 s" in errs)
    if not line.endswith("; network=ok"):
        print("     ", line)
    m.CONF["LSK_AVD_MOBILE_DATA"] = "on"
    line, calls = net_boot("adb.cellular")
    ok("L-28: own network, LSK_AVD_MOBILE_DATA=on: the guest's mobile data and Wi-Fi left alone",
       "shell svc " not in calls and " booted as " in line)
    m.CONF["LSK_AVD_MOBILE_DATA"] = "off"
    keep_wipe = m.CONF["LSK_WIPE_AVDS"]
    m.CONF["LSK_WIPE_AVDS"] = "localavd"
    (m.SDK / "emulator" / "emulator.stay").write_text("")
    (pt / "adb.calls").write_text("")
    try:
        m.avd_wipe("localavd")
        werr = ""
    except m.Refuse as e:
        werr = str(e)
    finally:
        (m.SDK / "emulator" / "emulator.stay").unlink(missing_ok=True)
        m.CONF["LSK_WIPE_AVDS"] = keep_wipe
    ok("L-28: own network: a change boot (avd wipe) leaves the guest's mobile data and Wi-Fi alone",
       not werr and "shell svc " not in (pt / "adb.calls").read_text())
    if werr:
        print("     ", werr)
finally:
    m.boot, m.WIFI_WAIT_S, m.WIFI_CYCLE_S = real_boot, 6, 2
    m.CONF["LSK_AVD_MOBILE_DATA"] = "off"
    (pt / "adb.cellular").unlink(missing_ok=True)
# avd wipe: a listed, stopped AVD: snapshots removed, -wipe-data, logged, booted once, stopped
m.CONF["LSK_WIPE_AVDS"] = "localavd"
snap = m.avd_dir("localavd") / "snapshots" / "default_boot"
snap.mkdir(parents=True); (snap / "snapshot.pb").write_text("x")
(m.SDK / "emulator" / "emulator.stay").write_text("")
(m.SDK / "emulator" / "emulator.calls").write_text("")
(m.SDK / "emulator" / "emulator.ram").write_text("5120")      # what the emulator's log says it gave the AVD (L-33)
said.clear()
try:
    m.avd_wipe("localavd")
    wipe_err = ""
except m.Refuse as e:
    wipe_err = str(e)
finally:
    (m.SDK / "emulator" / "emulator.stay").unlink()
    (m.SDK / "emulator" / "emulator.ram").unlink()
ram_rec = m.read_record(m.ram_dir() / "localavd.json") or {}
ok("L-33: after a boot, the RAM the emulator's log named is kept for the AVD", ram_rec.get("ram_mb") == 5120
   and m.avd_ram("localavd") == (5120, "measured at its last boot"))
emu_calls = (m.SDK / "emulator" / "emulator.calls").read_text()
ok("avd wipe: launched -read-only, cold and -wipe-data",
   all(f in emu_calls for f in ("-avd localavd", "-read-only", "-no-snapshot-load", "-no-snapshot-save", "-wipe-data")))
ok("avd wipe: the AVD's snapshots removed", not snap.parent.exists())
wl = (m.LOGS / "avd-changes.log").read_text() if (m.LOGS / "avd-changes.log").exists() else ""
ok("avd wipe: logged with the CLIENT and the AVD", "lsktest" in wl and " localavd wipe " in wl)
ok("avd wipe: booted once, then stopped", not wipe_err and not (m.EMUS / "localavd.json").exists()
   and any("wiped avd localavd" in s for s in said))
# while a wipe boots, nobody drives or reuses the AVD
m.emu_save("localavd", {"avd": "localavd", "peer": "lsktest", **m.proc_stamp(os.getpid()), "port": 5560,
                        "serial": "emulator-5560", "started": 0, "last_used": 0, "change": "wipe"})
for name, fn in (("device actions", lambda: m.my_emu("localavd")), ("avd start / test", lambda: m.emu_start("localavd"))):
    try:
        fn()
        ok(f"avd wipe: {name} refused while it boots", False)
    except m.Refuse as e:
        ok(f"avd wipe: {name} refused while it boots", "being changed for good" in str(e))
(m.EMUS / "localavd.json").unlink()
# avd uninstall: a listed, stopped AVD boots writable once; the app goes, then the snapshots
m.CONF["LSK_UNINSTALL_AVDS"] = "localavd"
def uninstall_run(installed):
    snap.mkdir(parents=True, exist_ok=True); (snap / "snapshot.pb").write_text("x")
    (m.SDK / "emulator" / "emulator.stay").write_text("")
    (m.SDK / "platform-tools" / "adb.nopkg").unlink(missing_ok=True)
    if not installed:
        (m.SDK / "platform-tools" / "adb.nopkg").write_text("")
    for f in ("emulator/emulator.calls", "platform-tools/adb.calls"):
        (m.SDK / f).write_text("")
    said.clear()
    try:
        m.avd_uninstall("localavd", "com.example.app")
        return ""
    except m.Refuse as e:
        return str(e)
    finally:
        (m.SDK / "emulator" / "emulator.stay").unlink()
        (m.SDK / "platform-tools" / "adb.nopkg").unlink(missing_ok=True)
err = uninstall_run(True)
emu_calls = (m.SDK / "emulator" / "emulator.calls").read_text()
adb_calls = (m.SDK / "platform-tools" / "adb.calls").read_text()
ok("avd uninstall: boots writable (no -read-only), cold, never -wipe-data",
   "-avd localavd" in emu_calls and "-read-only" not in emu_calls and "-wipe-data" not in emu_calls
   and "-no-snapshot-load" in emu_calls and "-no-snapshot-save" in emu_calls)
ok("avd uninstall: adb uninstall, then a guest sync", "uninstall com.example.app" in adb_calls and "shell sync" in adb_calls)
ok("avd uninstall: done, stopped, snapshots removed, logged",
   not err and not (m.EMUS / "localavd.json").exists() and not snap.parent.exists()
   and " localavd uninstall com.example.app " in (m.LOGS / "avd-changes.log").read_text()
   and any("uninstalled com.example.app from avd localavd for good" in s for s in said))
if err or (m.EMUS / "localavd.json").exists() or snap.parent.exists():
    print("     err:", err, "| state left:", (m.EMUS / "localavd.json").exists(), "| snapshots left:", snap.parent.exists())
n_log = (m.LOGS / "avd-changes.log").read_text().count("uninstall")
err = uninstall_run(False)
ok("avd uninstall: an app not installed: refused, stopped, snapshots kept, nothing logged",
   "is not installed on avd localavd; its apps are unchanged" in err and not (m.EMUS / "localavd.json").exists()
   and snap.exists() and (m.LOGS / "avd-changes.log").read_text().count("uninstall") == n_log
   and "uninstall com.example.app" not in (m.SDK / "platform-tools" / "adb.calls").read_text())
real_emu_stop = m.emu_stop
m.emu_stop = lambda avd, **k: (m.EMUS / f"{avd}.json").unlink(missing_ok=True) or ("killed" if k.get("wait_s") == 120 else True)
err = uninstall_run(True)
m.emu_stop = real_emu_stop
ok("avd uninstall: an emulator that had to be killed: reported as possibly damaged, snapshots kept",
   "did not quit within 2 minutes and was killed" in err and snap.exists())
# M-6: a cancel after adb uninstall said Success, and a second one while the writable AVD stops: both wait for the
# uninstall, the sync, the stop (its full 120 s grace) and the snapshots' removal, then end the job, which names what
# changed (before: the snapshots that bring the app back were kept, the RESULT said only cancelled, and a second cancel
# cut the stop short)
real_adb, real_emu_stop, terms = m.adb, m.emu_stop, []
def adb_then_cancel(serial, *a, **k):
    r = real_adb(serial, *a, **k)
    if a[:1] == ("uninstall",):
        terms.append("uninstall"); os.kill(os.getpid(), signal.SIGTERM)
    return r
def stop_then_cancel(avd, **k):
    terms.append(f"stop {k.get('wait_s')}"); os.kill(os.getpid(), signal.SIGTERM)
    return real_emu_stop(avd, **k)
m.adb, m.emu_stop = adb_then_cancel, stop_then_cancel
m.CHANGED.clear()
try:
    got_u = uninstall_run(True) or "ended"
except KeyboardInterrupt:
    got_u = "cancelled"
finally:
    m.adb, m.emu_stop = real_adb, real_emu_stop
adb_u = (m.SDK / "platform-tools" / "adb.calls").read_text()
ok("M-6: avd uninstall cancelled after the uninstall, and again while its AVD stops: the sync, the stop and the "
   "snapshots' removal end first; then the job ends cancelled, naming what changed",
   got_u == "cancelled" and terms == ["uninstall", "stop 120"] and "shell sync" in adb_u
   and not (m.EMUS / "localavd.json").exists() and not snap.parent.exists()
   and m.changed_note() == " (uninstalled; snapshots removed)")
if got_u != "cancelled" or terms != ["uninstall", "stop 120"]:
    print("     ", got_u, terms, m.changed_note())
m.CHANGED.clear()
# ... a wipe cancelled while its check boot runs: the data was reset at its launch; the stop runs to its end
m.CONF["LSK_WIPE_AVDS"] = "localavd"
snap.mkdir(parents=True, exist_ok=True); (snap / "snapshot.pb").write_text("x")
(m.SDK / "emulator" / "emulator.stay").write_text("")
real_state = m.adb_state
def state_then_cancel(serial):
    m.adb_state = real_state
    os.kill(os.getpid(), signal.SIGTERM)
    return real_state(serial)
m.adb_state = state_then_cancel
try:
    m.avd_wipe("localavd"); got_w = "ended"
except KeyboardInterrupt:
    got_w = "cancelled"
except m.Refuse as e:
    got_w = str(e)
finally:
    m.adb_state = real_state
    (m.SDK / "emulator" / "emulator.stay").unlink()
ok("M-6: avd wipe cancelled while its check boot runs: stopped, and the job names what changed (wiped at launch)",
   got_w == "cancelled" and not (m.EMUS / "localavd.json").exists() and not snap.parent.exists()
   and m.changed_note() == " (wiped at launch)")
if got_w != "cancelled":
    print("     ", got_w, m.changed_note())
m.CHANGED.clear()
# L-33: an AVD needs the RAM the emulator runs it with (the largest of hw.ramSize, the least the emulator gives its
# screen, what its log said at its last boot) + LSK_EMU_OVERHEAD_MB, at least LSK_EMU_MIN_MB
cfg = m.avd_dir("localavd") / "config.ini"
cfg.parent.mkdir(parents=True, exist_ok=True)
keep_conf = dict(m.CONF)
m.CONF.update(LSK_EMU_OVERHEAD_MB="2048", LSK_EMU_MIN_MB="3000")
cfg.write_text("hw.ramSize=2048M\nhw.lcd.width=1080\nhw.lcd.height=2400\nhw.lcd.density=420\n")     # a phone: 411 dp
ok("L-33: the record of a boot under another config.ini is not used", m.avd_ram("localavd")[1] != "measured at its last boot")
ok("L-33: a phone AVD: the emulator's least (2560) over its hw.ramSize, + the overhead",
   m.avd_ram("localavd") == (2560, "the emulator's least at 411dp") and m.avd_run_mb("localavd") == 4608)
cfg.write_text("hw.ramSize=1907\nhw.lcd.width=1600\nhw.lcd.height=2560\nhw.lcd.density=320\n")       # a tablet: 800 dp
ok("L-33: a tablet AVD (600 dp or more): 4096 MB whatever hw.ramSize says",
   m.avd_ram("localavd") == (4096, "the emulator's least at 800dp") and m.avd_run_mb("localavd") == 6144)
log = m.LOGS / "ramtest.log"
log.write_text("INFO | Increasing RAM size to 3000MB\n")
m.keep_measured_ram("localavd", log, 0)
ok("L-33: a measure below the figure never lowers it", m.avd_ram("localavd")[0] == 4096)
log.write_text(log.read_text() + "INFO | Increasing RAM size to 6144 MB\nINFO | Increasing RAM size to 99999999MB\n")
ok("L-33: the measure from this start's part of the log only, a figure out of range ignored",
   m.keep_measured_ram("localavd", log, len("INFO | Increasing RAM size to 3000MB\n")) == 6144
   and m.avd_ram("localavd") == (6144, "measured at its last boot") and m.avd_run_mb("localavd") == 8192)
ok("L-33: a log that cannot be read keeps the record", m.keep_measured_ram("localavd", m.LOGS / "none.log", 0) == 0
   and m.avd_ram("localavd")[0] == 6144)
cfg.write_text("hw.ramSize=8G\nhw.lcd.width=1600\nhw.lcd.height=2560\nhw.lcd.density=320\n")
ok("L-33: config.ini changed: hw.ramSize again, the old measure set aside", m.avd_ram("localavd") == (8192, "hw.ramSize"))
cfg.write_text("hw.ramSize=1907\nhw.lcd.width=1600\nhw.lcd.height=2560\nhw.lcd.density=320\n")
real_avail, real_box_stop = m.mem_avail_mb, m.box_stop
m.mem_avail_mb, m.box_stop = (lambda: 4500), (lambda: False)
try:
    m.ensure_emu_memory("localavd"); err = ""
except m.Refuse as e:
    err = str(e)
ok("L-33: avd start refused below the figure, naming its parts",
   "4500 MB available, an emulator of avd localavd needs 8192 MB (RAM 6144 MB: measured at its last boot, + 2048 MB)" in err)
m.mem_avail_mb, m.box_stop = real_avail, real_box_stop
real_names = m.avd_names
m.avd_names = lambda: ["fakeavd", "localavd", "smallavd"]
ok("L-33: can start now counts with the cheapest AVD that is not running",
   m.emu_need_mb([{"avd": "fakeavd"}]) == 4608 and m.emu_need_mb([{"avd": "fakeavd"}, {"avd": "smallavd"}]) == 8192)
m.avd_names = lambda: ["fakeavd"]
ok("L-33: ... and with the least any AVD needs when every one runs", m.emu_need_mb([{"avd": "fakeavd"}]) == 4608)
m.avd_names = real_names
ok("L-33: a boot whose log shows no raise clears the record: hw.ramSize and the least count again",
   m.keep_measured_ram("localavd", log, log.stat().st_size) == 0 and not (m.ram_dir() / "localavd.json").exists()
   and m.avd_ram("localavd") == (4096, "the emulator's least at 800dp"))
log.unlink(); cfg.unlink()
m.CONF.clear(); m.CONF.update(keep_conf)
# an AVD name outside the AVD-name rule (../x) builds no path, whoever calls: refused, or nothing read
def refused(f, *a):
    try:
        f(*a)
    except m.Refuse as e:
        return str(e).startswith("bad ")
    return False
ok("names: every function that builds a path from an AVD name refuses ../",
   all(refused(f, *a) for f, *a in ((m.emu_state, "../x"), (m.state_file, "../x"), (m.emu_save, "../x", {}),
                                    (m.note_stop, "../x", {}, "why"), (m.root_mark, "../x"), (m.new_run_dir, "../x"),
                                    (m.run_dirs, "../x"),
                                    (m.ram_record, "x/../../y"), (m.keep_measured_ram, "../x", m.LOGS / "none", 0),
                                    (m.exited_why, "../x", {}), (m.record_pidns, "avd-../x", 1),
                                    (m.record_pidns, "other-x", 1), (m.Lock, "proj@a@../b"), (m.check_avd, "../x"),
                                    (m.avd_dir, "../x"))))
ok("names: ... and a reader finds nothing for it", m.measured_ram("../x", {}) == 0 and m.last_stop("../x") is None
   and m.created_by("../x") == "")
(m.EMUS / "a stray file.json").write_text("{}")
ok("names: a stray file in emus/ is no AVD of Lanstoke's (status, avd list, the reaper go on)",
   "a stray file" not in m.lsk_avd_names() and m.emus_running() is not None)
(m.EMUS / "a stray file.json").unlink()
# JDKs the box can see: a JDK with javac and a release file, listed once (a symlink to it is the same one)
jvm = m.HOME / "jvm"
for name, ver, javac in (("jdk-17", "17.0.9", True), ("jre-21", "21.0.1", False), ("jdk-8", "1.8.0_402", True)):
    (jvm / name / "bin").mkdir(parents=True)
    (jvm / name / "release").write_text(f'IMPLEMENTOR="x"\nJAVA_VERSION="{ver}"\n')
    if javac:
        (jvm / name / "bin" / "javac").write_text("")
os.symlink(jvm / "jdk-17", jvm / "default-java")
(jvm / "jdk-17" / "bin" / "java").write_text("#!/bin/sh\n"); os.chmod(jvm / "jdk-17" / "bin" / "java", 0o755)
m.CONF["LSK_JAVA_HOME"] = str(jvm / "default-java")          # its real path is jdk-17: listed once
m.JDK_ROOTS, m.BOX_RO = [jvm], (str(m.HOME) + "/",)
ok("jdks: JDKs with javac, each once, with their major", m.jdks() == [(8, str(jvm / "jdk-8")), (17, str(jvm / "jdk-17"))])
gp = m.BOX / "home" / ".gradle" / "gradle.properties"
gp.parent.mkdir(parents=True, exist_ok=True); gp.write_text("old\n")
m.write_box_props()
ok("box gradle.properties rewritten, with the JDK paths",
   "old" not in gp.read_text() and f"org.gradle.java.installations.paths={jvm}/jdk-8,{jvm}/jdk-17\n" in gp.read_text())
# L-38: the box's Gradle init script gives a Test task's JVM the box's proxy, only in a box of its own network
init = m.BOX / "home" / ".gradle" / "init.d" / "lsk-test-proxy.gradle"
m.write_box_props(True)
it = init.read_text()
ok("L-38: a box of its own network: every Test task's JVM gets the proxy (Robolectric's too), loopback direct",
   all(it.count(f"'{k}': '{v}'") == 2 for k, v in (("http.proxyHost", "127.0.0.1"), ("http.proxyPort", "3128"),
           ("https.proxyHost", "127.0.0.1"), ("https.proxyPort", "3128"),
           ("http.nonProxyHosts", "localhost|127.*|[::1]|lsk-box-*"),
           ("robolectric.dependency.proxy.host", "127.0.0.1"), ("robolectric.dependency.proxy.port", "3128")))
   and "systemProp.https.proxyHost=127.0.0.1\n" in gp.read_text()
   and "systemProp.http.nonProxyHosts=localhost|127.*|[::1]|lsk-box-*\n" in gp.read_text())
ok("L-38: Gradle 8.8 and later: gradle.lifecycle.beforeProject (Isolated Projects), older Gradle: allprojects",
   "if (org.gradle.util.GradleVersion.current() >= org.gradle.util.GradleVersion.version('8.8')) {\n"
   "    gradle.lifecycle.beforeProject { p ->\n        p.tasks.withType(Test).configureEach { t ->\n            t.systemProperties([\n" in it
   and "} else {\n    allprojects { p ->\n        p.tasks.withType(Test).configureEach { t ->\n            t.systemProperties([\n" in it)
m.write_box_props(False)
ok("L-38: a box on this host's network: the init script is there and sets nothing, gradle.properties no proxy",
   init.is_file() and "proxy" not in init.read_text().split("Network).\n", 1)[1] and "systemProp" not in gp.read_text())
import shutil
shutil.rmtree(init.parent); os.symlink(outside, init.parent)
m.write_box_props(True)
ok("L-38: a link the box put at init.d is replaced by a folder, the folder it named untouched",
   init.parent.is_dir() and not init.parent.is_symlink() and "proxyHost" in init.read_text()
   and not (outside / "lsk-test-proxy.gradle").exists())
init.unlink(); m.box_env(None, {})
ok("L-38: a missing init script is written for the next command (a box started before the update)", init.is_file())
m.BOX_RO = ("/nowhere/",)
ok("jdks: outside what the box mounts, only the JDK Gradle runs on (mounted for it)", m.jdks() == [(17, str(jvm / "jdk-17"))])
ok("java_home: LSK_JAVA_HOME, its real path", m.java_home() == str(jvm / "jdk-17"))
e = m.box_env_vars()
ok("box env: JAVA_HOME and PATH start from LSK_JAVA_HOME",
   e is None or (e["JAVA_HOME"] == str(jvm / "jdk-17") and e["PATH"].startswith(f"{jvm}/jdk-17/bin:")))
def refusal(f):
    try:
        f(); return ""
    except m.Refuse as x:
        return str(x)
m.CONF["LSK_JAVA_HOME"] = str(jvm / "jre-21")
ok("java_home: a folder without bin/java refused with words", "has no bin/java" in refusal(m.java_home))
ok("status: the java line says so instead of crashing", "no JDK for Gradle" in m.java_line())
hb = m.HOME / "bin"; hb.mkdir(exist_ok=True); (hb / "java").write_text("#!/bin/sh\n"); os.chmod(hb / "java", 0o755)
m.CONF["LSK_JAVA_HOME"] = str(m.HOME)                          # the test's own home ($T/home), with a bin/java
ok("java_home: the home folder itself refused, never mounted", "a CLIENT's box must not see" in refusal(m.java_home))
(hb / "java").unlink()
ok("mount guard: nor what holds it, nor ~/.ssh or the Lanstoke home (a path not there yet too), nor ~/.gnupg "
   "this host does not have",
   "holds" in m.mount_refusal("/") and m.mount_refusal(m.HOME / ".ssh" / "x") and m.mount_refusal(m.LSK)
   and not (m.HOME / ".gnupg").exists() and m.mount_refusal(m.HOME / ".gnupg" / "x")
   and m.mount_refusal(m.HOME / "not-yet" / "jdk") == "" and m.mount_refusal(jvm / "jdk-17") == "")
m.CONF["LSK_JAVA_HOME"] = ""
# a project that pins org.gradle.java.home (a path on the CLIENT): this host's JDK of that major, or a refusal
m.BOX_RO = (str(m.HOME) + "/",)
pp = m.WS / "PinProj"; pp.mkdir(parents=True, exist_ok=True)
def pin(line):
    (pp / "gradle.properties").write_text(f"org.gradle.daemon=true\n{line}\n")
pin(f"org.gradle.java.home={jvm}/jdk-17")
ok("java home pin: a JDK the box has: left as it is", m.java_home_arg(pp) == [])
said.clear(); pin("org.gradle.java.home=/nonexistent/jvm/java-17-openjdk-amd64")
ok("java home pin: a CLIENT's path, JDK 17 here: -D with it, said",
   m.java_home_arg(pp) == [f"-Dorg.gradle.java.home={jvm}/jdk-17"] and any("java home: the project pins" in s for s in said))
pin("org.gradle.java.home=/nonexistent/java-11-openjdk")
r = refusal(lambda: m.java_home_arg(pp))
ok("java home pin: no JDK of that major: refused, named, written down for the host's user",
   "has no JDK 11" in r and "/nonexistent/java-11-openjdk" in r and "jdk 11" in m.REQUESTS.read_text())
pin("org.gradle.java.home=/opt/some-ide/jbr")
ok("java home pin: a path that names no version: refused", "cannot tell its Java version" in refusal(lambda: m.java_home_arg(pp)))
pin("# org.gradle.java.home=/nonexistent/java-11-openjdk")
ok("java home pin: a commented-out line pins nothing", m.java_home_arg(pp) == [])
# without the sandbox, a command that prints nothing still ends at its deadline
keep_sb = m.CONF["LSK_SANDBOX"]; m.CONF["LSK_SANDBOX"] = "0"
t0 = time.time(); rc = m.box_run(["sh", "-c", "sleep 30"], str(m.HOME), dict(os.environ), 1)
ok("box_run without the sandbox: a silent command is stopped at its deadline (124)", rc == 124 and time.time() - t0 < 10)
m.CONF["LSK_SANDBOX"] = keep_sb
# sdk list: a long answer is cut at whole lines; installed first, the newest available kept, the cut said
big = ("Installed packages:\n" + "".join(f"  platforms/android-{i}   1   P\n" for i in range(10, 20))
       + "\nAvailable packages:\n" + "".join(f"  ndk/{i}.0.0   1   NDK {'x' * 60}\n" for i in range(200)))
real_tool = m.sdk_tool
m.sdk_tool = lambda *a, **kw: types.SimpleNamespace(out=big, stalled="", why="", rc=0, last=[], secs=0, disk=0)
txt, _ = m.sdk_list("")
m.sdk_tool = real_tool
ok("sdk list: cut at whole lines, installed kept, the newest available kept, the cut said",
   len(txt) < 6500 and "platforms/android-10 " in txt and "ndk/199.0.0" in txt and "ndk/0.0.0" not in txt
   and "more lines not shown" in txt.splitlines()[-1])
# L-27: what counts as moving for the SDK tool's runner: each signal on its own (stall 0.6 s, each tool 1.8 s)
real_cli, real_sw = m.ANDROID_CLI, m.session_writes
fake_tool = m.HOME / "fake-android"
def run_tool(py, io=True, **kw):     # io: the tool's writes read from /proc; False: known, none; None: unknown
    fake_tool.write_text("#!/bin/sh\nexec python3 -I -c '" + py + "'\n"); fake_tool.chmod(0o755)
    m.ANDROID_CLI = str(fake_tool)
    m.session_writes = real_sw if io else (lambda sid: {}) if io is False else (lambda sid: None)
    try:
        return m.sdk_tool(["sdk", "install", "x"], "sdk install x", stall_s=kw.pop("stall_s", 0.6), **kw)
    finally:
        m.ANDROID_CLI, m.session_writes = real_cli, real_sw
loop = "import sys, time\nfor i in range(18):\n    {}\n    time.sleep(0.1)\n"
r = run_tool(loop.format('sys.stdout.write("\\r%d%%" % i); sys.stdout.flush()'))
ok("L-27: a progress line redrawn with new figures (no newline) keeps the SDK tool running", not r.stalled and r.rc == 0 and r.out == "17%")
r = run_tool(loop.format('sys.stdout.write("\\r[==] 10%"); sys.stdout.flush()'))
ok("L-27: the same progress line drawn again is no progress: stopped", r.why == "stalled" and r.secs < 1.6 and r.rc is None)
dl = m.HOME / "dl"; dl.mkdir()
r = run_tool(loop.format(f'open("{dl}/part", "ab").write(b"x" * 100)'), io=False, folders=[dl])
ok("L-27: new bytes on disk alone keep the SDK tool running", not r.stalled and r.disk == 1800)
r = run_tool(loop.format(f'open("{dl}/big", "ab").write(b"x" * 100_000)'), folders=[dl])
ok("L-27: 100 KB every 0.1 s into the package's folder keeps the SDK tool running", not r.stalled and r.rc == 0)
def own_write_bytes():
    return int(next(l for l in open("/proc/self/io") if l.startswith("write_bytes:")).split()[1])
wb0 = own_write_bytes(); (m.HOME / "wb-probe").write_bytes(b"x" * 100_000); wb_moves = own_write_bytes() > wb0
(m.HOME / "wb-probe").unlink()
if wb_moves:
    r = run_tool(loop.format(f'f = open("{m.HOME}/elsewhere.bin", "ab"); f.write(b"x" * 100_000); f.close()'))
    ok("L-27: 100 KB every 0.1 s written elsewhere (write_bytes alone) keeps it running", not r.stalled and r.rc == 0)
else:
    print("SKIP L-27: write_bytes alone: this test's folder is on a file system that counts no write_bytes (tmpfs?)")
r = run_tool(loop.format(f'f = open("{m.HOME}/elsewhere.bin", "ab"); f.write(b"x" * 10_000); f.close()'))
ok("L-27: under 64 KB written between two measures is no progress: stopped", r.why == "stalled" and r.rc is None)
(m.HOME / "elsewhere.bin").unlink()
r = run_tool(loop.format('open("/proc/self/stat").read(); open("/dev/zero", "rb").read(65536)'))
ok("L-27: a tool that only reads (polls /proc/self/stat): no progress, stopped", r.why == "stalled" and r.rc is None)
r = run_tool(loop.format('pass'), io=None)
ok("L-27: its writes unknown and no folder to watch: never quiet, it ends by itself", not r.stalled and r.rc == 0)
r = run_tool(loop.format('pass'), io=None, folders=[dl])
ok("L-27: its writes unknown, its folder still: stopped", r.why == "stalled" and r.rc is None)
pidf = m.HOME / "child.pid"
fake_tool.write_text(f"#!/bin/sh\necho waiting; sleep 30 & echo $! > {pidf}; exec sleep 30\n"); fake_tool.chmod(0o755)
m.ANDROID_CLI = str(fake_tool); r = m.sdk_tool(["sdk", "list", "--all"], "sdk list", stall_s=0.6); m.ANDROID_CLI = real_cli
import threading
for _ in range(40):                  # its signal is sent; its end may take a moment (time.sleep is patched above)
    try:                             # a zombie no one reaped yet (the test's subreaper) runs no more
        alive = open(f"/proc/{int(pidf.read_text())}/stat").read().rpartition(")")[2].split()[0] != "Z"
    except OSError:
        alive = False
    if not alive:
        break
    threading.Event().wait(0.05)
ok("L-27: a quiet tool is stopped, its children too", r.why == "stalled" and r.last == ["waiting"] and not alive)
if r.why != "stalled" or r.last != ["waiting"] or alive:
    print("     ", r.why, r.last, "child alive" if alive else "")
r = run_tool(loop.format('print(i, flush=True)'), cap_s=0.6)
ok("L-27: a list that keeps printing is still stopped at its most (too-long)", r.why == "too-long" and "the most a sdk install x may take" in r.stalled)
m.CONF["LSK_SDK_MAX_MIN"] = "0.015"                                 # 0.9 s
r = run_tool(loop.format('sys.stdout.write("\\r" + "|/-\\\\"[i % 4]); sys.stdout.flush()'))
ok("L-27: a spinner that keeps moving is stopped at LSK_SDK_MAX_MIN (too-long)",
   r.why == "too-long" and "(LSK_SDK_MAX_MIN)" in r.stalled and r.rc is None and r.secs < 1.6)
m.CONF["LSK_SDK_MAX_MIN"] = "zero"
ok("L-27: LSK_SDK_MAX_MIN that is no number above 0: 120 minutes", m.sdk_max_s() == 7200)
m.CONF["LSK_SDK_MAX_MIN"] = "120"
real_keep, m.SDK_RAW_KEEP = m.SDK_RAW_KEEP, 1000
r = run_tool('import sys\nfor i in range(3000): print("line", i)\n')
m.SDK_RAW_KEEP = real_keep
ok("L-27: only the tail of a long output is kept, from a line's start",
   r.rc == 0 and r.last[-1] == "line 2999" and len(r.out) <= 2000 and r.out.startswith("line ") and "line 5\n" not in r.out)
r = run_tool('import os, sys, time\nprint("done", flush=True)\nos.close(1)\nos.close(2)\ntime.sleep(2)\nsys.exit(0)\n')
ok("L-27: a tool that closes its output, then ends 2 s later, keeps its own exit code",
   r.rc == 0 and not r.stalled and r.last == ["done"])
m.CONF["LSK_SDK_STALL_MIN"] = "zero"
ok("L-27: LSK_SDK_STALL_MIN that is no number above 0: 5 minutes", m.sdk_stall_s() == 300)
m.CONF["LSK_SDK_STALL_MIN"] = "5"
ok("L-27: the screen as a terminal shows it: a redrawn line keeps its last drawing",
   m.screen(b"a\r\n[=  ] 1%\r[== ] 50%\r[===] 99%\nInstalled\n") == ["a", "[===] 99%", "Installed"])
# L-36: the load sampler: the 1-minute load from a fake /proc/loadavg, AVDs and builds of Lanstoke, read only
import json, threading
la = m.HOME / "loadavg"; la.write_text("1.00 0.5 0.4 1/100 42\n")
real_la, real_every = m.LOADAVG, m.LOAD_EVERY_S
m.LOADAVG, m.LOAD_EVERY_S = la, 0.05
m.EMUS.mkdir(parents=True, exist_ok=True); m.JOBS.mkdir(parents=True, exist_ok=True); m.LOCKS.mkdir(parents=True, exist_ok=True)
n_avds = m.avds_alive() + 1                     # those the tests above left running, and this one
(m.EMUS / "liveavd.json").write_text(json.dumps({"avd": "liveavd", "pid": os.getpid()}))
(m.EMUS / "goneavd.json").write_text(json.dumps({"avd": "goneavd", "pid": 2 ** 22 + 7}))
(m.JOBS / "20261219-000000-gradle-1.json").write_text(json.dumps({"status": "running", "pid": os.getpid()}))
(m.LOCKS / "gradle.owner").write_text("lsktest who 20261219-000000-gradle-1 00:00:00\n")
w = m.LoadWatch().start()
la.write_text("3.50 0.5 0.4 1/100 42\n"); threading.Event().wait(0.3)     # time.sleep is patched above
(m.LOCKS / "gradle.owner").unlink(); la.write_text("2.00 0.5 0.4 1/100 42\n"); w.end(); w.end()
want = f"cpus over 0s; at most {n_avds} AVD{'s' if n_avds != 1 else ''} and 1 build of Lanstoke at once"
ok("L-36: the load line: average and peak of the samples, the CPUs, the most AVDs and builds at once",
   w.line().startswith("load: avg ") and ", max 3.5 with " in w.line() and w.loads[0] == 1.0 and w.loads[-1] == 2.0
   and w.line().endswith(want))
print("     " + w.line(), w.loads) if not w.line().endswith(want) else None
ok("L-36: the sampler changes nothing: a gone AVD's state is left for emu_state", (m.EMUS / "goneavd.json").exists())
la.unlink(); w = m.LoadWatch().start(); w.end()
ok("L-36: no load to read: no line", w.line() == "")
for f in (m.EMUS / "liveavd.json", m.EMUS / "goneavd.json", m.JOBS / "20261219-000000-gradle-1.json"):
    f.unlink()
m.LOADAVG, m.LOAD_EVERY_S = real_la, real_every
# L-37: versions read for a run are kept only for the same boot, only the versions, never a '?'
vf = m.EMUS / "verav.json"
me, parent = m.proc_stamp(os.getpid()), m.proc_stamp(os.getppid())      # records are stamped (S-5): this test's own
real_rv = m.read_versions
def rv_with(change):
    def rv(serial):
        change(); return {"webview": "1.0", "gms": "2.0"}
    return rv
vf.write_text(json.dumps({"avd": "verav", **me, "last_used": 1}))
m.read_versions = rv_with(lambda: vf.write_text(json.dumps({"avd": "verav", **me, "last_used": 99})))
ok("L-37: versions read for a run: kept, a last_used written meanwhile stays",
   m.avd_versions("verav", "emulator-5560") == "webview=1.0 gms=2.0"
   and json.loads(vf.read_text()) == {"avd": "verav", **me, "last_used": 99, "versions": {"webview": "1.0", "gms": "2.0"}})
vf.write_text(json.dumps({"avd": "verav", **me}))
m.read_versions = rv_with(lambda: vf.write_text(json.dumps({"avd": "verav", **parent})))   # started again
ok("L-37: an AVD started again while its versions were read: the new boot's state kept as it is",
   m.avd_versions("verav", "emulator-5560") == "webview=1.0 gms=2.0" and json.loads(vf.read_text()) == {"avd": "verav", **parent})
vf.write_text(json.dumps({"avd": "verav", **me}))
m.read_versions = lambda serial: {"webview": "?", "gms": "2.0"}
ok("L-37: a '?' (adb did not say) is shown but not kept: read again next time",
   m.avd_versions("verav", "emulator-5560") == "webview=? gms=2.0" and "versions" not in json.loads(vf.read_text()))
m.read_versions = real_rv; vf.unlink()
# ZFS: the ARC above its minimum counts as available memory
arc = m.HOME / "arcstats"
arc.write_text("13 1 0x01 123 33456 1 2\nname type data\nhits 4 100\nc_min 4 1073741824\nsize 4 3221225472\n")
m.ARCSTATS = arc
ok("zfs: the ARC above c_min can be freed (2048 MB)", m.zfs_cache_mb() == 2048)
base = m.mem_avail_mb(); m.ARCSTATS = m.HOME / "none"
ok("memory available adds the freeable ZFS cache", abs(base - m.mem_avail_mb() - 2048) < 64)
ok("zfs: none without ZFS", m.zfs_cache_mb() == 0)
# workers for a build that names none: CPUs minus the load, 1..LSK_GRADLE_WORKERS (3 by default)
m.os.cpu_count = lambda: 8
for la, want in ((2.5, 3), (6.2, 1), (9.0, 1)):
    m.os.getloadavg = lambda la=la: (la, 0.0, 0.0)
    ok(f"workers: 8 CPUs, load {la} -> {want}", m.job_workers()[0] == want)
sys.exit(1 if bad else 0)
PY

# Step 2b (S-5, S-6, S-8, S-9) in lsk-job's own process: it stops only what it started, a box's process is never local
# use, another CLIENT's work shows as counts, a broken record breaks nothing. Every process signalled here is this test's.
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I -B - "$JOB" "$T" <<'PY' || fails=$((fails + 1))
import errno, importlib, importlib.machinery, importlib.util, json, os, shutil, stat, subprocess, sys, time, types
from pathlib import Path
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
entry = importlib.util.module_from_spec(spec); spec.loader.exec_module(entry)
MODS = [importlib.import_module(f"lsk_job.{n}") for n in sys.modules["lsk_job"].MODULES]
class Modules:
    def _home(self, name):
        for mod in MODS:
            if name in vars(mod) and not isinstance(vars(mod)[name], types.ModuleType):
                return mod
        raise AttributeError(name)
    def __getattr__(self, name):
        return getattr(self._home(name), name)
    def __setattr__(self, name, value):
        setattr(self._home(name), name, value)
m = Modules()
JOB, T = sys.argv[1], sys.argv[2]
RUN = T.rpartition(".")[2]     # this run's own word (RUN in the shell part): in each AVD name of a fake emulator process
bad = 0
def ok(name, cond):
    global bad
    print(("PASS " if cond else "FAIL ") + name); bad += 0 if cond else 1
def none_left(pattern, wait=30):
    """The processes (pgrep -f) matching pattern still there after up to wait seconds, polled: [] once none is
    (a process SIGKILLed a moment ago can still be on its way out). An error of pgrep is never 'none'."""
    t0 = time.time()
    while True:
        r = subprocess.run(["pgrep", "-f", "--", pattern], capture_output=True, text=True)
        if r.returncode == 1:
            return []
        if r.returncode != 0 or time.time() - t0 >= wait:
            return r.stdout.split() or [f"pgrep exit {r.returncode}"]
        time.sleep(0.1)
def job(*words, peer="lsktest"):
    r = subprocess.run([sys.executable, "-I", JOB, *words], capture_output=True, text=True, timeout=120,
                       env={**os.environ, "LSK_PEER": peer})
    return r.returncode, r.stdout + r.stderr
def sleeper():
    return subprocess.Popen(["sleep", "120"], start_new_session=True)
def jobrec(jid, p, peer="lsktest", **over):
    d = {"id": jid, "peer": peer, "who": "t", "cmd": ["gradle", "P", ":a"], **m.proc_stamp(p.pid), "start": time.time(),
         "status": "running", **over}
    (m.JOBS / f"{jid}.json").write_text(json.dumps(d))
    return d
OTHER_BOOT = "00000000-0000-4000-8000-000000000000"
errors = m.LOGS / "errors.log"

# S-5: group mode stops at once when the leader's pid turns out to be another process's (its group then is that one's)
grp = subprocess.Popen(["sh", "-c", "sleep 30 & sleep 30 & wait"], start_new_session=True); time.sleep(0.3)
grec = m.proc_stamp(grp.pid)
seen_n = m.signal_recorded(grec, 0, group=True)[0]
real_stat, calls = m.proc_stat, []
def later_reused(p):
    st = real_stat(p)
    if st and int(p) == grp.pid:
        calls.append(1)
        if len(calls) > 1:
            return (*st[:3], st[3] + 1, *st[4:])
    return st
m.proc_stat = later_reused
reused_n = m.signal_recorded(grec, 0, group=True)[0]
m.proc_stat = real_stat
m.signal_recorded(grec, 9, group=True); grp.wait()
ok("S-5: group mode: the leader's session is found whole, and nothing once the leader's pid is another process's",
   seen_n == 3 and reused_n == 0)

# S-5: cancel signals the process its record names only when it is still that process (this boot, its start time)
sp = sleeper(); ticks = m.proc_stamp(sp.pid)["ticks"]
for n, over, why in (("91", {"ticks": ticks + 1}, "its pid is another process's now"),
                     ("92", {"boot_id": OTHER_BOOT}, "its record is from before this host last started"),
                     ("93", {"boot_id": None, "ticks": None}, "its record has no start time")):
    d = jobrec(f"20991231-000000-gradle-{n}", sp, **over)
    if over.get("ticks", 1) is None:
        d.pop("boot_id"); d.pop("ticks"); (m.JOBS / f"{d['id']}.json").write_text(json.dumps(d))
    rc, out = job("cancel", d["id"])
    time.sleep(0.2)
    ok(f"S-5: cancel: {why}: refused, the process left running", rc == 2 and f"was not cancelled: {why}" in out
       and sp.poll() is None)
jobrec("20991231-000000-gradle-94", sp)
rc, out = job("cancel", "20991231-000000-gradle-94")
try:
    got = sp.wait(timeout=10)
except subprocess.TimeoutExpired:
    got = None
ok("S-5: cancel: the record's own process (this boot, its start time) is stopped", rc == 0 and "cancel sent to" in out
   and got == -15)
ok("S-5: jobs: a record whose process is not the one it started reads died", "20991231-000000-gradle-91  died" in job("jobs")[1])
# T-2: a job the version before an update started (its record has no start time, as the released version writes it)
# can be cancelled once its pid is shown to be that job: this checkout's lsk-job with its job word and project, this
# user's, started before the record was written and before the running lsk-server. Anything else refused as before
def server_folder(name):              # a Lanstoke server folder whose lsk-job only waits (the version before, elsewhere)
    d = Path(T) / name / "server"; (d / "lsk_job").mkdir(parents=True)
    (d / "lsk-server.py").write_text(""); (d / "lsk-job").write_text("import time\ntime.sleep(120)\n")
    return d
older, newer = server_folder("t2-older"), server_folder("t2-newer")
not_lsk = Path(T) / "t2-other"; not_lsk.mkdir(); (not_lsk / "lsk-job").write_text("import time\ntime.sleep(120)\n")
def old_job(*words, at=None, peer="lsktest", bash=False):
    """A process started as lsk-server starts lsk-job (python3 -I <lsk-job> <words>, LSK_PEER set); bash: one whose
    command line only looks like it (bash -c: $0 and its words)."""
    job_path = str(at or newer / "lsk-job")
    argv = ["/bin/bash", "-c", "sleep 120; :", job_path, *words] if bash else ["/usr/bin/python3", "-I", job_path, *words]
    return subprocess.Popen(argv, start_new_session=True, env={"PATH": "/usr/bin:/bin", "LSK_PEER": peer})
def old_rec(kind, p, cmd):
    d = {"id": f"20261218-000000-{kind}-{p.pid}", "peer": "lsktest", "who": "t", "cmd": cmd, "pid": p.pid,
         "start": time.time(), "status": "running"}
    (m.JOBS / f"{d['id']}.json").write_text(json.dumps(d))
    return d
gj = old_job("gradle", "OldProj", ":app:assembleDebug")
tj = old_job("test", "OldProj", "localavd", "env=X=1", at=older / "lsk-job")
other = old_job("gradle", "OtherProj", ":a")
stray = old_job("gradle", "OldProj", ":a", at=not_lsk / "lsk-job")          # a file named lsk-job, not in Lanstoke
mimic = old_job("gradle", "OldProj", ":a", bash=True)                       # bash, its command line shaped like lsk-job's
alien = old_job("gradle", "OldProj", ":a", peer="otherclient")              # another peer's lsk-job
time.sleep(0.3)
g_rec = old_rec("gradle", gj, ["gradle", "OldProj", ":app:assembleDebug"])
# the released test record: no AVD word, the default task added
t_rec = old_rec("test", tj, ["test", "OldProj", "env=X=1", "connectedDebugAndroidTest"])
o_rec = old_rec("gradle", other, ["gradle", "OldProj", ":a"])                    # its process runs another project
s_rec = old_rec("gradle", stray, ["gradle", "OldProj", ":a"])
b_rec = old_rec("gradle", mimic, ["gradle", "OldProj", ":a"])
a_rec = old_rec("gradle", alien, ["gradle", "OldProj", ":a"])
no_server = job("cancel", g_rec["id"])
srv = subprocess.Popen(["/bin/bash", "-c", "sleep 120; :", "lsk-server.py"], start_new_session=True)
(m.LSK / "server.pid").write_text(f"{srv.pid}\n")
time.sleep(0.3)
late = old_job("gradle", "LateProj", ":a"); time.sleep(0.2)
l_rec = old_rec("gradle", late, ["gradle", "LateProj", ":a"])                  # started after this lsk-server
refused = [job("cancel", r["id"]) for r in (o_rec, s_rec, b_rec, a_rec, l_rec)]
time.sleep(0.3)
ok("T-2: a released version's job record: refused as before with no lsk-server to date it by, for a process running "
   "another project, for a file named lsk-job outside a Lanstoke server folder, for bash with a command line shaped "
   "like lsk-job's, for another peer's lsk-job (LSK_PEER), for one started after this lsk-server; those left running",
   all(rc == 2 and "its record has no start time" in out for rc, out in [no_server, *refused])
   and all(p.poll() is None for p in (gj, other, stray, mimic, alien, late)))
got = [job("cancel", r["id"]) for r in (g_rec, t_rec)]
codes = []
for p in (gj, tj):
    try:
        codes.append(p.wait(timeout=10))
    except subprocess.TimeoutExpired:
        codes.append(None)
ok("T-2: a running gradle and test job of the released version (python3 -I lsk-job of a Lanstoke server folder, "
   "its LSK_PEER the record's peer): cancelled (its record stamped then), its process stopped",
   all(rc == 0 and "cancel sent to" in out for rc, out in got) and codes == [-15, -15]
   and m.stamped(json.loads((m.JOBS / f"{g_rec['id']}.json").read_text())))
for p in (other, stray, mimic, alien, late, srv):
    p.kill(); p.wait()
(m.LSK / "server.pid").unlink()
for r in (g_rec, t_rec, o_rec, s_rec, b_rec, a_rec, l_rec):
    (m.JOBS / f"{r['id']}.json").unlink()

# S-5: the reaper and emu_stop: an AVD state whose pid is not its emulator any more is cleaned up, never signalled
aside = m.HOME / "emus.aside"; aside.mkdir()
for f in m.EMUS.glob("*.json"):
    f.rename(aside / f.name)
sp = sleeper(); st = m.proc_stamp(sp.pid)
def emurec(avd, **over):
    m.emu_save(avd, {"avd": avd, "peer": "lsktest", **st, "port": 5570, "serial": "emulator-5570", "started": 0,
                     "last_used": 0, **over})
m.CONF["LSK_EMU_IDLE_MIN"] = "1"
emurec("reapme", ticks=st["ticks"] + 1); m.reap(); time.sleep(0.2)
ok("S-5: the reaper: an idle AVD whose pid is another process's now: cleaned up, that process left running",
   sp.poll() is None and not (m.EMUS / "reapme.json").exists())
emurec("reapme", boot_id=OTHER_BOOT, started=time.time()); m.reap(); time.sleep(0.2)
r = m.last_stop("reapme") or {}
ok("S-5: the reaper: an AVD state from before this host last started: cleaned up, said so, nothing signalled",
   sp.poll() is None and not (m.EMUS / "reapme.json").exists() and "the host started again since" in r.get("why", ""))
real_es, reaped = m.emu_stop, []
m.emu_stop = lambda avd, **k: reaped.append((avd, k.get("wait_s"))) or True
emurec("reapchg", change="uninstall"); emurec("reapidle")
try:
    m.reap()
finally:
    m.emu_stop = real_es
    for n in ("reapchg", "reapidle"):
        (m.EMUS / f"{n}.json").unlink(missing_ok=True)
ok("M-6: the reaper gives an idle uninstall boot (its job gone) the uninstall's 120 s to quit, another AVD 20",
   sorted(reaped) == [("reapchg", 120), ("reapidle", 20)])
emurec("stopx", ticks=st["ticks"] + 1)
ok("S-5: emu_stop: an AVD state whose pid is another process's now: not running, nothing signalled",
   m.emu_stop("stopx", wait_s=1) is False and sp.poll() is None)
emurec("stopx", boot_id=OTHER_BOOT)
ok("S-5: emu_stop: an AVD state from an earlier boot: not running, nothing signalled",
   m.emu_stop("stopx", wait_s=1) is False and sp.poll() is None)
m.emu_save("oldrec", {"avd": "oldrec", "peer": "lsktest", "pid": sp.pid, "port": 5570, "serial": "emulator-5570",
                      "started": time.time(), "last_used": 0})
r = m.emu_stop("oldrec", wait_s=1); time.sleep(0.2)
ok("S-5: emu_stop: a state from before start times were kept, its pid not that AVD's emulator: gone, nothing signalled",
   r is False and sp.poll() is None and not (m.EMUS / "oldrec.json").exists())
code = "import time; time.sleep(120)"
OE = f"oldemu{RUN}"
old_emu = subprocess.Popen(["qemu-system-x86_64", "-c", code, "-avd", OE], executable=sys.executable,
                           start_new_session=True)
time.sleep(0.3)
m.emu_save(OE, {"avd": OE, "peer": "lsktest", "pid": old_emu.pid, "port": 5570, "serial": "emulator-5570",
                      "started": 0, "last_used": 0})
r = m.emu_stop(OE, wait_s=1); time.sleep(0.2)
ok("S-5: emu_stop: an older state whose emulator started after it was written: gone, that process left running",
   r is False and old_emu.poll() is None and not (m.EMUS / f"{OE}.json").exists())
m.emu_save(OE, {"avd": OE, "peer": "lsktest", "pid": old_emu.pid, "port": 5570, "serial": "emulator-5570",
                      "started": time.time(), "last_used": 0})
d = m.emu_state(OE) or {}
ok("S-5: an older state whose pid runs that AVD's emulator (-avd), started before it was written: stamped from /proc",
   d.get("ticks") == m.proc_stamp(old_emu.pid)["ticks"] and d.get("boot_id") == m.boot_id()
   and m.read_record(m.EMUS / f"{OE}.json").get("ticks") == d.get("ticks"))
prev = m.last_stop(OE)
real_signal = m.signal_recorded
m.signal_recorded = lambda rec, sig, group=False: (0, "a refusal made by this test")
try:
    m.emu_stop(OE, wait_s=1); r = "stopped"
except m.Refuse as e:
    r = str(e)
m.signal_recorded = real_signal
kept = m.read_record(m.EMUS / f"{OE}.json") or {}
ok("S-5: emu_stop: an emulator that could not be killed keeps its state, the stop is refused and says why, logged once",
   f"avd {OE} was not stopped: " in r and "(a refusal made by this test)" in r and old_emu.poll() is None
   and kept.get("not_stopped") == "a refusal made by this test" and m.last_stop(OE) == prev
   and errors.read_text().count(f"avd {OE} (emulator-5570, lsktest): not stopped after 1s, its state kept") == 1)
ok("S-5: emu_stop: the stamped one is then killed", m.emu_stop(OE, wait_s=1) == "killed" and old_emu.wait(timeout=10) == -9)
emurec("killme", started=time.time())
ok("S-5: emu_stop: the state's own process (this boot, its start time): killed", m.emu_stop("killme", wait_s=1) == "killed"
   and sp.wait(timeout=10) == -9)
for f in aside.glob("*.json"):
    f.rename(m.EMUS / f.name)
aside.rmdir()
# a group: each member is checked by itself; one that started before its leader is not the leader's
lead = subprocess.Popen(["sh", "-c", "sleep 120 & sleep 120 & wait"], start_new_session=True)
time.sleep(0.3)
n, why = m.signal_recorded(m.proc_stamp(lead.pid), 15, group=True)
ok("S-5: a group: the leader and each process it started, each through its own pidfd", n == 3 and lead.wait(timeout=10) != 0)
n, why = m.signal_recorded({"pid": os.getpid(), "boot_id": m.boot_id(), "ticks": 0}, 0)
ok("S-5: a stamp that does not match is never signalled, and says why", n == 0 and why == "its pid is another process's now")

# S-6: a process is Lanstoke's only in a PID namespace Lanstoke recorded (a box's, an AVD's of its own network), or one
# made inside it: there it is never local use, whatever it is called. Any other namespace (Flatpak, a container) is the
# SERVER user's own use
if subprocess.run(["unshare", "-Urpf", "--kill-child", "true"], capture_output=True).returncode != 0:
    print("SKIP S-6: unshare -Urpf (a user and PID namespace) is not allowed here: the namespace rule is not tested")
else:
    def in_ns(*argv0_and_args, nested=False):
        """unshare (twice when nested) around a process named argv0: (the unshare, that process's pid)."""
        u = subprocess.Popen(["unshare", "-Urpf", "--kill-child", "--",
                              *(["unshare", "-Urpf", "--kill-child", "--"] if nested else []), sys.executable, "-I", "-c",
                              "import os, sys, time; os.execv(sys.executable, sys.argv[1:])", *argv0_and_args],
                             start_new_session=True, cwd=T)
        for _ in range(50):
            todo = [u.pid]
            while todo:
                p = todo.pop(0)
                if p != u.pid and b"sleep(120)" in open(f"/proc/{p}/cmdline", "rb").read():
                    return u, str(p)
                todo += m.child_pids(p)
            time.sleep(0.1)
        return u, ""
    code = "import time; time.sleep(120)"
    nsa, nesta, hosta = (f"{n}{RUN}" for n in ("nsavd", "nestavd", "hostavd"))
    u1, nsq = in_ns("qemu-system-x86_64", "-c", code, "-avd", nsa)
    u2, nsg = in_ns("java", "-c", code, "-Dorg.gradle.appname=gradlew")
    u3, nest = in_ns("qemu-system-x86_64", "-c", code, "-avd", nesta, nested=True)
    host = subprocess.Popen(["qemu-system-x86_64", "-c", code, "-avd", hosta], executable=sys.executable,
                            start_new_session=True)
    time.sleep(0.3)
    m.CONF["LSK_HOLD"] = f"{T}/fakehold"
    (m.SDK / "platform-tools" / "pgrep.pids").write_text(f"{nsg}\n")
    open(f"{T}/busy-gradle", "w").write(f"gradle|unknown||/home/u/P|gradle chain pid {nsg} in /home/u/P\n")
    open(f"{T}/busy-avd_{nsa}", "w").write(f"avd:{nsa}|unknown||?|emulator qemu pid {nsq} on emulator-5590\n")
    ok("S-6: a process in a PID namespace no record names (a Flatpak, a container) is this host's own use",
       bool(nsq and nsg and nest) and not m.lanstoke_pidns(nsq) and not m.lanstoke_pidns(nsg)
       and m.avd_emulator_pid(nsa) == nsq and f"emulator qemu pid {nsq}" in m.local_use(f"avd:{nsa}")
       and f"gradle chain pid {nsg} in /home/u/P" in m.local_use("gradle") and f"pid {nsg} in {T}" in m.local_gradle_chain())
    ok("S-6: a namespace is recorded for a box or an AVD: its first process, this boot, its start time, its inode",
       m.record_pidns("box-s6test", u2.pid, wait_s=2) and m.record_pidns("avd-s6test", u1.pid, wait_s=2)
       and m.record_pidns("box-s6nest", u3.pid, wait_s=2)
       and (lambda d: (d["ns_dev"], d["ns"]))(m.read_record(m.PIDNS / "box-s6test.json")) == m.pidns_key(nsg)
       != m.pidns_key(os.getpid()))
    ok("S-6: a process in a namespace recorded for a box is Lanstoke's, one on this host is not",
       m.lanstoke_pidns(nsq) and m.lanstoke_pidns(nsg) and not m.lanstoke_pidns(host.pid) and not m.lanstoke_pidns(os.getpid()))
    ok("S-6: an emulator-named process in a recorded namespace is never an emulator outside Lanstoke, one on this host is",
       m.avd_emulator_pid(nsa) == "" and m.avd_emulator_pid(hosta) == str(host.pid))
    ok("S-6: hold names a Gradle-like process in a recorded namespace (its dir not a workspace): not local use; pgrep's either",
       m.local_use("gradle") == "" and m.local_gradle_chain() == "")
    ok("S-6: hold names an emulator-like process in a recorded namespace: not local use", m.local_use(f"avd:{nsa}") == "")
    open(f"{T}/busy-avd_{hosta}", "w").write(f"avd:{hosta}|unknown||?|emulator qemu pid {nsq} on emulator-5590\n")
    ok("S-6: behind it, an emulator of this host's own on that AVD still is", f"emulator pid {host.pid}" in m.local_use(f"avd:{hosta}"))
    ok("S-8: a CLIENT reads only the kind of local use, never its pid, session or project",
       m.local_user(f"avd:{hosta}") == "an emulator of this host's user")
    ok("S-6: a namespace made inside a recorded one is Lanstoke's too", m.lanstoke_pidns(nest) and m.avd_emulator_pid(nesta) == "")
    # a namespace made 70 processes below a recorded one's first process: the kernel's line of namespaces counts, not
    # the line of parents (a walk of those stopped after 64)
    chain = f"{T}/s6chain.sh"
    open(chain, "w").write('n=$1; if [ "$n" -gt 0 ]; then sh "$0" $((n - 1)); else exec unshare -Urpf --kill-child -- '
                           f'{sys.executable} -I -c "import time; time.sleep(120)" s6chain-bottom; fi\n')
    u4 = subprocess.Popen(["unshare", "-Urpf", "--kill-child", "--", "sh", chain, "70"], start_new_session=True)
    bottom = ""
    for _ in range(100):
        todo, depth = [(u4.pid, 0)], 0
        while todo and not bottom:
            p, dd = todo.pop()
            depth = max(depth, dd)
            try:
                if b"s6chain-bottom" in open(f"/proc/{p}/cmdline", "rb").read():
                    bottom = str(p)
            except OSError:
                pass
            todo += [(c, dd + 1) for c in m.child_pids(p)]
        if bottom:
            break
        time.sleep(0.1)
    ok("S-6: a namespace made 70 processes deep inside a recorded one is Lanstoke's (namespaces walked, not parents)",
       bool(bottom) and not m.lanstoke_pidns(bottom) and m.record_pidns("box-s6chain", u4.pid, wait_s=2)
       and m.lanstoke_pidns(bottom) and depth > 64)
    u4.kill(); u4.wait(timeout=10); (m.PIDNS / "box-s6chain.json").unlink(missing_ok=True)
    d = m.read_record(m.PIDNS / "box-s6test.json"); d["boot_id"] = OTHER_BOOT; m.write_record(m.PIDNS / "box-s6test.json", d)
    ok("S-6: a namespace recorded in an earlier boot does not count", not m.lanstoke_pidns(nsg) and m.lanstoke_pidns(nsq))
    for f in ("busy-gradle", f"busy-avd_{nsa}", f"busy-avd_{hosta}"):
        os.unlink(f"{T}/{f}")
    (m.SDK / "platform-tools" / "pgrep.pids").unlink()
    for p in (u1, u2, u3, host):        # unshare --fork ignores TERM: KILL, and --kill-child ends what it started
        p.kill(); p.wait(timeout=10)
    time.sleep(0.3)
    ok("S-6: once its first process is gone, a recorded namespace no longer counts",
       not m.lanstoke_pidns(nsq) and not m.read_record(m.PIDNS / "avd-s6test.json") is None
       and not m.rec_alive(m.read_record(m.PIDNS / "avd-s6test.json")))
    for f in ("box-s6test", "avd-s6test", "box-s6nest"):
        (m.PIDNS / f"{f}.json").unlink()

# S-8: another CLIENT's jobs and locks: counted, never named; this host's user sees them all
sp = sleeper()
jobrec("20991231-000000-gradle-95", sp, peer="lsktest", cmd=["gradle", "P", "env=TOKEN=…", ":a"])
rc, out = job("jobs", peer="otherpeer")
ok("S-8: jobs: another CLIENT's running job only counted", rc == 0 and "other CLIENTs: 1 job running" in out
   and "gradle-95" not in out and "lsktest" not in out)
ok("S-8: log and cancel of another CLIENT's job: refused", "not your job" in job("log", "20991231-000000-gradle-95", peer="otherpeer")[1]
   and "not your job" in job("cancel", "20991231-000000-gradle-95", peer="otherpeer")[1] and sp.poll() is None)
ok("S-8: this host's user sees every job", "20991231-000000-gradle-95  running  lsktest" in job("jobs", peer="local")[1])
sp.terminate(); sp.wait()
(m.LOCKS / "gradle-9.owner").write_text("otherpeer ssh:10.0.0.9 20261219-100000-gradle-77 10:00:00\n")
ok("S-8: a lock's holder: another CLIENT, never its name, address or job", m.holder_text("gradle-9") == "another CLIENT")
(m.LOCKS / "gradle-9.owner").write_text("lsktest ssh:10.0.0.8 20261219-100000-gradle-78 10:00:00\n")
ok("S-8: a lock's holder: this CLIENT's own in full", m.holder_text("gradle-9").startswith("lsktest ssh:10.0.0.8 20261219"))
(m.LOCKS / "gradle-9.owner").write_text("_system - - 10:00:00\n")
import fcntl
held = open(m.LOCKS / "gradle-9.lock", "a+"); fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
rc, out = job("status", peer="otherpeer")
ok("S-8: a lock Lanstoke's reaper holds is Lanstoke's own: named so, not counted as another CLIENT's",
   m.holder_text("gradle-9") == "Lanstoke's reaper (since 10:00:00)" and rc == 0
   and "lock gradle-9: held by Lanstoke's reaper (since 10:00:00)" in out and "0 locks held" in out)
fcntl.flock(held, fcntl.LOCK_UN); held.close()
(m.LOCKS / "gradle-9.owner").unlink()
# S-8: a stop record keeps who stopped the AVD apart from why; quoted to another CLIENT, only that a run stopped and when
m.note_stop("s8stop", {"serial": "emulator-5566", "peer": "otherpeer", "started": 0},
            "the emulator exited without a stop from Lanstoke: ERROR | /home/otheruser/secret-path", by=None)
m.note_stop("s8mine", {"serial": "emulator-5568", "peer": "lsktest", "started": 0}, "avd stop", by="local")
try:
    m.adb_argv("emulator-5566", "shell", "id"); theirs = ""
except m.Refuse as e:
    theirs = str(e)
mine = m.stop_text(m.last_stop("s8mine"))
ok("S-8: a stop of another CLIENT's run, quoted by serial: that it stopped and when, never its AVD, CLIENT or errors",
   "no AVD of Lanstoke runs as emulator-5566 (any more): its last run, another CLIENT's, stopped at " in theirs
   and "s8stop" not in theirs and "otherpeer" not in theirs and "secret-path" not in theirs)
ok("S-8: a stop of the caller's own run: who stopped it, from its own field, and why",
   mine.startswith("avd s8mine stopped at ") and mine.endswith(f" by {m.HOST}'s user: avd stop")
   and m.last_stop("s8mine")["by"] == "local")
for n in ("s8stop", "s8mine"):
    (m.stops_dir() / f"{n}.json").unlink()
ok("S-8: a job record keeps an env word's name, never its value",
   m.record_words(["gradle", "P", "env=TOKEN=s3cr3t-value", ":a"]) == ["gradle", "P", "env=TOKEN=…", ":a"])

# M-8: owner labels. Two sessions of one CLIENT (m8one, m8two): jobs lists each its own; a cancel, an avd stop or a box
# stop of the other's is refused in one line (at most 240 bytes) that names its label and any-owner, which goes through;
# a request with no label, or an item with none, goes as before; another CLIENT never sees a label
import io, sqlite3
one, two, nolab = sleeper(), sleeper(), sleeper()
j1 = jobrec("20991231-000001-gradle-81", one, owner="m8one")
j2 = jobrec("20991231-000002-test-82", two, owner="m8two", cmd=["test", "P", "fakeavd"])
j3 = jobrec("20991231-000003-gradle-83", nolab)
for i in range(12):                     # m8one's older jobs: jobs owner=<label> lists the newest 10 of them
    jobrec(f"20991230-0000{i:02d}-gradle-{700 + i}", one, owner="m8one", status="pass", end=time.time() - 3600,
           summary="exit=0")
m8recs = [f"20991231-00000{n}-{k}" for n, k in ((1, "gradle-81"), (2, "test-82"), (3, "gradle-83"))] \
    + [f"20991230-0000{i:02d}-gradle-{700 + i}" for i in range(12)]
rc, out = job("jobs", "owner=m8one")
rows = out.splitlines()
ok("M-8: jobs owner=<label>: that label's jobs only, the newest 10 (M-1's cap), each with its label after its words",
   rc == 0 and len(rows) == 10 and all(" gradle P :a owner=m8one  " in r for r in rows) and rows[-1].startswith(j1["id"])
   and "m8two" not in out and "gradle-83" not in out and "other CLIENTs" not in out)
rc, out = job("jobs", "running")
ok("M-8: jobs running: only the jobs that run; a job with no label shows none",
   rc == 0 and f"{j1['id']}  running  lsktest    gradle P :a owner=m8one  " in out and " test P fakeavd owner=m8two  " in out
   and f"{j3['id']}  running  lsktest    gradle P :a  " in out and "gradle-700" not in out)
rc, out = job("jobs", "owner=m8two", "running")
ok("M-8: jobs running owner=<label>: both, in any order", rc == 0 and out.strip().startswith(j2["id"]) and len(out.splitlines()) == 1)
rc, out = job("jobs", "owner=bad!")
rc2, out2 = job("jobs", "owner=m8one", "owner=m8two")
ok("M-8: jobs refuses a word it does not know, and a second label", rc == 2 and rc2 == 2
   and "REFUSE bad word for jobs: owner=bad! (jobs [running] [owner=<label>] [kind=<kind>[,<kind>...]])" in out
   and "bad word for jobs: owner=m8two" in out2)
# M-13: kind= chooses before the newest are cut: a failed test of m8crowd, then 10 screenshots of the same session,
# which alone fill jobs owner=m8crowd; results sync's kind= still finds the test. An unknown kind, a second kind=: refused
crowd = [jobrec("20991229-000000-test-90", one, owner="m8crowd", status="fail", end=time.time() - 60,
                cmd=["test", "P", "fakeavd"], summary="exit=1 9s tests=4 failed=1")]
crowd += [jobrec(f"20991229-0001{i:02d}-screenshot-{91 + i}", one, owner="m8crowd", status="pass", end=time.time(),
                 cmd=["device", "fakeavd", "screenshot"], summary="exit=0") for i in range(10)]
rc, out = job("jobs", "owner=m8crowd")
rc2, out2 = job("jobs", "owner=m8crowd", "kind=gradle,test,instrument,orchestrate")
rc3, out3 = job("jobs", "kind=bogus,test")
rc4, out4 = job("jobs", "kind=test", "kind=gradle")
rc5, out5 = job("jobs", "kind=orchestrate", "owner=m8crowd")
# under kind= each row ends in its job's project, whole, where its words cut it (a 45-character project, a 32-character
# label); - for a job of no project; never without kind=
lp, l32 = "LongProjectName-forTheRowCut-0123456789-Alpha", "y" * 32
crowd += [jobrec("20991229-000200-gradle-89", one, owner=l32, status="pass", end=time.time(), cmd=["gradle", lp, ":a"],
                 summary="exit=0 3s")]
rc6, out6 = job("jobs", f"owner={l32}", "kind=gradle,screenshot")
rc7, out7 = job("jobs", f"owner={l32}")
rc8, out8 = job("jobs", "owner=m8crowd", "kind=screenshot")
for d in crowd:
    (m.JOBS / f"{d['id']}.json").unlink()
ok("M-13: jobs kind=: chosen before the newest 10 are cut (a test behind 10 screenshots of its session); none of a kind: "
   "said so; an unknown kind or a second kind= refused; each row ends in its project=, whole (- for none)",
   rc == 0 and len(out.splitlines()) == 10 and "test-90" not in out and rc2 == 0
   and out2.strip() == "20991229-000000-test-90  fail     lsktest    test P fakeavd owner=m8crowd  exit=1 9s tests=4 failed=1  project=P"
   and rc6 == 0 and out6.strip() == f"20991229-000200-gradle-89  pass     lsktest    gradle {lp[:34]} owner={l32}  exit=0 3s  project={lp}"
   and rc7 == 0 and "project=" not in out7 and rc8 == 0 and len(out8.splitlines()) == 10
   and all(x.endswith("  exit=0  project=-") for x in out8.splitlines())
   and rc3 == 2 and "REFUSE jobs: no job kind bogus (kinds: gradle test avd-start " in out3
   and rc4 == 2 and "REFUSE bad word for jobs: kind=gradle (" in out4
   and rc5 == 0 and out5.strip() == "no jobs of owner=m8crowd of kind=orchestrate")
theirs = [job(*w, peer="otherpeer")[1] for w in (("jobs",), ("jobs", "running"), ("jobs", "owner=m8one"), ("state",))]
ok("M-8: another CLIENT sees no label: jobs, jobs running, jobs owner=<label> (none of its own), state",
   not any("m8one" in t or "m8two" in t or " owner=" in t for t in theirs[:2] + theirs[3:])
   and "other CLIENTs: " in theirs[0] and theirs[2].strip() == "no jobs of owner=m8one")
rc, out = job("cancel", "owner=bad!", j1["id"])
ok("M-8: a label that is no label: refused, nothing done", rc == 2 and "REFUSE bad label: owner=bad! (owner=<label>: 1 to 32 of"
   in out and one.poll() is None)
# the box: refused while another label's build runs in it, or ran within BOX_OTHER_S; dispatch asks only while it runs
m.OWNER = "m8one"
r1 = m.box_other_owner()
m.OWNER = ""
r0 = m.box_other_owner()
real_alive, real_stop, real_slots, said, said_text = m.box_alive, m.box_stop, m.gradle_slots, io.BytesIO(), b""
stops = iter([False, True])             # the first any-owner stop finds no box (False), the second stops it
m.box_alive, m.box_stop = (lambda: True), (lambda: next(stops))
wrapper = io.TextIOWrapper(said)
real_out, sys.stdout = sys.stdout, wrapper
r2 = rc3 = rc4 = None
waitp, queuep = sleeper(), sleeper()
j4 = jobrec("20991231-000006-gradle-84", waitp, owner="m8two")      # waits for a Gradle slot (none of its own)
j5 = jobrec("20991231-000007-gradle-85", queuep, owner="m8two")     # holds one, waits for local use (queue phase)
m8recs += [j4["id"], j5["id"]]
j2_before = (m.JOBS / f"{j2['id']}.json").read_bytes()
try:
    try:
        m.main(m.take_owner(["box", "owner=m8one", "stop"]))
    except m.Refuse as e:
        r2 = str(e)
    m.gradle_slots = lambda: ["m8slot1", "m8slot2"]                # j2 runs its build in a slot; j5 holds the other
    for s_, j_ in (("m8slot1", j2), ("m8slot2", j5)):
        (m.LOCKS / f"{s_}.owner").write_text(f"lsktest t {j_['id']} 00:00:00 owner=m8two\n")
    for j_, ph in ((j2, "build"), (j5, "queue")):
        m.write_record(m.progress_path(j_["id"]), {"id": j_["id"], "boot_id": m.boot_id(), "phase": ph})
    rc4 = m.main(m.take_owner(["box", "owner=m8one", "stop", "any-owner"]))
    none_marked = not any(m.stop_note_path(j["id"]).exists() for j in (j1, j2, j3, j4, j5))
    rc3 = m.main(m.take_owner(["box", "owner=m8one", "stop", "any-owner"]))
    sys.stdout.flush()
    said_text = said.getvalue()
finally:
    sys.stdout, m.OWNER = real_out, ""
    wrapper.detach()
    m.box_alive, m.box_stop, m.gradle_slots = real_alive, real_stop, real_slots
    for s_ in ("m8slot1", "m8slot2"):
        (m.LOCKS / f"{s_}.owner").unlink(missing_ok=True)
    for j_ in (j2, j5):
        m.progress_path(j_["id"]).unlink(missing_ok=True)
    for p_ in (waitp, queuep):
        p_.terminate(); p_.wait()
    for j_ in (j4, j5):
        (m.JOBS / f"{j_['id']}.json").unlink(missing_ok=True)
ok("M-8: box stop while another label's build runs in it: refused, naming the label, its job and any-owner; any-owner stops "
   "it, and the note beside the build's record says who (the build of the caller's own label and the one with none: "
   "no note); the build's record is left as its job wrote it",
   isinstance(r1, m.Refuse) and str(r1).startswith(f"your box was used by owner=m8two of this CLIENT (job {j2['id']} running, "
   "started ") and str(r1).endswith(" ago); to stop it anyway: box stop any-owner") and r0 is None
   and r2 is not None and r2.startswith(f"your box was used by owner=m8two of this CLIENT (job {j2['id']} running, ")
   and rc3 == 0 and b"box stopped" in said_text
   and m.stop_note({"id": j2["id"]}) == "box stop by owner=m8one (any-owner)"
   and (m.JOBS / f"{j2['id']}.json").read_bytes() == j2_before
   and not any(m.stop_note_path(j["id"]).exists() for j in (j1, j3)))
ok("M-8: box stop any-owner leaves a note only beside the builds it ends: not a build of another label that waits for a "
   "Gradle slot, nor one that holds a slot while it waits for local use; a box that was not running: no note at all",
   rc4 == 0 and b"box was not running" in said_text and none_marked
   and not any(m.stop_note_path(j["id"]).exists() for j in (j4, j5)))
# a running job is never cut off by newer records: 301 of another CLIENT's screenshots after m8two's test (its record
# written an hour ago) leave box stop refused, and jobs and state list it
many = [f"20991231-1{i:05d}-screenshot-{9000 + i}" for i in range(m.RECORDS_WINDOW + 1)]
for jid in many:
    m.write_record(m.JOBS / f"{jid}.json", {"id": jid, "peer": "otherpeer", "who": "o", "cmd": ["device", "x", "screenshot"],
                                           "pid": 1, "start": time.time() - 9, "end": time.time() - 8, "status": "pass",
                                           "summary": "exit=0"})
os.utime(m.JOBS / f"{j2['id']}.json", (time.time() - 3600,) * 2)
m.OWNER = "m8one"
r6 = m.box_other_owner()
m.OWNER = ""
rc, out = job("jobs", "running", "owner=m8two")
rc2, out2 = job("state")
for jid in many:
    (m.JOBS / f"{jid}.json").unlink(missing_ok=True)
ok("M-8: a running job past the newest 300 records (another CLIENT's): box stop still refused; jobs running "
   "owner=<label> and state list it", isinstance(r6, m.Refuse) and f"(job {j2['id']} running, started " in str(r6)
   and rc == 0 and out.strip().startswith(f"{j2['id']}  running ") and rc2 == 0 and f"job {j2['id']} running" in out2)
m.write_record(m.JOBS / f"{j2['id']}.json", {**j2, "status": "pass", "end": time.time() - 60})
m.write_record(m.JOBS / f"{j1['id']}.json", {**j1, "status": "pass", "end": time.time() - m.BOX_OTHER_S - 5})
m.OWNER = "m8one"
r4 = m.box_other_owner()
m.write_record(m.JOBS / f"{j2['id']}.json", {**j2, "status": "pass", "end": time.time() - m.BOX_OTHER_S - 5})
r5 = m.box_other_owner()
m.OWNER = ""
ok("M-8: box stop within 5 min of another label's build: refused, naming when it ended; after that: as before",
   isinstance(r4, m.Refuse) and f"(its job {j2['id']} ended 1m" in str(r4) and r5 is None)
m.write_record(m.JOBS / f"{j1['id']}.json", j1); m.write_record(m.JOBS / f"{j2['id']}.json", j2)
# cancel: another label's job refused; any-owner, no label of the caller's, or none on the job: as before
rc, out = job("cancel", "owner=m8two", j1["id"])
line = out.strip()
ok("M-8: cancel of another label's job: refused in one line of at most 240 bytes, naming the label and any-owner",
   rc == 2 and "\n" not in line and len(line.encode()) <= 240 and one.poll() is None
   and line.startswith(f"REFUSE job {j1['id']} was started by owner=m8one of this CLIENT (running ")
   and line.endswith(f"); to cancel it anyway: cancel {j1['id']} any-owner"))
got = [job("cancel", "owner=m8two", j1["id"], "any-owner"), job("cancel", j2["id"]), job("cancel", "owner=m8one", j3["id"])]
codes = []
for p in (one, two, nolab):
    try:
        codes.append(p.wait(timeout=10))
    except subprocess.TimeoutExpired:
        codes.append(None)
ok("M-8: cancel with any-owner; by a request with no label; of a job with none: as before",
   all(rc == 0 and "cancel sent to" in out for rc, out in got) and codes == [-15, -15, -15])
ok("M-8: ... the job cancelled with any-owner has the note beside its record; the one of no label: none",
   m.stop_note({"id": j1["id"]}) == "cancel by owner=m8two (any-owner)" and not m.stop_note_path(j3["id"]).exists())
# an any-owner cancel whose signal is not delivered (its pid is another process's now): refused, and no note
fp = sleeper()
j6 = jobrec("20991231-000008-gradle-86", fp, owner="m8one", ticks=m.proc_stamp(fp.pid)["ticks"] + 1)
m8recs.append(j6["id"])
rc, out = job("cancel", "owner=m8two", j6["id"], "any-owner")
ok("M-8: an any-owner cancel whose signal is not delivered: refused, the process left running, no note beside its record",
   rc == 2 and f"job {j6['id']} was not cancelled: its pid is another process's now" in out and fp.poll() is None
   and not m.stop_note_path(j6["id"]).exists())
fp.terminate(); fp.wait()
# the note never races with the job's own end (a note in the record did: the job's end could be overwritten by the
# stop's write of the record it had read): the record stays the job's alone, whichever comes first (the note before
# its end, during it, after it); jobs and state show the end with the note; the index row takes it, also once it came
# after the row (the reaper's pass)
real_jid, real_jrec, real_out_, real_cuts, real_logf, real_wsn = m.JOB_ID, m.JOB_REC, m.out, m.close_cuts, m.LOGF, m.write_stop_note
said_end, races, mid = [], [], []
m.out, m.close_cuts, m.LOGF = (lambda data: said_end.append(bytes(data))), (lambda: None), None
try:
    for k, order in enumerate(("note first", "during its end", "note after")):
        rp = sleeper()
        rj = jobrec(f"20991231-00001{k}-gradle-{870 + k}", rp, owner="m8one")
        m8recs.append(rj["id"])
        m.JOB_ID, m.JOB_REC = rj["id"], dict(rj)
        recf = m.JOBS / f"{rj['id']}.json"
        if order == "note after":
            m.job_end("pass", "exit=0")
            m.sync()
        before = (recf.read_bytes(), recf.stat().st_mtime_ns)
        if order == "during its end":           # the job ends between the stop and its note
            m.write_stop_note = lambda jid, text, f=recf: (m.job_end("pass", "exit=0"),
                                                           mid.append((f.read_bytes(), f.stat().st_mtime_ns)),
                                                           real_wsn(jid, text))
        m.OWNER = "m8two"
        m.note_any_owner([rj], "cancel")
        m.OWNER, m.write_stop_note = "", real_wsn
        if order == "during its end":
            before = mid[-1]
        untouched = (recf.read_bytes(), recf.stat().st_mtime_ns) == before
        if order == "note first":
            m.job_end("pass", "exit=0")
        rp.terminate(); rp.wait()
        m.sync()
        db = sqlite3.connect(m.DB)
        row = db.execute("SELECT status, summary, stopped_by FROM jobs WHERE id = ?", (rj["id"],)).fetchone(); db.close()
        rec_ = m.read_record(recf) or {}
        jl = [l for l in job("jobs")[1].splitlines() if l.startswith(rj["id"])]
        sl = [l for l in job("state", rj["id"])[1].splitlines() if l.startswith(f"job {rj['id']} ")]
        races.append((order, untouched, rec_.get("status"), rec_.get("summary"), row, jl, sl))
finally:
    m.JOB_ID, m.JOB_REC, m.out, m.close_cuts, m.LOGF, m.write_stop_note = real_jid, real_jrec, real_out_, real_cuts, real_logf, real_wsn
    m.OWNER = ""
note = "cancel by owner=m8two (any-owner)"
ok("M-8: an any-owner note and the job's own end, in any order: the record keeps its end (pass, its summary), the note "
   "never writes it; jobs and state show the end with the note, never died; the index row has the note",
   len(races) == 3 and all(u and st_ == "pass" and sm == "exit=0" and row == ("pass", "exit=0", note)
                           and len(jl) == 1 and jl[0].endswith(f"owner=m8one  {note}; exit=0") and " died " not in jl[0]
                           and len(sl) == 1 and f"owner=m8one; {note}; exit=0" in sl[0] and "died" not in sl[0]
                           for _, u, st_, sm, row, jl, sl in races)
   and sum(b"RESULT " in x for x in said_end) == 3)
print("     " + repr(races)) if not all(r[1] and r[2] == "pass" for r in races) else None
# the reaper removes a note with its record (14 days), and a note whose record is gone once it is an hour old
oldj, orph, fresh = "20991201-000000-gradle-880", "20991201-000001-gradle-881", "20991201-000002-gradle-882"
m.write_record(m.JOBS / f"{oldj}.json", {"id": oldj, "peer": "lsktest", "status": "aborted", "summary": "cancelled"})
for j_ in (oldj, orph, fresh):
    m.write_stop_note(j_, note)
    m.path_of(j_).write_text(f"job {j_} phase=build t=1s\n")
os.utime(m.path_of(orph), (time.time() - 7200,) * 2)
for f_, age in ((m.JOBS / f"{oldj}.json", 15 * 86400), (m.stop_note_path(oldj), 15 * 86400), (m.stop_note_path(orph), 7200)):
    os.utime(f_, (time.time() - age,) * 2)
m.prune_records()
ok("M-8: the reaper removes a note beside a record with the record, and one whose record is gone after an hour",
   not (m.JOBS / f"{oldj}.json").exists() and not m.stop_note_path(oldj).exists() and not m.stop_note_path(orph).exists()
   and m.stop_note_path(fresh).exists())
ok("M-3: ... and a job's change lines likewise", not m.path_of(oldj).exists() and not m.path_of(orph).exists()
   and m.path_of(fresh).exists())
m.stop_note_path(fresh).unlink(missing_ok=True)
m.path_of(fresh).unlink(missing_ok=True)
# M-3: a job's change lines (changes.news): at most 18 for its whole life, and its RESULT. Always said, their room kept:
# its first 3 failed tests (the runs before this one too: failed_all; later ones as the count on its next tests line),
# its first phase=test, its first stall, late; the rest within their kinds' budgets while room is left: in a job with
# tests, tasks and tests in fifths, 3 AVD stages, 4 phases (test entered again among them); a stall's last= printable,
# cut by bytes. A build of 2,000 tasks that installs an SDK: its room for 3 failures kept from its start (a Gradle run
# counts its unit tests late): 4 phases, 9 tenths, its 3 failures, a stall and late, 18. Its RESULT line from a summary
# of several lines and control characters: the first, printable, within 300 bytes
import re
ch, st_ = sys.modules["lsk_job.changes"], sys.modules["lsk_job.settings"]
def budget_run(bj, kind, steps, hist=None, avd=None):
    """The change lines of a job of kind whose snapshots steps gives, one by one ((field, value) pairs), in order."""
    brec = {"id": bj, "mono_start": 0.0, "start": time.time(), "cmd": [kind, "p", "m3budget"], "peer": "lsktest",
            **({"avd": avd} if avd else {})}
    ch.TOLD.clear(); ch.SEEN.update(id=bj, tasks=0, head=b"")
    said, mono = [], [0.0]
    for kw in steps:
        mono[0] += 1.0
        if "tasks" in kw:
            ch.SEEN["tasks"] = kw.pop("tasks")
        if "stage" in kw:
            (st_.EMUS / f"{avd}.json").write_text(json.dumps({"stage": {"name": kw.pop("stage"), "since": time.time()}}))
        d = {"id": bj, "mono": mono[0], "phase": "build", "kind": kind, "watched": True, "phase_mono": 0.0, "phases": {}}
        d.update(kw)
        said += ch.news(d, brec)
        if hist and mono[0] == 1.0:          # its first snapshot read its runs before: a run like it, as given
            ch.TOLD["hist"] = hist
    (st_.EMUS / f"{avd}.json").unlink(missing_ok=True) if avd else None
    return said
bj = "20991201-000003-test-883"
steps = [{"phase": "queue"}, {}] + [{"tasks": 100 * k} for k in range(1, 11)] + [{"phase": "test"}]
steps += [{"phase": "test", "stage": n} for n in ("launched", "offline", "adb-device", "booting", "settling", "booted")]
steps += [{"phase": "test", "tests": {"done": d, "total": 50, "failed": 0}} for d in (10, 20, 30, 40, 50)]
steps += [{"phase": "test", "tests": {"done": 50, "total": 50, "failed": 2}}]
steps += [{"phase": "test", "tests": {"done": d, "total": 40, "failed": f, "failed_all": fa}}
          for d, f, fa in ((6, 0, 2), (12, 1, 3), (18, 1, 3), (24, 2, 4), (30, 3, 5))]
steps += [{"phase": p} for p in ("report", "x1", "test", "x2")]
steps += [{"phase": "x2", "quiets": 1, "state": "quiet", "last": "\x1b[31m" + "\u00e9" * 100, "moved_mono": 0.0},
          {"phase": "x2", "quiets": 2, "state": "quiet", "last": "again", "moved_mono": 0.0}]
said = budget_run(bj, "test", steps, hist=(20.0, 1000), avd="m3budgetavd")   # late past 30 s of its run
kinds = lambda pat, lines=None: [x for x in (said if lines is None else lines) if re.match(rf"job [^ ]+ {pat}", x)]
ph_, stall = kinds("phase="), kinds("stalled ")
c_ = (len(said) == 18 and len([x for x in ph_ if " phase=test " in x]) == 1
      and len([x for x in ph_ if " phase=test " not in x]) <= 4
      and [x.split()[2] for x in kinds("tasks=")] == ["tasks=200/~1000", "tasks=400/~1000", "tasks=600/~1000", "tasks=800/~1000"]
      and len(kinds("stage=")) <= 3 and 1 <= len(kinds("tests=")) <= 4
      and [x.split()[2] for x in kinds("failed=")] == ["failed=2", "failed=3", "failed=4"] and len(kinds("late ")) == 1
      and len(stall) >= 1 and "\x1b" not in stall[0] and len(stall[0].split(" last=", 1)[1].encode()) <= 80)
ok("M-3: a test job's change lines: 18 at most, its first 3 failed tests, its first phase=test, its first stall and "
   "late always; tasks and tests in fifths, 3 stages, 4 phases at most; last= printable within 80 bytes", c_)
print("     " + "\n     ".join(said)) if not c_ else None
# later failures: the count on the next tests line (an instrument run: no tasks)
said2 = budget_run("20991201-000004-instrument-884", "instrument",
                   [{"phase": "test", "tests": {"done": d, "total": 100, "failed": f}}
                    for d, f in ((10, 1), (20, 2), (30, 3), (40, 4), (50, 5), (60, 6))])
c2_ = ([x.split()[2] for x in kinds("failed=", said2)] == ["failed=1", "failed=2", "failed=3"]
       and [" ".join(x.split()[2:4]) for x in kinds("tests=", said2)] == ["tests=40/100 failed=4", "tests=60/100 failed=6"])
ok("M-3: a job's failed tests past its first 3: no line of their own, the count on its next tests line", c2_)
print("     " + "\n     ".join(said2)) if not c2_ else None
# a build of 2,000 tasks, an SDK installed in it, its unit tests failing (counted at its end): 4 phases (its report
# then left out), 9 tenths, its first 3 failures, a stall, late; no stall line it has no room for
q = lambda k: {"quiets": k, "state": "quiet", "last": "> Task :app:x", "moved_mono": 0.0}
said3 = budget_run("20991201-000005-gradle-885", "gradle",
                   [{"phase": "queue"}, {}, {"tasks": 200}, {"tasks": 400}, {"phase": "sdk-install"}, {}]
                   + [{"tasks": 200 * k} for k in range(3, 11)]
                   + [{"tests": {"done": d, "failed": f}} for d, f in ((40, 1), (41, 2), (42, 3), (43, 4))]
                   + [q(1), q(2), q(3), q(4), {"phase": "report"}], hist=(10.0, 2000))
c3_ = (len(said3) == 18 and len(kinds("tasks=", said3)) == 9 and len(kinds("phase=", said3)) == 4
       and [x.split()[2] for x in kinds("failed=", said3)] == ["failed=1", "failed=2", "failed=3"]
       and len(kinds("stalled ", said3)) == 1 and len(kinds("late ", said3)) == 1 and not kinds("phase=report", said3))
ok("M-3: a build of 2,000 tasks whose unit tests fail: 18 lines (4 phases, 9 tenths, its first 3 failures, a stall, "
   "late): room for 3 failures from its start", c3_)
print("     " + "\n     ".join(said3)) if not c3_ else None
# the finding: a Gradle unit-test job, 10 tenths, 3 stalls and late before its tests are counted: all 3 failures said
said4 = budget_run("20991201-000006-gradle-886", "gradle",
                   [{"phase": "queue"}, {}] + [{"tasks": 200 * k} for k in range(1, 11)] + [q(1), q(2), q(3)]
                   + [{"tests": {"done": d, "failed": f}} for d, f in ((40, 1), (41, 2), (42, 3))], hist=(10.0, 2000))
c4b_ = (len(said4) <= 18 and [x.split()[2] for x in kinds("failed=", said4)] == ["failed=1", "failed=2", "failed=3"]
        and len(kinds("late ", said4)) == 1 and len(kinds("stalled ", said4)) >= 1)
ok("M-3: a Gradle unit-test job with 10 tenths, stalls and late before its tests count: its 3 failures all said", c4b_)
print("     " + "\n     ".join(said4)) if not c4b_ else None
jio_ = sys.modules["lsk_job.jobio"]
jid_was = jio_.JOB_ID
jio_.JOB_ID = bj
ch.path_of(bj).unlink(missing_ok=True)
ch.RESULT_SAID["id"] = None
ch.on_end("fail", "exit=1 \x07" + "\u00e9" * 200 + "\nsecond line")
ch.on_end("aborted", "cancelled")                  # a second end of the same job: no second RESULT line
res_ = ch.path_of(bj).read_text()
jio_.JOB_ID = jid_was
ch.path_of(bj).unlink(missing_ok=True)
c4_ = (res_.startswith(f"RESULT {bj} fail exit=1 ") and res_.count("\n") == 1 and "second" not in res_
       and "\x07" not in res_ and len(res_.split(" fail ", 1)[1].encode()) <= 301)
ok("M-3: the RESULT line: one a job, its summary's first line, printable, within 300 bytes", c4_)
print("     " + res_) if not c4_ else None
ch.TOLD.clear()
# the AVD's refusal: one line within 240 bytes, also with a 32-character label; past that (a 64-character AVD name)
# the command is not repeated: 'add any-owner'
MP, LONG = f"Pixel_9_API_36_{RUN}", "a" * (64 - len(RUN)) + RUN      # this run's own AVD names
sl = sleeper()
for avd in (MP, LONG):
    (Path(os.environ["ANDROID_AVD_HOME"]) / f"{avd}.ini").write_text("path=/nonexistent\n")
    m.emu_save(avd, {"avd": avd, "peer": "lsktest", **m.proc_stamp(sl.pid), "port": 5590, "serial": "emulator-5590",
                     "started": time.time(), "last_used": time.time() - 130, "owner": "c" * 32,
                     "last_job": "20991231-000004-avd-start-1234567"})
lab = "c" * 32
mine_l, theirs_l = job("avd", "list")[1], job("avd", "list", peer="otherpeer")[1]
mine_s, theirs_s = job("state")[1], job("state", peer="otherpeer")[1]
ok("M-8: avd list and state show this CLIENT's AVD with its label, another CLIENT none",
   f"running emulator-5590 peer=lsktest gpu=swiftshader_indirect owner={lab}" in mine_l
   and f"avd {MP} running as emulator-5590 for lsktest owner={lab}: " in mine_s
   and "owner=" not in theirs_l and "owner=" not in theirs_s and lab not in theirs_l + theirs_s)
rc, short = job("avd", "owner=m8two", "stop", MP)
rc2, long_ = job("avd", "owner=m8two", "stop", LONG)
ok("M-8: avd stop of another label's AVD (a 32-character label): one line within 240 bytes, its label, idle time, last "
   "job and the whole command", rc == 2 and short.strip().startswith(f"REFUSE avd {MP} was started by owner="
   + "c" * 32 + " of this CLIENT (idle 2m1") and short.strip().endswith("s, last job 20991231-000004-avd-start-1234567); "
   f"to stop it anyway: avd stop {MP} any-owner") and "\n" not in short.strip()
   and len(short.strip().encode()) <= 240 and sl.poll() is None)
ok("M-8: ... a 64-character AVD name: still one line within 240 bytes ('add any-owner')", rc2 == 2
   and "\n" not in long_.strip() and len(long_.strip().encode()) <= 240 and long_.strip().endswith("; to stop it anyway: add any-owner"))
# a job of another label runs on the AVD (a test reuses one): its stop is refused, to the session that started the AVD
# too; any-owner stops it, and the note beside the job's record says who did (jobs, state)
tp = sleeper()
tj = jobrec(f"20991231-000005-test-{tp.pid}", tp, owner="m8one", cmd=["test", "P", ":app:connectedDebugAndroidTest"], avd=MP)
rc3, inuse = job("avd", f"owner={lab}", "stop", MP)
ok("M-8: avd stop while a job of another label runs on that AVD: refused, also to the session that started the AVD",
   rc3 == 2 and inuse.strip().startswith(f"REFUSE avd {MP} is in use by owner=m8one of this CLIENT (job {tj['id']} running, "
   "started ") and inuse.strip().endswith(f"); to stop it anyway: avd stop {MP} any-owner") and "\n" not in inuse.strip()
   and len(inuse.strip().encode()) <= 240 and sl.poll() is None and tp.poll() is None)
rc, out = job("avd", "owner=m8two", "stop", MP, "any-owner")
try:
    sl.wait(timeout=30)
except subprocess.TimeoutExpired:
    pass
r = m.last_stop(MP) or {}
m.OWNER = "m8two"
shown = m.stop_text(r) if r else ""
m.PEER = "otherpeer"
theirs_stop = m.stop_text(r) if r else ""
m.PEER, m.OWNER = "lsktest", ""
ok("M-8: avd stop ... any-owner stops it; its stop record names both labels (this CLIENT sees them, another none)",
   rc == 0 and f"stopped {MP}" in out and sl.poll() is not None and r.get("by_owner") == "m8two"
   and r.get("owner") == "c" * 32 and shown.startswith(f"avd {MP} (started by owner={'c' * 32}) stopped at ")
   and shown.endswith(" by CLIENT lsktest owner=m8two: avd stop any-owner") and "owner=" not in theirs_stop
   and "m8two" not in theirs_stop)
note = "avd stop by owner=m8two (any-owner)"
rows = [l for l in job("jobs")[1].splitlines() if l.startswith(tj["id"])]
st = [l for l in job("state", tj["id"])[1].splitlines() if l.startswith(f"job {tj['id']} ")]
theirs_jobs = job("jobs", peer="otherpeer")[1]
ok("M-8: ... the job it ended says who, in the note beside its record, jobs and state (this CLIENT only)",
   m.stop_note({"id": tj["id"]}) == note and len(rows) == 1
   and rows[0].endswith(f"owner=m8one  {note}") and len(st) == 1 and f": test P :app:connectedDebugAndroidTest owner=m8one; {note}; "
   in st[0] and "m8two" not in theirs_jobs)
same = m.stop_text({"avd": MP, "peer": "lsktest", "time": 0, "why": "avd stop", "by": "lsktest", "by_owner": "m8one",
                    "owner": "m8one"})
idle = m.stop_text({"avd": MP, "peer": "lsktest", "time": 0, "why": "idle for 30 min", "by": "_system", "owner": "m8one"})
ok("M-8: a stop record of an AVD the stopping session started names no starter; Lanstoke's own stop names it",
   "started by" not in same and same.endswith(" by CLIENT lsktest owner=m8one: avd stop")
   and idle.startswith(f"avd {MP} (started by owner=m8one) stopped at ") and idle.endswith(" by Lanstoke: idle for 30 min"))
for p_ in (sl, tp):
    if p_.poll() is None:
        p_.terminate(); p_.wait()
(m.JOBS / f"{tj['id']}.json").unlink(missing_ok=True); m.stop_note_path(tj["id"]).unlink(missing_ok=True)
# an owner refusal is at most 240 bytes by construction: at its widest (a 64-character AVD name, a 32-character label,
# the longest job kind's id with a 7-digit pid, a span of 9 characters) it still names the label and any-owner
wid, wspan, wavd = "20261210-120000-orchestrate-4194303", "99999h59m", "a" * 64
widest = [m.owner_refusal(f"job {wid} was started by", lab, f"running {wspan}", "cancel", f"cancel {wid}"),
          m.owner_refusal(f"avd {wavd} was started by", lab, f"idle {wspan}, last job {wid}", "stop", f"avd stop {wavd}"),
          m.owner_refusal(f"avd {wavd} is in use by", lab, f"job {wid} running, started {wspan} ago", "stop", f"avd stop {wavd}"),
          m.owner_refusal("your box was used by", lab, f"job {wid} running, started {wspan} ago", "stop", "box stop"),
          m.owner_refusal("your box was used by", lab, f"its job {wid} ended {wspan} ago", "stop", "box stop")]
past = m.owner_refusal(f"avd {wavd} is in use by", lab, "x" * 300, "stop", f"avd stop {wavd}")
ok("M-8: an owner refusal at its widest: at most 240 bytes, its label and any-owner in it; past anything lsk-job "
   "writes: cut to 240", all(len(f"REFUSE {e}".encode()) <= 240 and f"owner={lab} " in str(e) and str(e).endswith("any-owner")
                             for e in widest) and len(f"REFUSE {past}".encode()) == 240)
for avd in (MP, LONG):
    m.state_file(avd).unlink(missing_ok=True); (Path(os.environ["ANDROID_AVD_HOME"]) / f"{avd}.ini").unlink()
    (m.stops_dir() / f"{avd}.json").unlink(missing_ok=True)
# M-11: the idle stop, said before it comes. stops-in= of this CLIENT's AVD in state, avd list and status, counted down
# (another CLIENT sees none; none while a job boots it); avd keep: a use (one line), for= at most LSK_EMU_KEEP_MAX_MIN
# (more refused, naming it; 0 or no number: no for=), another label's AVD only with any-owner, another CLIENT's never,
# one a job boots not, one whose boot's job ended yes; the reaper's note of each AVD's stop (anew after a use, gone once
# the AVD stopped); a build of its CLIENT through the lead holds the stop (after-build), then the warning and a lead
# more, once an idle period (later builds hold it only while they run); the reaper still stops an AVD nobody kept with
# today's record, a kept one only after its hold; a job then says why and when
K = f"Keep_{RUN}"
(Path(os.environ["ANDROID_AVD_HOME"]) / f"{K}.ini").write_text("path=/nonexistent\n")
ks, k_started = sleeper(), time.time() - 3600                # one boot: its start the same in each state written
def keeprec(**over):
    m.emu_save(K, {"avd": K, "peer": "lsktest", **m.proc_stamp(ks.pid), "port": 5592, "serial": "emulator-5592",
                   "started": k_started, "last_used": time.time() - 50 * 60, "owner": "m11one", **over})
def first(out, start):
    return next((l for l in out.splitlines() if l.startswith(start)), "")
def kst(peer="lsktest"):
    return first(job("state", peer=peer)[1], f"avd {K} ")
keeprec()
s1, l1 = kst(), first(job("avd", "list")[1], f"{K}  ")
st1 = first(job("status")[1], f"emulator: {K} ")
keeprec(last_used=time.time() - 53 * 60 - 1)
s2 = kst()
ok("M-11: state, avd list and status say stops-in= of this CLIENT's AVD (LSK_EMU_IDLE_MIN 60, used 50 min ago: 10m), "
   "counted down (53 min: 7m); another CLIENT's state names none",
   s1.endswith(", used 50m0s ago, stops-in=10m") and s2.endswith(" ago, stops-in=7m")
   and l1.startswith(f"{K}  running emulator-5592 peer=lsktest gpu=swiftshader_indirect owner=m11one stops-in=10m  ")
   and " idle=50m stops-in=10m network=" in st1 and "stops-in" not in job("state", peer="otherpeer")[1])
print("     " + " | ".join((s1, s2, l1[:120], st1))) if "stops-in=10m" not in s1 + l1 + st1 else None
rc, kept = job("avd", "owner=m11one", "keep", K)
s3 = kst()
rc2, kept2 = job("avd", "owner=m11one", "keep", K, "for=30")
s4 = kst()
ok("M-11: avd keep: one line, its idle stop 60 min from now (state too); for=30: 90 min, state names the hold left",
   rc == 0 and kept == f"avd {K} kept, stops-in=60m\n" and s3.endswith(" ago, stops-in=60m")
   and rc2 == 0 and kept2 == f"avd {K} kept, stops-in=90m\n" and re.search(r" ago, stops-in=90m kept=(29m5[0-9]s|30m0s)$", s4)
   and len(kept.encode()) <= 120)
rc3, plain = job("avd", "owner=m11one", "keep", K)
ok("M-11: ... a later keep without for= leaves the hold", rc3 == 0 and plain == f"avd {K} kept, stops-in=90m\n")
over = job("avd", "owner=m11one", "keep", K, "for=121")
bad_ = [job("avd", "owner=m11one", "keep", K, *w) for w in (["for=0"], ["for=x"], ["for=5", "for=6"], ["any-owner", "any-owner"],
                                                           ["for="], ["now"], ["for=5", "any-owner", "x"])]
ok("M-11: avd keep for= beyond LSK_EMU_KEEP_MAX_MIN (120) refused, naming the limit; a bad word: its usage",
   over[0] == 2 and over[1].startswith("REFUSE avd keep for=121: at most for=120 on ")
   and over[1].rstrip().endswith(" (LSK_EMU_KEEP_MAX_MIN)") and over[1].count("\n") == 1
   and all(rc == 2 and out.startswith("REFUSE usage: avd keep <avd> [for=<min>] [any-owner]") for rc, out in bad_))
conf_was = Path(T, "local.conf").read_text()
Path(T, "local.conf").write_text(conf_was + "LSK_EMU_KEEP_MAX_MIN=0\n")
off, alone = job("avd", "owner=m11one", "keep", K, "for=5"), job("avd", "owner=m11one", "keep", K)
Path(T, "local.conf").write_text(conf_was + "LSK_EMU_KEEP_MAX_MIN=10\n")
ten, at10 = job("avd", "owner=m11one", "keep", K, "for=11"), job("avd", "owner=m11one", "keep", K, "for=10")
nonum = []
for v in ("off", "no", "-1", "1.5"):                      # no whole number of minutes: for= off, never the default
    Path(T, "local.conf").write_text(conf_was + f"LSK_EMU_KEEP_MAX_MIN={v}\n")
    nonum.append(job("avd", "owner=m11one", "keep", K, "for=5"))
Path(T, "local.conf").write_text(conf_was)
ok("M-11: LSK_EMU_KEEP_MAX_MIN=0: for= refused (keep alone still a use); =10: for=11 refused naming it, for=10 kept; "
   "off, no, -1, 1.5: for= off as 0",
   off[0] == 2 and off[1].startswith("REFUSE avd keep for= is off on ") and "(LSK_EMU_KEEP_MAX_MIN 0 or no number): avd keep "
   f"{K} alone keeps it 60 min from now" in off[1] and alone == (0, f"avd {K} kept, stops-in=90m\n")
   and ten[0] == 2 and "at most for=10 on " in ten[1] and at10 == (0, f"avd {K} kept, stops-in=70m\n")
   and all(rc == 2 and out.startswith("REFUSE avd keep for= is off on ") for rc, out in nonum))
keeprec(last_used=time.time() - 130, last_job="20991231-000006-avd-start-1234567")
two = job("avd", "owner=m11two", "keep", K, "for=30")
two_any = job("avd", "owner=m11two", "keep", K, "any-owner")
theirs = job("avd", "keep", K, peer="otherpeer")
booter = sleeper()                             # a job that boots it (M-6: its stage names that job's process)
keeprec(stage={"name": "booting", "since": time.time(), "refuse_at": None, "by": m.proc_stamp(booter.pid)})
booting = job("avd", "owner=m11one", "keep", K)
bl = first(job("avd", "list")[1], f"{K}  "); bs = first(job("status")[1], f"emulator: {K} ")
booter.terminate(); booter.wait()              # that job ended first: an orphan stage, no boot, kept (the stage left)
orphan = job("avd", "owner=m11one", "keep", K)
od = m.emu_state(K) or {}
ol = first(job("avd", "list")[1], f"{K}  ")
keeprec()
ok("M-11: avd keep of another label's AVD: refused in one line within 240 bytes, naming the label and the command with "
   "any-owner; any-owner keeps it; another CLIENT's: refused; a booting one: refused",
   two[0] == 2 and two[1].startswith(f"REFUSE avd {K} was started by owner=m11one of this CLIENT (idle 2m1")
   and two[1].rstrip().endswith(f", last job 20991231-000006-avd-start-1234567); to keep it anyway: avd keep {K} for=30 any-owner")
   and two[1].count("\n") == 1 and len(two[1].rstrip().encode()) <= 240 and two_any == (0, f"avd {K} kept, stops-in=60m\n")
   and theirs[0] == 2 and theirs[1].startswith(f"REFUSE avd {K} belongs to another CLIENT")
   and booting[0] == 2 and booting[1].startswith(f"REFUSE avd {K} is still booting: nothing to keep until it runs"))
ok("M-11: while a job boots it, avd list and status show no stops-in=; once that job ended (an orphan stage, M-6): kept "
   "(not 'still booting'), its stage left for a job to take over, stops-in= shown again",
   bl and "stops-in" not in bl and bs and "stops-in" not in bs and orphan == (0, f"avd {K} kept, stops-in=60m\n")
   and m.orphan_stage(od) is not None and " stops-in=60m " in ol)
print("     " + " | ".join((bl, bs, repr(orphan), ol))) if not (orphan[0] == 0 and bl) else None
# the reaper's note, with a short idle limit (1 min: said 30 s before)
idle_was, m.CONF["LSK_EMU_IDLE_MIN"] = m.CONF["LSK_EMU_IDLE_MIN"], "1"
note = m.EMUS / "warned" / f"{K}.json"
def reap_():                                   # a pass over this AVD alone (another one's stop would take its 20 s)
    names_was, m.lsk_avd_names = m.lsk_avd_names, lambda: [K]
    try:
        m.reap(); time.sleep(0.2)
    finally:
        m.lsk_avd_names = names_was
    return m.read_record(note) if note.exists() else None
limits = m.EMUS / "warned" / "_limits"
keeprec(last_used=time.time() - 40)
d40 = m.emu_state(K)
n1 = reap_(); n2 = reap_()
m.keep(K)                                      # a use: a new idle period, its stop 60 s from now
kept_d = m.emu_state(K)
n3 = reap_()
keeprec(last_used=time.time() - 45, owner=None)
unlabelled = reap_()
keeprec(started=k_started + 1, last_used=time.time())
n5 = reap_()
ok("M-11: the reaper's note (emus/warned/<avd>.json): its stop for the idle period it saw (LSK_EMU_IDLE_MIN=1: a lead "
   "of 30 s, its limits in _limits too), written once while nothing changed, anew after a use, of an AVD no label "
   "started too (no label: lsk-server warns no one), and of another boot (the old one's gone)",
   n1 is not None and n1 == n2 and n1["last_used"] == d40["last_used"] and n1["owner"] == "m11one"
   and n1["peer"] == "lsktest" and abs(n1["stop_at"] - (d40["last_used"] + 60)) < 0.01 and n1["held"] is None
   and n1["grace"] is None and n1["limit_s"] == 60 and n1["lead_s"] == 30
   and m.read_record(limits) == {"limit_s": 60, "lead_s": 30} and n3 and n3["last_used"] == kept_d["last_used"]
   and abs(n3["stop_at"] - (kept_d["last_used"] + 60)) < 0.01 and unlabelled and unlabelled["owner"] == ""
   and n5 and n5["started"] == k_started + 1 and ks.poll() is None)
print("     " + repr((n1, n2, n3, unlabelled, n5))) if not (n1 and n5) else None
# a build of its CLIENT through the warning's lead: held (state: stops-in=after-build, no warning noted), never
# stopped while it runs; once it ended, the warning's note (stop a lead from then) and the stop only after that lead
keeprec(last_used=time.time() - 61)            # due already: today it would go at the build's end, unwarned
Path(T, "local.conf").write_text(conf_was + "LSK_EMU_IDLE_MIN=1\n")      # the jobs below as this process (1 min)
with m.Lock("gradle", wait_s=0):               # this CLIENT's build: a Gradle slot held (every lsk-job sees it)
    hb = reap_()
    s_build, l_build = kst(), first(job("avd", "list")[1], f"{K}  ")
    q_build = first(job("queue")[1], "queue emus ")
    alive_build = m.emu_state(K) is not None and ks.poll() is None
t_end = time.time()
hg = reap_()                                   # the build ended: the warning now, its stop a lead later
s_grace = kst()
Path(T, "local.conf").write_text(conf_was)
alive_grace = m.emu_state(K) is not None and ks.poll() is None
hg2 = reap_()                                  # within the lead: still up, the same note
g_ = time.time() - 1                           # its lead over (as if 30 s passed)
m.write_record(note, {**m.read_record(note), "grace": g_, "stop_at": g_})
reap_()                                        # past the lead: stopped, its record naming the build's hold
try:
    ks.wait(timeout=30)
except subprocess.TimeoutExpired:
    pass
rg = m.last_stop(K) or {}
ok("M-11: a build of its CLIENT through the lead: held, stops-in=after-build (state, avd list, queue), no warning "
   "noted; once it ended: the warning's note (a lead from then) and the AVD still up; past that lead, stopped, its "
   "record naming the hold",
   hb and hb["held"] == "build" and s_build.endswith(" ago, stops-in=after-build") and " stops-in=after-build " in l_build
   and "stops-in=after-build" in q_build and alive_build
   and hg and hg["held"] is None and hg["grace"] and t_end + 29 <= hg["stop_at"] <= time.time() + 31
   and hg["stop_at"] == hg["grace"] and s_grace.endswith(" ago, stops-in=1m") and alive_grace and hg2 == hg
   and ks.poll() is not None and rg.get("why", "").startswith("idle for 1 min (LSK_EMU_IDLE_MIN; last used ")
   and rg.get("why", "").endswith(f"; a build of its CLIENT held it to {time.strftime('%H:%M:%S', time.localtime(g_ - 30))})"))
print("     " + " | ".join((s_build, l_build[:100], q_build, s_grace, repr(hg), rg.get("why", "")))) \
    if not (hb and s_build.endswith("after-build") and ks.poll() is not None) else None
ks = sleeper()
# builds every 9 min (the lead 10): one grace an idle period. The first build's end gives it; a build within it renews
# nothing; past it, a build running at a pass holds the stop, and the AVD stops at the first pass with none
keeprec(last_used=time.time() - 61)
Path(T, "local.conf").write_text(conf_was + "LSK_EMU_IDLE_MIN=1\n")
with m.Lock("gradle", wait_s=0):
    p1 = reap_()                               # the first build: held
p2 = reap_()                                   # it ended: the one grace
with m.Lock("gradle", wait_s=0):
    p3 = reap_()                               # the next build, within the grace: the same grace, no hold
g2 = time.time() - 1                           # the grace over (as if its lead passed)
m.write_record(note, {**m.read_record(note), "grace": g2, "stop_at": g2})
with m.Lock("gradle", wait_s=0):
    p4 = reap_()                               # a build running past it: held, never a new grace
    s_due = kst()
    alive_due = m.emu_state(K) is not None and ks.poll() is None
Path(T, "local.conf").write_text(conf_was)
reap_()                                        # the first pass with no build: stopped
try:
    ks.wait(timeout=30)
except subprocess.TimeoutExpired:
    pass
rp = m.last_stop(K) or {}
ok("M-11: builds every 9 min: one grace an idle period (the first build's end gives it, the next within it renews "
   "nothing); past it, a build running holds the stop (stops-in=after-build, no new grace), and the AVD stops at the "
   "first pass with none",
   p1 and p1["held"] == "build" and p2 and p2["held"] is None and p2["grace"] and p3 == p2
   and p4 and p4["held"] == "build" and p4["grace"] == g2 and s_due.endswith(" ago, stops-in=after-build") and alive_due
   and ks.poll() is not None and rp.get("why", "").endswith(")") and (
       f"; a build of its CLIENT held it to {time.strftime('%H:%M:%S', time.localtime(g2 - 30))}, a later one to "
       in rp.get("why", "")))
print("     " + " | ".join((repr(p2), repr(p3), repr(p4), s_due, rp.get("why", "")))) if not (p3 == p2 and p4) else None
ks = sleeper()
# the reaper: a kept AVD stays through its hold; then, and an AVD nobody kept, it stops it (a kept one's record says so)
keeprec(last_used=time.time() - 200, kept_until=time.time() + 20, kept_for=2)
reap_()
held = m.emu_state(K) is not None and ks.poll() is None
hms = lambda t: time.strftime("%H:%M:%S", time.localtime(t))                     # noqa: E731
keeprec(last_used=time.time() - 200, kept_until=time.time() - 61, kept_for=2)
dk = m.emu_state(K)
reap_()
try:
    ks.wait(timeout=30)
except subprocess.TimeoutExpired:
    pass
rk = m.last_stop(K) or {}
ok("M-11: the reaper: a kept AVD runs on through its hold; past it, stopped, its record naming the keep",
   held and ks.poll() is not None and rk.get("by") == "_system" and rk.get("why") == "idle for 1 min after avd keep for=2 "
   f"held it to {hms(dk['kept_until'])} (LSK_EMU_IDLE_MIN; last used {hms(dk['last_used'])})"
   and not note.exists())
ks = sleeper()
keeprec(last_used=time.time() - 61)
d0 = m.emu_state(K)
reap_()
try:
    ks.wait(timeout=30)
except subprocess.TimeoutExpired:
    pass
r0 = m.last_stop(K) or {}
gone = [job("avd", "owner=m11two", "keep", K), job("device", "owner=m11one", K, "tap", "1", "1")]
ok("M-11: the reaper still stops an AVD nobody kept, with today's record (L-19: a job then says why and when, and "
   "the label that started it)",
   ks.poll() is not None and r0.get("why") == f"idle for 1 min (LSK_EMU_IDLE_MIN; last used {hms(d0['last_used'])})"
   and r0.get("by") == "_system" and r0.get("owner") == "m11one"
   and all(rc == 2 and f"REFUSE avd {K} is not running (avd start {K}); avd {K} (started by owner=m11one) stopped at " in out
           and out.rstrip().endswith(f" by Lanstoke: idle for 1 min (LSK_EMU_IDLE_MIN; last used {hms(d0['last_used'])})")
           for rc, out in gone))
print("     " + " | ".join(out for _, out in gone)) if not all(rc == 2 for rc, _ in gone) else None
ks = sleeper()
keeprec(last_used=time.time())
stopped_ = job("avd", "owner=m11two", "stop", K, "any-owner")
try:
    ks.wait(timeout=30)
except subprocess.TimeoutExpired:
    pass
after = job("avd", "owner=m11one", "keep", K)
ok("M-11: ... an AVD another label stopped: a job then names who (its label)", stopped_[0] == 0 and after[0] == 2
   and after[1].rstrip().endswith(" by CLIENT lsktest owner=m11two: avd stop any-owner")
   and f"avd {K} (started by owner=m11one) stopped at " in after[1])
m.CONF["LSK_EMU_IDLE_MIN"] = idle_was
m.state_file(K).unlink(missing_ok=True); (Path(os.environ["ANDROID_AVD_HOME"]) / f"{K}.ini").unlink()
(m.stops_dir() / f"{K}.json").unlink(missing_ok=True); note.unlink(missing_ok=True)
# the box's stops-in=: its idle limit (as it started) from the end of its last command; none while a command runs
used_f, idle_f = m.net_file("used"), m.net_file("idle")
used_was = used_f.read_bytes() if used_f.exists() else None
idle_f.write_text("1800\n"); m.write_record(used_f, {"job": "j", "time": time.time() - 120})
m.note_end()
b1 = m.box_stops_in(); mid = m.read_record(used_f)
m.write_record(used_f, {**mid, "end": time.time() - 60})
b2 = m.box_stops_in()
m.write_record(used_f, {**mid, "time": time.time() + 1})
b3 = m.box_stops_in()
m.write_record(used_f, {"job": "j", "time": time.time() - 120})
b4 = m.box_stops_in()
ok("M-11: the box's stops-in=: its idle limit from the end of its last command (note_end keeps the use's other fields), "
   "counted down; none while a command runs or with no end known",
   b1 == "stops-in=30m" and mid.get("job") == "j" and b2 == "stops-in=29m" and b3 == "" and b4 == "")
idle_f.unlink(missing_ok=True)
used_f.write_bytes(used_was) if used_was is not None else used_f.unlink(missing_ok=True)
# a lock's owner file ends with the label: shown to this CLIENT; another CLIENT's QUEUED and busy lines say another CLIENT
m.OWNER = "m8one"
with m.Lock("m8lock"):
    owner_line = (m.LOCKS / "m8lock.owner").read_text()
    mine_txt = m.holder_text("m8lock")
    m.PEER = "otherpeer"
    try:
        theirs_txt = m.holder_text("m8lock")
        m.Lock("m8lock", wait_s=0).__enter__(); busy = ""
    except m.Refuse as e:
        busy = str(e)
    finally:
        m.PEER, m.OWNER = "lsktest", ""
ok("M-8: a lock's owner file ends with the label (this CLIENT sees it); another CLIENT's busy line names none",
   owner_line.startswith("lsktest ") and owner_line.endswith(" owner=m8one\n") and mine_txt.endswith(" owner=m8one")
   and theirs_txt == "another CLIENT" and busy.endswith("/m8lock held by another CLIENT") and "m8one" not in busy)
# the index keeps the label (the reaper's pass), per CLIENT as every query of it
m.sync()
db = sqlite3.connect(m.DB)
got = db.execute("SELECT owner FROM jobs WHERE id = ?", (j1["id"],)).fetchone(); db.close()
ok("M-8: the index keeps a job's label", got == ("m8one",))
for jid in m8recs:
    (m.JOBS / f"{jid}.json").unlink(missing_ok=True); m.stop_note_path(jid).unlink(missing_ok=True)
    m.progress_path(jid).unlink(missing_ok=True)

# S-9: records are written whole; a broken one is skipped, moved aside once it is not new, and logged once
m.write_record(m.JOBS / "20991231-000000-gradle-96.json", {"id": "20991231-000000-gradle-96", "peer": "lsktest", "status": "ok"})
ok("S-9: a record is written whole (tmp + rename), nothing left beside it",
   m.read_record(m.JOBS / "20991231-000000-gradle-96.json")["status"] == "ok" and not list(m.JOBS.glob(".*.tmp")))
half = m.JOBS / "20991231-000000-gradle-97.json"
half.write_text('{"id": "20991231-000000-gradle-97", "peer": "lsktest", "sta')
rc, out = job("jobs")
ok("S-9: a half-written record does not break jobs; a new one is left for its writer", rc == 0 and "gradle-96" in out
   and "gradle-97" not in out and half.exists())
os.utime(half, (time.time() - 60, time.time() - 60))
rc, out = job("jobs"); job("jobs")
logged = [l for l in errors.read_text().splitlines() if "RECORD" in l and "gradle-97" in l]
ok("S-9: an older broken record: moved aside to .broken, logged once", rc == 0 and not half.exists()
   and (m.JOBS / "20991231-000000-gradle-97.json.broken").exists() and len(logged) == 1)
(m.EMUS / "halfavd.json").write_text('{"avd": "halfavd", "pid": ')
os.utime(m.EMUS / "halfavd.json", (time.time() - 60, time.time() - 60))
rc, out = job("status")
ok("S-9: a broken AVD state does not break status", rc == 0 and "capacity:" in out and not (m.EMUS / "halfavd.json").exists())
odd = m.JOBS / "20991231-000000-gradle-98.json"
odd.mkdir()                                            # a folder where a record belongs: unreadable, not broken
os.utime(odd, (time.time() - 60, time.time() - 60))
got = m.read_record(odd)
ok("S-9: a record that cannot be read (here a folder) is left where it is and logged, not moved aside",
   got is None and odd.is_dir() and not (m.JOBS / "20991231-000000-gradle-98.json.broken").exists()
   and any("could not be read, left as it is" in l and "gradle-98" in l for l in errors.read_text().splitlines()))
odd.rmdir()
(m.EMUS / "s9list.json").write_text("[1, 2]")          # valid JSON, not an object
os.utime(m.EMUS / "s9list.json", (time.time() - 60, time.time() - 60))
ok("S-9: valid JSON that is not an object is broken: moved aside", m.read_record(m.EMUS / "s9list.json") is None
   and (m.EMUS / "s9list.json.broken").exists())
(m.EMUS / "s9list.json.broken").unlink()
m.CREATED.mkdir(exist_ok=True)
for f, text in ((m.CREATED / "s9avd.json", "[1]"), (m.stops_dir() / "s9avd.json", '"text"')):
    f.write_text(text); os.utime(f, (time.time() - 60, time.time() - 60))
try:
    got = (m.created_by("s9avd"), m.last_stop("s9avd"), m.last_stop(serial="emulator-5598"))
except Exception as e:
    got = repr(e)
ok("S-9: an AVD's creation and stop records that are valid JSON but not objects break nothing (moved aside)",
   got == ("", None, None) and (m.CREATED / "s9avd.json.broken").exists())
for f in (m.CREATED / "s9avd.json.broken", m.stops_dir() / "s9avd.json.broken"):
    f.unlink(missing_ok=True)

# S-10: a box's adb reaches its AVD's own adb server only for what Gradle's connected tests need, each request read and
# rebuilt by the bridge: never a forward or a reverse (their socket specs name paths on this host, which that server
# would connect to), never the server's own commands. A fake adb server records what reaches it
import socket, threading
from pathlib import Path
def recv_exact(s, n):
    data = b""
    while len(data) < n:
        got = s.recv(n - len(data))
        if not got:
            return None
        data += got
    return data
reached = []
fake = f"{T}/s10-adb.sock"
if os.path.exists(fake):
    os.unlink(fake)
srv = socket.socket(socket.AF_UNIX); srv.bind(fake); srv.listen(8)
def serve_one(c):
    with c:
        while (h := recv_exact(c, 4)) is not None:
            req = recv_exact(c, int(h, 16)).decode("latin-1"); reached.append(req)
            if req.startswith("host:tport:"):
                c.sendall(b"OKAY" + bytes(8))
            elif req.startswith("host:transport"):
                c.sendall(b"OKAY")
            else:
                c.sendall(b"OKAY0004done"); return
def fake_server():
    while True:
        try:
            c, _ = srv.accept()
        except OSError:
            return
        threading.Thread(target=serve_one, args=(c,), daemon=True).start()
threading.Thread(target=fake_server, daemon=True).start()
def adb(*reqs, raw=None):
    """Requests on one connection, as an adb client sends them (each switch answered before the next): all it got."""
    s = socket.socket(socket.AF_UNIX); s.settimeout(10); s.connect(str(m.BOX / "adb.sock"))
    got = b""
    with s:
        if raw is not None:
            s.sendall(raw)
        for i, r in enumerate(reqs):
            s.sendall(f"{len(r.encode('latin-1')):04x}".encode() + r.encode("latin-1"))
            if i < len(reqs) - 1:
                ans = recv_exact(s, 4) or b""
                got += ans + ((recv_exact(s, 8) or b"") if r.startswith("host:tport:") and ans == b"OKAY" else b"")
                if ans != b"OKAY":
                    break
        while (c := s.recv(4096)):
            got += c
    return got
said = []
real_say = m.say
m.say = lambda *a: said.append(" ".join(map(str, a)))
m.BOX.mkdir(parents=True, exist_ok=True)
def to_fake():
    s = socket.socket(socket.AF_UNIX); s.connect(fake); return s
with m.AdbBridge(to_fake):
    v = adb("host:version")
    sh = adb("host:transport:emulator-5554", "shell,v2,raw:getprop ro.build.version.sdk")
    ab = adb("host:tport:serial:emulator-5554", "abb_exec:package\0install\0-S\0100")
    ok("S-10: the bridge passes what a connected test needs: version, a transport, shell v2, install (abb_exec)",
       v == b"OKAY0004done" and sh == b"OKAYOKAY0004done" and ab == b"OKAY" + bytes(8) + b"OKAY0004done"
       and reached == ["host:version", "host:transport:emulator-5554", "shell,v2,raw:getprop ro.build.version.sdk",
                       "host:tport:serial:emulator-5554", "abb_exec:package\0install\0-S\0100"])
    reached.clear()
    rv = adb("host:transport:emulator-5554", "reverse:forward:tcp:7000;localfilesystem:/run/user/1000/bus")
    ok("S-10: a reverse to localfilesystem: refused with adb's FAIL after the transport; it never reaches the server",
       rv.startswith(b"OKAYFAIL") and b"is not offered to a box's adb" in rv
       and reached == ["host:transport:emulator-5554"])
    reached.clear()
    refused = {r: adb(r) for r in ("host-serial:emulator-5554:forward:localfilesystem:/tmp/x;tcp:1", "host:kill",
                                   "host:connect:10.0.0.9:5555", "shell:id", "host:transport:R58N0000",
                                   "host:transport:emulator-5554:x", "host:emulator:5556")}
    bad_head = adb(raw=b"zzzzhost:version")
    ok("S-10: forward, kill, connect, the emulator's announcement, a device service before a transport, another "
       "serial, a malformed length: each refused, none reaches the server",
       all(a.startswith(b"FAIL") for a in refused.values()) and bad_head.startswith(b"FAIL") and reached == [])
    held = []
    for _ in range(m.ADB_CONNS_MAX):              # each switched to the AVD and kept open, as a running test's are
        s = socket.socket(socket.AF_UNIX); s.settimeout(10); s.connect(str(m.BOX / "adb.sock"))
        s.sendall(b"001chost:transport:emulator-5554"); s.recv(4); held.append(s)
    more = socket.socket(socket.AF_UNIX); more.settimeout(10); more.connect(str(m.BOX / "adb.sock"))
    over = more.recv(200)
    for s in held:
        s.close()
    time.sleep(0.3)
    after = adb("host:version")
    ok(f"S-10: a bridge relays at most {m.ADB_CONNS_MAX} connections at once: one more gets adb's FAIL at once; once "
       "they end, a new one passes", over.startswith(b"FAIL") and b"adb connections at once" in over
       and after == b"OKAY0004done")
    more.close(); reached.clear()
m.say = real_say
srv.close(); os.unlink(fake)
ok("S-10: the job says what the bridge refused, errors.log too (ADB)",
   any(l.startswith("adb: refused in the box (9): reverse:forward:tcp:7000;localfilesystem:/run/user/1000/bus;") for l in said)
   and "lsk-job ADB" in errors.read_text())
ok("S-10: no adb socket left once the job ends", not (m.BOX / "adb.sock").exists())
# a connection adb keeps quiet (track-devices; am instrument -w while a test prints nothing) is never cut by the
# timeout its upstream was connected with (emu.own_connect's)
qpath = f"{T}/s10-quiet.sock"
qs = socket.socket(socket.AF_UNIX); qs.bind(qpath); qs.listen(4)
def quiet_one():
    c, _ = qs.accept()
    with c:
        recv_exact(c, 4 + 0x12)
        c.sendall(b"OKAY0000"); time.sleep(2.5); c.sendall(b"0000")
threading.Thread(target=quiet_one, daemon=True).start()
def to_quiet():
    s = socket.socket(socket.AF_UNIX); s.settimeout(1); s.connect(qpath); return s
with m.AdbBridge(to_quiet):
    c = socket.socket(socket.AF_UNIX); c.settimeout(10); c.connect(str(m.BOX / "adb.sock"))
    c.sendall(b"0012host:track-devices")
    first = recv_exact(c, 8); t0 = time.time(); later = c.recv(16); quiet_s = time.time() - t0
    c.close()
qs.close(); os.unlink(qpath)
ok(f"S-10: a quiet adb connection through the bridge (track-devices, {quiet_s:.1f} s with nothing) stays open, "
   "though its upstream was connected with a 1 s timeout", first == b"OKAY0000" and later == b"0000" and quiet_s >= 2)
# S-10: lsk-job uses an AVD's own sockets only as lsk-netd made them: its run folder sealed (0500), the socket no link,
# the device and inode recorded at the start. A socket put there instead (a link to another of this host's sockets,
# another socket, or one in a folder made writable again) is never connected, and an adb client never runs on it
sd = Path(T) / "emus-s10" / "sealed.d"; sd.mkdir(parents=True)
def listener(path, answer):
    so = socket.socket(socket.AF_UNIX); so.bind(str(path)); so.listen(8)
    def serve():
        while True:
            try:
                c, _ = so.accept()
            except OSError:
                return
            with c:
                try:
                    c.recv(64); c.sendall(answer)
                except OSError:
                    pass
    threading.Thread(target=serve, daemon=True).start()
    return so
own_srv = listener(sd / "adb.sock", b"OKAY0004002a"); ctl_srv = listener(sd / "ctl.sock", b"OK: done\n")
other = listener(Path(T) / "emus-s10" / "other.sock", b"OKAY0004002a")      # another AVD's adb.sock, say
os.chmod(sd, 0o500)
ids = m.sealed_ids(sd, wait_s=1)
od = {"avd": "s10own", "serial": "emulator-5570", "adb": str(sd / "adb.sock"), "ctl": str(sd / "ctl.sock"), **(ids or {})}
fine = m.own_ready(od)
os.chmod(sd, 0o700); os.rename(sd / "adb.sock", sd / "adb.real"); os.symlink(Path(T) / "emus-s10" / "other.sock", sd / "adb.sock")
os.chmod(sd, 0o500)
linked = (m.own_ready(od), m.own_sock(od, "adb"))
os.chmod(sd, 0o700); os.unlink(sd / "adb.sock"); os.rename(sd / "adb.real", sd / "adb.sock")
back = m.own_ready(od)                        # still writable: refused, even with the right socket
os.chmod(sd, 0o500)
ok("S-10: an AVD's own adb.sock: used once sealed and recorded; a link put in its place (to another AVD's socket), or "
   "a run folder writable again, refused; the right socket in a sealed folder used again",
   ids is not None and fine and linked == (False, None) and not back and m.own_ready(od))
os.chmod(sd, 0o700); os.unlink(sd / "ctl.sock"); impostor = listener(sd / "ctl.sock", b"OK: an impostor\n"); os.chmod(sd, 0o500)
m.emu_save("s10own", {**od, "peer": "lsktest", **m.proc_stamp(os.getpid()), "port": 5570, "started": time.time(),
                      "last_used": time.time()})
rc, reply = m.console("emulator-5570", "kill")
old = {k: v for k, v in od.items() if not k.endswith("_id")}      # a state from before the sockets were recorded
ok("S-10: ctl.sock replaced by another socket: lsk-job never sends it a word; a state with no recorded sockets is "
   "never ready", rc == 1 and reply.startswith("KO") and "impostor" not in reply and not m.own_ready(old))
m.emu_save("s10own", {**old, "peer": "lsktest", **m.proc_stamp(os.getpid()), "port": 5570, "started": time.time(),
                      "last_used": time.time()})
try:
    m.adb_argv("emulator-5570", "devices"); ok("S-10: adb_argv on an unchecked socket refused", False)
except m.Refuse as e:
    ok("S-10: no adb client runs on an AVD's socket that is not the one recorded: refused, the fix named",
       "its own adb server is not ready, or gone" in str(e) and "avd stop s10own, then avd start s10own" in str(e))
(m.EMUS / "s10own.json").unlink()
# lsk-job's adb clients get the socket own_sock checked, as a descriptor (never its path): jobio.run passes it on
spec = m.own_adb_spec(od)
n = spec.rsplit("/", 1)[-1] if spec else "x"
fd_probe = Path(T) / "fd-probe"                  # stands in for adb: is its -L's descriptor a socket it holds?
fd_probe.write_text('#!/bin/sh\n[ -S "/proc/self/fd/${2##*/}" ] && echo socket\n'); fd_probe.chmod(0o755)
seen = m.run([str(fd_probe), "-L", spec or "", "devices"]).stdout.split()
stale = m.own_adb_spec(dict(od, adb_id=[0, 0]))
ok("S-10: an adb client of lsk-job gets an AVD's own adb.sock as /proc/self/fd/N of the checked descriptor, passed to "
   "it alone; a socket not the one recorded gets none", bool(spec) and spec.startswith("localfilesystem:/proc/self/fd/")
   and seen == ["socket"] and stale is None and m.fds_named(["adb", "-L", spec, "devices"]) == (int(n),))
leak = m.run(["/bin/sh", "-c", f'[ -S /proc/self/fd/{n} ] && echo socket', "sh", "-L", spec or ""]).stdout.split()
ok("S-10: a descriptor is handed on only as adb's own -L (argv[1], argv[2]): the same spec as any other word (a "
   "CLIENT's shell word or instrumentation value) hands on nothing",
   leak == [] and m.fds_named(["adb", "-s", "emulator-5554", "shell", "ls", spec or "x"]) == ()
   and m.fds_named(["adb", "-s", "emulator-5554", "-L", spec or "x"]) == () and m.fds_named(["adb"]) == ())
pd = Path(T) / "emus-s10" / "props"; pd.mkdir(); (pd / "real.ini").write_text("hw.ramSize=2048\n")
os.symlink(pd / "real.ini", pd / "config.ini")
ok("S-10: props() reads a file, never a link put in its place (an AVD's folder is writable in its view)",
   m.props(pd / "real.ini") == {"hw.ramSize": "2048"} and m.props(pd / "config.ini") == {})
for so in (own_srv, ctl_srv, other, impostor):
    so.close()
os.chmod(sd, 0o700); shutil.rmtree(sd.parent)

# S-10, the reach barrier: sockets planted where the SERVER user's session keeps them (its XDG_RUNTIME_DIR's bus, an
# ssh agent under /tmp/ssh-*, a socket under ~/.config), one in Lanstoke's home and one in another CLIENT's folder.
# None shows in an AVD's view or in a box's; each view passes its audit; widened on purpose, each is refused
if subprocess.run(["bwrap", "--unshare-user", "--unshare-pid", "--unshare-net", "--ro-bind", "/", "/", "true"],
                  capture_output=True).returncode:
    print("SKIP S-10: bwrap cannot make user and network namespaces here: the views are not tested")
else:
    import socket, tempfile
    from pathlib import Path
    xdg = Path(T) / "xdg"; xdg.mkdir(mode=0o700, exist_ok=True)
    agent_dir = tempfile.mkdtemp(prefix="ssh-lsks10", dir="/tmp")            # this test's own, removed below
    planted = [xdg / "bus", Path(agent_dir) / "agent.1", m.HOME / ".config" / "x" / "s10.sock",
               m.LSK / "s10.sock", m.LSK / "ws" / "s10other" / "s10.sock"]
    socks = []
    for pth in planted:
        pth.parent.mkdir(parents=True, exist_ok=True); pth.unlink(missing_ok=True)
        so = socket.socket(socket.AF_UNIX); so.bind(str(pth)); so.listen(); socks.append(so)
    saved_env = {k: os.environ.get(k) for k in ("XDG_RUNTIME_DIR", "SSH_AUTH_SOCK", "DBUS_SESSION_BUS_ADDRESS")}
    os.environ.update(XDG_RUNTIME_DIR=str(xdg), SSH_AUTH_SOCK=str(planted[1]), DBUS_SESSION_BUS_ADDRESS=f"unix:path={xdg}/bus")
    rd = m.EMUS / "s10avd.d"; rtmp = m.EMUS / "s10avd.d.tmp"; (rtmp / "tmp").mkdir(parents=True, exist_ok=True)
    rd.mkdir(parents=True, exist_ok=True); (m.avd_home() / "s10avd.avd").mkdir(parents=True, exist_ok=True)
    (m.avd_home() / "s10avd.ini").write_text(f"path={m.avd_home() / 's10avd.avd'}\n")
    (m.HOME / ".android").mkdir(exist_ok=True); (m.HOME / ".android" / "adbkey").write_text("fake private key\n")
    look = ("import json, os, socket, sys\nout = {}\nfor p in sys.argv[1:]:\n    s = socket.socket(socket.AF_UNIX)\n"
            "    out[p] = 'reached' if s.connect_ex(p) == 0 else 'shown' if os.path.lexists(p) else 'no'\n"
            "print(json.dumps({'seen': out, 'env': sorted(os.environ)}))")
    def inside(view):
        r = subprocess.run(["bwrap", *view["argv"], "/usr/bin/python3", "-I", "-c", look, *map(str, planted)],
                           capture_output=True, text=True, timeout=60, env=view["popen_env"])
        return json.loads(r.stdout) if r.returncode == 0 else {"seen": {}, "env": [], "err": r.stderr[-300:]}
    def refusal(view):
        try:
            m.audit(view, "avd s10avd")
            return ""
        except m.Refuse as e:
            return str(e)
    avd_v = m.avd_view("s10avd", ini=m.avd_home() / "s10avd.ini", avd_dir=m.avd_home() / "s10avd.avd", rd=rd, rtmp=rtmp,
                       avd_home=m.avd_home())
    m.write_box_props(True); m.net_file("hosts").write_text("127.0.0.1 localhost\n")       # as box_launch does
    box_v = m.box_view(True, m.box_tmp(), m.net_file("hosts"), m.java_home())
    got_avd, got_box = inside(avd_v), inside(box_v)
    ro_try = ("import os, sys\nrd = sys.argv[1]\nout = []\n"
              "for f in (lambda: os.chmod(rd, 0o700), lambda: os.symlink('/tmp/x', rd + '/adb.sock'), "
              "lambda: open(rd + '/new', 'w')):\n    try:\n        f(); out.append('done')\n"
              "    except OSError as e:\n        out.append(str(e.errno))\nprint(' '.join(out))")
    r = subprocess.run(["bwrap", *avd_v["argv"], "/usr/bin/python3", "-I", "-c", ro_try, str(rd)], capture_output=True,
                       text=True, timeout=60, env=avd_v["popen_env"])
    ok("S-10: in an AVD's view its run folder is read-only: no chmod, no link in a socket's place, no new file (EROFS)",
       r.stdout.split() == [str(errno.EROFS)] * 3)
    ok("S-10: an AVD's view and a box's: no planted socket of the session, an agent, ~/.config, Lanstoke's home or "
       "another CLIENT's folder shows; no ssh agent or session bus in the AVD's environment",
       set(got_avd["seen"].values()) == {"no"} and set(got_box["seen"].values()) == {"no"} and len(got_avd["seen"]) == 5
       and not {"SSH_AUTH_SOCK", "DBUS_SESSION_BUS_ADDRESS"} & set(got_avd["env"]))
    errors = m.LOGS / "errors.log"; before = errors.read_text() if errors.exists() else ""
    ok("S-10: each view passes its reach audit (an AVD's, a box's)", refusal(avd_v) == "" and refusal(box_v) == "")
    widened = [(dict(avd_v, argv=avd_v["argv"] + ["--ro-bind", str(xdg), str(xdg)]), "the SERVER user's session"),
               (dict(avd_v, argv=avd_v["argv"] + ["--bind", str(m.HOME / ".config"), str(m.HOME / ".config")]),
                "the SERVER user's files"),
               (dict(box_v, argv=box_v["argv"] + ["--ro-bind", agent_dir, agent_dir]), "an ssh agent"),
               (dict(box_v, argv=box_v["argv"] + ["--ro-bind", str(m.LSK / "ws"), str(m.LSK / "ws")]), "Lanstoke's own files"),
               (dict(avd_v, argv=[a for a in avd_v["argv"] if a != "--unshare-net"], setup_ns=False), "this host's own network"),
               (dict(avd_v, argv=avd_v["argv"] + ["--cap-add", "CAP_NET_BIND_SERVICE"]), "capabilities in its sandbox")]
    said = [refusal(v) for v, _ in widened]
    log = errors.read_text()[len(before):]
    ok("S-10: a view widened on purpose is refused (the session's folder, ~/.config, an agent, other CLIENTs' work, this "
       "host's network, a capability): the CLIENT reads the kind, never a path; errors.log (REACH) names it",
       all(r.startswith("avd s10avd: its sandbox could reach ") and kind in r and r.endswith("tell the SERVER's user")
           and T not in r and "/tmp" not in r for r, (_, kind) in zip(said, widened))
       and "lsk-job REACH" in log and str(xdg / "bus") in log and agent_dir in log)
    if not all(r for r in said):
        print("     refusals: " + " | ".join(said))
    # an AVD's namespace is audited as set up from outside: not set up (the setup made to do nothing), refused; the
    # setup failing, nothing runs and the start is refused
    keep_setup = m.ns_setup_argv
    m.ns_setup_argv = lambda pid, ino: ["/bin/true"]
    unset = refusal(avd_v)
    m.ns_setup_argv = lambda pid, ino: ["/bin/false"]
    t0 = time.time(); failed_setup = refusal(avd_v); failed_s = time.time() - t0
    # fd00::1 on lo (the modem's, --lo6) only where the view asks for it (lo6: LSK_AVD_MOBILE_DATA=on)
    m.ns_setup_argv = lambda pid, ino: [*keep_setup(pid, ino), "--lo6"]
    extra_lo6 = refusal(dict(avd_v, lo6=False))
    m.ns_setup_argv = keep_setup
    left = none_left(f"--block-fd .*{rtmp}")
    ok("S-10: an AVD's view whose namespace Lanstoke did not set up (ports below 1024 privileged) is refused; "
       "one whose setup fails never runs",
       "could reach a network other than the one Lanstoke sets up for it" in unset and failed_s < 30 and not left
       and "its sandbox's reach audit could not run" in failed_setup and "could not be set up" in errors.read_text())
    ok("L-28: an AVD's view gets fd00::1 on lo only with LSK_AVD_MOBILE_DATA=on (lo6): with it, its audit passes; "
       "fd00::1 there without it is refused",
       avd_v.get("lo6") is False and refusal(dict(avd_v, lo6=True)) == ""
       and "could reach a network other than the one Lanstoke sets up for it" in extra_lo6)
    if left:
        print(f"     left: {left}")
    # a stop (any exception) while the view's namespace is set up: its sandbox ends before it could go on. The same
    # command with the setup run shows it would have left its mark
    mark = m.avd_home() / "s10avd.avd" / "s10-ran"
    ran_rc = m.view_run(avd_v, ["/bin/sh", "-c", f"touch {mark}"])[0]
    would_run = ran_rc == 0 and mark.exists()
    mark.unlink(missing_ok=True)
    def stop_here(pid, ino):
        raise KeyboardInterrupt
    m.ns_setup_argv = stop_here
    try:
        m.view_run(avd_v, ["/bin/sh", "-c", f"touch {mark}"])
        stopped = False
    except KeyboardInterrupt:
        stopped = True
    finally:
        m.ns_setup_argv = keep_setup
    left = none_left(f"--block-fd .*{mark}")
    cond = would_run and stopped and not mark.exists() and not left
    ok("S-10: a stop while an AVD's view is set up (an exception there) ends its sandbox before it goes on: nothing "
       "ran (the same command, set up, does), no process left", cond)
    if not cond:
        print(f"     would run: {would_run}, stopped: {stopped}, ran: {mark.exists()}, left: {left}")
    # by name, wherever it lies: ~/.ssh bound as it is (a path the view means to show) is still found
    ssh = m.HOME / ".ssh"; ssh.mkdir(exist_ok=True); (ssh / "known_hosts").write_text("x\n")
    shown = dict(avd_v, argv=avd_v["argv"] + ["--ro-bind", str(ssh), str(ssh)], same=sorted(avd_v["same"] + [str(ssh)]))
    by_name = refusal(shown)
    # what a setting or an AVD's .ini names is refused before any probe when it is or holds a secret
    keep_sdk = m.SDK
    m.SDK = m.HOME.parent                                     # an SDK setting that holds the home folder
    sdk_wide = refusal(m.avd_view("s10avd", ini=m.avd_home() / "s10avd.ini", avd_dir=m.avd_home() / "s10avd.avd",
                                  rd=rd, rtmp=rtmp, avd_home=m.avd_home()))
    m.SDK = keep_sdk
    in_lsk = refusal(m.avd_view("s10avd", ini=m.avd_home() / "s10avd.ini", avd_dir=m.LSK / "ws" / "s10other",
                                rd=rd, rtmp=rtmp, avd_home=m.avd_home()))
    log = errors.read_text()
    ok("S-10: the audit finds ~/.ssh by name even where the view binds it as it is; an SDK that holds the home folder, "
       "an AVD's folder in Lanstoke's home: refused before the probe, the kind only to the CLIENT, REACH the path",
       "could reach the SERVER user's ssh keys" in by_name and "could reach the SERVER user's files" in sdk_wide
       and "could reach Lanstoke's own files" in in_lsk and T not in sdk_wide + in_lsk
       and f"its view would bind {m.HOME.parent}: " in log and "its view would bind " + str(m.LSK / "ws" / "s10other") in log)
    shutil.rmtree(ssh)
    # by identity, not by name: ~/.ssh a link to its real folder, the home folder bind-mounted at another path (and a
    # folder holding that mount), ~/.config and ~/.android; an AVD home in ~/.android and the SDK still pass
    vault = Path(T) / "s10vault"; vault.mkdir(); ssh.symlink_to(vault)
    (Path(T) / "s10mnt" / "alias").mkdir(parents=True); (m.HOME / ".config").mkdir(exist_ok=True)
    (m.HOME / ".android" / "avd").mkdir(parents=True, exist_ok=True)
    cases = {"vault": str(vault), "alias": f"{T}/s10mnt/alias", "alias-ssh": f"{T}/s10mnt/alias/.ssh",
             "holds-mount": f"{T}/s10mnt", "config": str(m.HOME / ".config"), "android": str(m.HOME / ".android"),
             "avd-home": str(m.HOME / ".android" / "avd"), "sdk": str(m.SDK)}
    code = ("import importlib, importlib.machinery, importlib.util, json, sys\n"
            "spec = importlib.util.spec_from_loader('lskjob', importlib.machinery.SourceFileLoader('lskjob', sys.argv[1]))\n"
            "spec.loader.exec_module(importlib.util.module_from_spec(spec))\n"
            "reach = importlib.import_module('lsk_job.reach')\n"
            "print(json.dumps({k: reach.secret_in(p)[0] for k, p in json.loads(sys.argv[2]).items()}))")
    r = subprocess.run(["bwrap", "--dev-bind", "/", "/", "--bind", str(m.HOME), f"{T}/s10mnt/alias", "/usr/bin/python3",
                        "-I", "-B", "-c", code, JOB, json.dumps(cases)], capture_output=True, text=True, timeout=60)
    try:
        why = json.loads(r.stdout.strip().splitlines()[-1])
    except (ValueError, IndexError):
        why = {"err": r.stderr[-300:]}
    ok("S-10: a bind source is refused by identity: ~/.ssh's real folder behind a link, the home folder mounted "
       "elsewhere, ~/.ssh through that mount, a folder holding that mount, ~/.config, ~/.android; an AVD home in "
       "~/.android and the SDK pass", all(why.get(k) for k in ("vault", "alias", "alias-ssh", "holds-mount", "config",
                                                               "android")) and why.get("avd-home") == "" and why.get("sdk") == "")
    if not (why.get("vault") and why.get("avd-home") == ""):
        print(f"     secret_in: {why}")
    # by mount (device and root): a folder holding a mount of something inside a secret that refuses lying in it (a
    # folder of ~/.ssh, a key file, ~/.gnupg's private keys), or lying in such a mount; ~/.config refuses what lies in
    # it (gh's tokens); a folder holding a mount of another folder, the SDK and an AVD home still pass
    (vault / "sub" / "deeper").mkdir(parents=True); (vault / "id_x").write_text("k\n")
    gpk = m.HOME / ".gnupg" / "private-keys-v1.d"; gpk_new = not gpk.exists(); gpk.mkdir(parents=True, exist_ok=True)
    gh = m.HOME / ".config" / "gh"; gh.mkdir(parents=True)
    mt = Path(T) / "s10mnt2"; plain = Path(T) / "s10plain"; plain.mkdir()
    for sub in ("a", "b", "c", "d/x"):
        (mt / sub).mkdir(parents=True)
    (mt / "b" / "id_x").touch()
    cases = {"key-folder": f"{mt}/a", "in-key-folder": f"{mt}/a/sub/deeper", "key-file": f"{mt}/b", "gpg-keys": f"{mt}/c",
             "gh": str(gh), "other-mount": f"{mt}/d", "sdk": str(m.SDK), "avd-home": str(m.HOME / ".android" / "avd")}
    r = subprocess.run(["bwrap", "--dev-bind", "/", "/", "--bind", str(vault / "sub"), f"{mt}/a/sub",
                        "--bind", str(vault / "id_x"), f"{mt}/b/id_x", "--bind", str(gpk), f"{mt}/c/pk",
                        "--bind", str(plain), f"{mt}/d/x", "/usr/bin/python3", "-I", "-B", "-c", code, JOB,
                        json.dumps(cases)], capture_output=True, text=True, timeout=60)
    try:
        why = json.loads(r.stdout.strip().splitlines()[-1])
    except (ValueError, IndexError):
        why = {"err": r.stderr[-300:]}
    ok("S-10: by mount: a folder holding a mount of a folder of ~/.ssh, of one key file, of ~/.gnupg's private keys, "
       "or lying in such a mount, is refused; ~/.config refuses what lies in it (gh); a folder holding a mount of "
       "another folder, the SDK and an AVD home in ~/.android pass",
       all(why.get(k) for k in ("key-folder", "in-key-folder", "key-file", "gpg-keys", "gh"))
       and all(why.get(k) == "" for k in ("other-mount", "sdk", "avd-home")))
    if not (why.get("key-file") and why.get("other-mount") == ""):
        print(f"     secret_in: {why}")
    gh.rmdir()
    if gpk_new:
        gpk.rmdir()
    ssh.unlink()
    for so in socks:
        so.close()
    for pth in planted:
        pth.unlink(missing_ok=True)
    shutil.rmtree(agent_dir); shutil.rmtree(rd); shutil.rmtree(rtmp); shutil.rmtree(m.LSK / "ws" / "s10other")
    shutil.rmtree(m.avd_home() / "s10avd.avd"); (m.avd_home() / "s10avd.ini").unlink()
    for k, v in saved_env.items():
        if v is None:
            os.environ.pop(k, None)
        else:
            os.environ[k] = v
session = {"SSH_AUTH_SOCK": "/x", "DBUS_SESSION_BUS_ADDRESS": "unix:path=/y", "DISPLAY": ":9", "XAUTHORITY": "/z",
           "GPG_AGENT_INFO": "/g", "XDG_RUNTIME_DIR": "/run/user/0", "WAYLAND_DISPLAY": "w"}
r = subprocess.run([sys.executable, "-I", "-B", "-c", "import sys; sys.path.insert(0, sys.argv[1]); from lsk_job import settings; "
                    "print(' '.join(sorted(settings.env_base)))", str(m.HERE)], capture_output=True, text=True,
                   env={**os.environ, **session, "https_proxy": "http://p:1", "LC_TIME": "C"})
keys = set(r.stdout.split())
ok("S-10: what Lanstoke starts outside a box (adb, avdmanager, the SDK tools, the hold tool) gets settings.env_base: no "
   "ssh agent, session bus, display or X authority; the proxy, the locale and ANDROID_* stay",
   r.returncode == 0 and not set(session) & keys and {"https_proxy", "LC_TIME", "HOME", "PATH", "ANDROID_HOME"} <= keys)

# S-7: lsk-netd's own log (what a box asks for shapes it) has a size: its first part, then its last lines at the end
spec = importlib.util.spec_from_loader("netd", importlib.machinery.SourceFileLoader("netd", str(m.HERE / "lsk-netd")))
netd = importlib.util.module_from_spec(spec); spec.loader.exec_module(netd)
nl = f"{T}/netd-cap.log"
netd.cut["max"] = 8192
for i in range(2000):
    netd.log(nl, "box t", f"REFUSED target-{i}.example:443 (a box's own choice)", key=("REFUSED", i))
netd.log(nl, "box t", "network down (bwrap exited 0)", last=True)
text = open(nl).read()
ok("S-7: lsk-netd's log stops at --log-max: its first part, a dropped line, its last lines and the network down line",
   len(text) < 8192 + 400 and "target-0.example" in text and "target-1999.example" in text and "network down" in text
   and "dropped: " in text and "target-1000.example" not in text and len(netd.logged) <= netd.LOGGED_MAX)
# S-10: --listen where the new socket gets the very number asked for (every lower one open): still open, inheritable
free = os.dup(0); os.close(free)
lpath = f"{T}/netd-samefd.sock"
got_fd = netd.pass_listening(free, lpath)
try:
    st_fd = os.fstat(got_fd)
    same = (got_fd == free and stat.S_ISSOCK(st_fd.st_mode) and os.get_inheritable(got_fd)
            and socket.socket(fileno=os.dup(got_fd)).getsockname() == lpath)
except OSError:
    same = False
ok("S-10: lsk-netd --listen: a socket that gets the very descriptor number asked for stays open and is passed on", same)
own_ino = os.stat("/proc/self/ns/net").st_ino
ok("S-10: lsk-netd --ns-setup-in never sets up this host's own network namespace, nor one bwrap did not name",
   netd.ns_setup_in(os.getpid(), own_ino) == 1 and netd.ns_setup_in(os.getpid(), own_ino + 1) == 1)
# a namespace lsk-netd cannot set up (here: bwrap made none) runs nothing: its blocked sandbox is ended, never released
marker = Path(T) / "netd-ran"
r = subprocess.run(["/usr/bin/python3", "-I", str(m.HERE / "lsk-netd"), f"{T}/netd-fail.sock", f"{T}/netd-fail.log",
                    "avd t", "--setup-ns", "--", "bwrap", "--bind", "/", "/", "--unshare-user", "--unshare-pid",
                    "--die-with-parent", "/bin/sh", "-c", f"touch {marker}"], capture_output=True, text=True, timeout=60)
left = none_left(f"--block-fd .*{marker}")
cond = (r.returncode == 1 and not marker.exists() and not left and "could not be set up, so nothing ran in it" in r.stderr
        and "namespace NOT set up" in open(f"{T}/netd-fail.log").read())
ok("S-10: lsk-netd --setup-ns: a namespace it cannot set up runs nothing (its sandbox ended before the block is "
   "released), says why, and leaves no process", cond)
if not cond:
    print(f"     exit {r.returncode}, ran: {marker.exists()}, left: {left}, said: {r.stderr.strip()[-200:]}")
def first_gone(pid, wait=30):
    """pid ended (or a zombie) within wait seconds."""
    t0 = time.time()
    while time.time() - t0 < wait:
        try:
            if open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()[0] == "Z":
                return True
        except (OSError, IndexError):
            return True
        time.sleep(0.1)
    return False
OWN_NET = ["bwrap", "--bind", "/", "/", "--unshare-user", "--unshare-net", "--unshare-pid", "--die-with-parent"]
# a stop (an exception) during lsk-netd's setup: the sandbox ends before it goes on, its first process through the
# pidfd taken when bwrap named it (its parent bwrap then)
marker = Path(T) / "netd-ran-exc"
seen = {}
def stop_here(pid, ino):
    seen["first"] = pid
    raise KeyboardInterrupt
keep_ns = netd.ns_setup_argv
netd.ns_setup_argv = stop_here
try:
    netd.start_set_up([*OWN_NET, "/bin/sh", "-c", f"touch {marker}"], ())
    stopped = False
except KeyboardInterrupt:
    stopped = True
finally:
    netd.ns_setup_argv = keep_ns
    netd.RUN.update(child=None, live=False, stop=0, hold=False, pending=0)
left = none_left(f"--block-fd .*{marker}")
gone = bool(seen.get("first")) and first_gone(seen["first"])
cond = stopped and gone and not marker.exists() and not left
ok("S-10: lsk-netd: an exception during the setup ends the sandbox before it goes on (its first process through the "
   "pidfd taken when bwrap named it): nothing ran, no process left", cond)
if not cond:
    print(f"     stopped: {stopped}, first: {seen.get('first')}, its end: {gone}, ran: {marker.exists()}, left: {left}")
# lsk-netd stopped (TERM) or killed (SIGKILL) during its setup, held there by a setup that waits: the real lsk-netd,
# its ns_setup_argv replaced, in a process of its own
HOLD = r"""import importlib.machinery, importlib.util, sys
spec = importlib.util.spec_from_loader("netd", importlib.machinery.SourceFileLoader("netd", sys.argv[1]))
netd = importlib.util.module_from_spec(spec); spec.loader.exec_module(netd)
held = sys.argv[2]
netd.ns_setup_argv = lambda pid, ino: ["/bin/sh", "-c", 'echo "$1" > "$2.tmp" && mv "$2.tmp" "$2" && exec '
                                       '/usr/bin/python3 -I -c "import time; time.sleep(30)" "$2"', "sh", str(pid), held]
sys.exit(netd.main(sys.argv[3:]))
"""
def netd_held(name, cmd, own_net=None):
    held = Path(T) / f"{name}.held"
    err = open(Path(T) / f"{name}.err", "w")
    p = subprocess.Popen(["/usr/bin/python3", "-I", "-B", "-c", HOLD, str(m.HERE / "lsk-netd"), str(held), f"{T}/{name}.sock",
                          f"{T}/{name}.log", "avd t", "--setup-ns", "--", *(own_net or OWN_NET), *cmd], stdout=err, stderr=err)
    t0 = time.time()
    while not held.exists() and p.poll() is None and time.time() - t0 < 60:
        time.sleep(0.05)
    return p, int(held.read_text()) if held.exists() else 0, held
marker = Path(T) / "netd-ran-term"
p, first, held = netd_held("netd-term", ["/bin/sh", "-c", f"touch {marker}"])
os.kill(p.pid, 15)
try:
    rc = p.wait(timeout=60)
except subprocess.TimeoutExpired:
    p.kill(); rc = None
left = none_left(f"--block-fd .*{marker}|{held}")
gone = bool(first) and first_gone(first)
said = "stopped (signal 15) during its setup" in open(f"{T}/netd-term.log").read()
cond = first and rc == 143 and gone and not marker.exists() and not left and said
ok("S-10: lsk-netd stopped (TERM) during its setup: its handler, there before the setup, ends the sandbox and the "
   "setup's process before anything runs; it says so and exits 143", cond)
if not cond:
    print(f"     first: {first}, exit {rc}, its end: {gone}, ran: {marker.exists()}, left: {left}, said: {said}")
# SIGKILL: lsk-netd cannot end the sandbox, whose block fd then ends: bwrap goes on in a namespace not set up. The
# real lsk-emud there starts nothing, its adb server (a stand-in that would leave a mark) least of all
REFUSED = "this network namespace was not set up by lsk-netd (port 53 refused"
def netd_killed(name, own_net):
    """lsk-netd held in its setup, then SIGKILLed: what became of the sandbox (every condition, for the check)."""
    fake_adb = Path(T) / f"{name}-adb"
    fake_adb.write_text('#!/bin/sh\ntouch "$0.ran"\nexec sleep 30\n'); fake_adb.chmod(0o755)
    rdk = Path(T) / f"{name}.d"; rdk.mkdir()
    p, first, held = netd_held(name, ["/usr/bin/python3", "-I", str(m.HERE / "lsk-emud"), str(rdk), str(fake_adb),
                                      "--adb-fd", "3", "--ctl-fd", "4", "--", "/bin/true", "-port", "5554"], own_net)
    os.kill(p.pid, 9)
    p.wait(timeout=60)
    ended = bool(first) and first_gone(first, 60)     # the sandbox's first process: its end, waited on (not a sleep)
    for pid in subprocess.run(["pgrep", "-f", str(held)], capture_output=True, text=True).stdout.split():
        os.kill(int(pid), 9)               # the setup's stand-in: lsk-netd, killed, could not end it
    err = open(f"{T}/{name}.err").read()   # complete: the sandbox (and lsk-emud in it) has ended
    return {"first": first, "ended": ended, "adb ran": Path(f"{fake_adb}.ran").exists(),
            "adb server's folder": Path(f"{rdk}.tmp").exists(), "refused": REFUSED in err and "so nothing starts in it" in err,
            "err": err.strip()[-300:]}
# its bwrap left running (no --die-with-parent): the sandbox always goes on, and lsk-emud must refuse
got = netd_killed("netd-kill", [a for a in OWN_NET if a != "--die-with-parent"])
cond = got["first"] and got["ended"] and not got["adb ran"] and not got["adb server's folder"] and got["refused"]
ok("S-10: lsk-netd killed (SIGKILL) during its setup, its bwrap still there: the sandbox goes on, and lsk-emud, its "
   "DNS port still privileged (the namespace not set up), starts nothing, no adb server, says why; the sandbox ends", cond)
if not cond:
    print(f"     {got}")
# with --die-with-parent, as an AVD's view has it: bwrap dies with lsk-netd, and the sandbox, by then out of its
# block, ends with it or goes on, as the scheduler has it (bwrap's own die-with-parent, set in it after the
# block, races bwrap's end): ended before anything ran, killed while lsk-emud starts, or lsk-emud's refusal.
# Never anything started
got = netd_killed("netd-kill-dwp", OWN_NET)
cond = (got["first"] and got["ended"] and not got["adb ran"] and not got["adb server's folder"]
        and (got["refused"] or got["err"] == ""))
ok("S-10: lsk-netd killed (SIGKILL) during its setup, its bwrap dying with it (--die-with-parent): the sandbox ends, "
   "or goes on and lsk-emud refuses; no adb server either way", cond)
if not cond:
    print(f"     {got}")
try:
    os.close(got_fd)
except OSError:
    pass
os.unlink(lpath)
def netd_run(path):
    netd.cut.update(written=0, dropped=0, tail=netd.collections.deque(), tail_bytes=0, on=False, before=0)
    netd.logged.clear(); netd.begin(path)
for f in (nl, nl + ".1"):
    if os.path.exists(f):
        os.unlink(f)
open(nl, "w").write("x" * 7000 + "\n")                       # an earlier run's log, near the cap
netd_run(nl)
moved_at_start = os.path.exists(nl + ".1") and not os.path.exists(nl)
os.unlink(nl + ".1"); open(nl, "w").write("y" * 3000 + "\n")   # an earlier run's, with room left
netd_run(nl)
for i in range(2000):
    netd.log(nl, "box t", f"OK CONNECT run2-{i}.example:443", key=("O", i))
netd.log(nl, "box t", "network down (bwrap exited 0)", last=True)
ok("S-7: lsk-netd counts what earlier runs left: a log with no room moves to .1 at the start, one with room before a "
   "line would pass the cap; the log never passes it",
   moved_at_start and os.path.getsize(nl) < 8192 + 400 and open(nl + ".1").read().startswith("y" * 3000)
   and "run2-1999.example" in open(nl).read())
netd_run(nl)
for _ in range(3):
    a, b = socket.socketpair()
    netd.slots.acquire()                        # as serve() does: handle() gives its slot back
    a.sendall(b"GARBAGE\r\n\r\n"); netd.handle(b, nl, "box t"); a.close()
ok("S-7: lsk-netd: malformed requests are logged once per kind and time, like the others",
   open(nl).read().count("REFUSED 'GARBAGE'") == 1)
sys.exit(1 if bad else 0)
PY

# lsk-boxd on its own (no sandbox needed): the caller closing its side stops a command that prints
# nothing, at once. Never send it {"exit":1} here: outside a box it must not kill(-1) (it only exits).
python3 -I -B - "$(dirname "$JOB")/lsk-boxd" "$T" <<'PY' || fails=$((fails + 1))
import json, os, socket, struct, subprocess, sys, time
boxd, T = sys.argv[1], sys.argv[2]
sock = f"{T}/boxd.sock"
bad = 0
def ok(name, cond):
    global bad
    print(("PASS " if cond else "FAIL ") + name); bad += 0 if cond else 1
d = subprocess.Popen([sys.executable, "-I", boxd, sock, "3600"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
def frame(s):
    hdr = b""
    while len(hdr) < 5:
        c = s.recv(5 - len(hdr))
        if not c:
            return None, None
        hdr += c
    n, data = struct.unpack(">I", hdr[1:])[0], b""
    while len(data) < n:
        data += s.recv(n - len(data))
    return hdr[:1], data
def start(script):
    s = socket.socket(socket.AF_UNIX); s.settimeout(30); s.connect(sock)
    s.sendall((json.dumps({"argv": ["sh", "-c", script], "cwd": T, "env": {"PATH": "/usr/bin:/bin"}}) + "\n").encode())
    return s, frame(s)
def alive(pid):
    try:
        with open(f"/proc/{pid}/stat") as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"
    except OSError:
        return False
def until_x(s):
    try:
        while True:
            k, data = frame(s)
            if k in (None, b"X"):
                return data
    except socket.timeout:
        return b"no exit frame in 30s"
try:
    for _ in range(50):
        if os.path.exists(sock):
            break
        time.sleep(0.1)
    s, first = start("echo hi; exit 3")
    ok("boxd: output, then the exit code", first == (b"O", b"hi\n") and until_x(s) == b"3")
    s.close()
    s, first = start(f"echo $$ > {T}/quiet.pid; echo started; exec sleep 3011")
    pid = int(open(f"{T}/quiet.pid").read())
    t0 = time.time(); s.shutdown(socket.SHUT_WR); x = until_x(s); dt = time.time() - t0
    ok(f"boxd: half-close stops a quiet command at once ({dt:.1f}s, exit {x})", dt < 5 and not alive(pid) and x == b"-15")
    s.close()
    s, first = start(f"echo $$ > {T}/gone.pid; echo started; exec sleep 3012")
    pid = int(open(f"{T}/gone.pid").read())
    s.close()
    for _ in range(50):
        if not alive(pid):
            break
        time.sleep(0.1)
    ok("boxd: a caller that went away stops the command", not alive(pid))
    s, first = start(f"echo $$ > {T}/stubborn.pid; trap '' TERM; echo started; while :; do sleep 1; done")
    pid = int(open(f"{T}/stubborn.pid").read())
    t0 = time.time(); s.shutdown(socket.SHUT_WR); x = until_x(s); dt = time.time() - t0
    ok(f"boxd: a command that ignores TERM is killed after ~10s ({dt:.1f}s, exit {x})",
       9 <= dt < 15 and not alive(pid) and x == b"-9")
    s.close()
finally:
    d.kill()
    for name in ("quiet", "gone", "stubborn"):   # each command leads its own process group
        try:
            os.killpg(int(open(f"{T}/{name}.pid").read()), 9)
        except (OSError, ValueError):
            pass
sys.exit(1 if bad else 0)
PY

# L-21: lsk-boxd's relay while nobody serves its socket: an adb device-tracking request is held, quietly, and sent on
# once the socket is served; any other request is closed at once
python3 -I -B - "$(dirname "$JOB")/lsk-boxd" "$T" <<'PY' || fails=$((fails + 1))
import os, socket, subprocess, sys, time
boxd, T = sys.argv[1], sys.argv[2]
bad = 0
def ok(name, cond):
    global bad
    print(("PASS " if cond else "FAIL ") + name); bad += 0 if cond else 1
with socket.socket() as s:
    s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]
os.makedirs(f"{T}/relay", exist_ok=True); up_path = f"{T}/relay/adb.sock"     # held only on a relay to adb.sock
if os.path.exists(up_path):
    os.unlink(up_path)
d = subprocess.Popen([sys.executable, "-I", boxd, f"{T}/relay-boxd.sock", "3600", f"--relay={port}={up_path}"],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    for _ in range(50):
        try:
            socket.create_connection(("127.0.0.1", port), 1).close(); break
        except OSError:
            time.sleep(0.1)
    other = socket.create_connection(("127.0.0.1", port), 5); other.sendall(b"000chost:version")
    other.settimeout(7); t0 = time.time()
    ok("L-21: relay, nobody serving: another request is closed at once", other.recv(10) == b"" and time.time() - t0 < 6.5)
    other.close()
    c = socket.create_connection(("127.0.0.1", port), 5); c.sendall(b"0014host:track-devices-l")
    c.settimeout(2)
    try:
        c.recv(10); quiet = False
    except socket.timeout:
        quiet = True
    ok("L-21: relay, nobody serving: a device-tracking request is held, quietly", quiet)
    srv = socket.socket(socket.AF_UNIX); srv.bind(up_path); srv.listen(1); srv.settimeout(5)
    u, _ = srv.accept(); u.settimeout(5)
    got = b""
    while len(got) < 24:
        got += u.recv(64)
    u.sendall(b"OKAY0000"); c.settimeout(5)
    ok("L-21: once the socket is served, the held request is sent on and answered",
       got == b"0014host:track-devices-l" and c.recv(8) == b"OKAY0000")
    c.close(); u.close(); srv.close()
finally:
    d.kill()
with socket.socket() as s:
    s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]
d = subprocess.Popen([sys.executable, "-I", boxd, f"{T}/relay-boxd2.sock", "3600", f"--relay={port}={T}/relay-net.sock"],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    for _ in range(50):
        try:
            socket.create_connection(("127.0.0.1", port), 1).close(); break
        except OSError:
            time.sleep(0.1)
    c = socket.create_connection(("127.0.0.1", port), 5); c.settimeout(3); t0 = time.time()
    c.sendall(b"0012host:track-devices")
    try:
        closed = c.recv(10) == b"" and time.time() - t0 < 2.5
    except ConnectionResetError:                 # closed before the request came in: a reset, as quick
        closed = time.time() - t0 < 2.5
    except OSError:
        closed = False
    ok("L-21: a relay to another socket (the proxy's) holds nothing: closed at once", closed)
    c.close()
finally:
    d.kill()
sys.exit(1 if bad else 0)
PY

# A real box (bubblewrap), where this machine can run one: cancel stops a quiet build before the gradle
# lock is free, and box stop answers only once the box has exited.
# nsrec <record> <pid>: a namespace record of record_pidns names the PID namespace that pid runs in, by the namespace's
# first process (pid 1 there: bwrap's child) (S-6)
nsrec() {
  python3 -I - "$1" "$2" <<'EOF'
import json, os, sys
d = json.load(open(sys.argv[1])); ns = os.stat(f"/proc/{sys.argv[2]}/ns/pid").st_ino
inner = open(f"/proc/{d['pid']}/status").read().split("NSpid:")[1].split("\n")[0].split()
sys.exit(0 if d["ns"] == ns and len(inner) == 2 and inner[1] == "1" else 1)
EOF
}
if command -v bwrap >/dev/null && bwrap --ro-bind / / --unshare-pid true 2>/dev/null; then
  cp "$T/lsk.conf.base" "$T/local.conf"; printf 'LSK_QUEUE_MIN=0\n' >> "$T/local.conf"
  mkdir -p "$T/home/lsk/ws/lsktest/BoxProj"
  # its command: sleep 3013.<this shell's pid>, which no other smoke running at the same time has (pgrep looks host-wide)
  printf '#!/bin/sh\necho GO\nexec sleep 3013.%s\n' "$$" > "$T/home/lsk/ws/lsktest/BoxProj/gradlew"
  J gradle BoxProj :app:assembleDebug > "$T/box-job.out" & BJ=$!
  for _ in $(seq 1 300); do grep -q '^GO' "$T/box-job.out" && break; sleep 0.2; done
  id="$(grep -oE '^ACK [0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+' "$T/box-job.out" | cut -d' ' -f2)"
  if [[ -n "$id" ]] && grep -q '^GO' "$T/box-job.out"; then
    t0=$(date +%s); J cancel "$id" >/dev/null; order=""
    for _ in $(seq 1 300); do
      if [[ ! -e "$T/home/lsk/locks/gradle.owner" ]]; then
        if pgrep -fx "sleep 3013[.]$$" >/dev/null; then order="lock free while the command ran"; else order=ok; fi
        break
      fi
      sleep 0.1
    done
    wait "$BJ"; rc=$?; dt=$(( $(date +%s) - t0 ))
    if [[ "$order" == ok && $rc == 1 ]] && grep -q "^RESULT $id aborted exit=130" "$T/box-job.out" && (( dt < 15 ))
    then echo "PASS box: cancel stops a quiet command, then frees the lock (${dt}s)"
    else echo "FAIL box: cancel (order: ${order:-lock never freed}, exit $rc, ${dt}s)"; tail -5 "$T/box-job.out" | sed 's/^/     /'; fails=$((fails + 1)); fi
  else
    echo "FAIL box: the test build never started"; tail -5 "$T/box-job.out" | sed 's/^/     /'; fails=$((fails + 1)); kill "$BJ" 2>/dev/null
  fi
  printf 'LSK_GRADLE_MAX_MIN=0\n' >> "$T/local.conf"      # the time cap, reached at once
  out="$(J gradle BoxProj :app:assembleDebug)"; rc=$?
  if [[ $rc == 1 && "$out" == *" aborted exit=124 "* ]] && ! pgrep -fx "sleep 3013[.]$$" >/dev/null
  then echo "PASS box: the time cap stops the command before the job ends"
  else echo "FAIL box: time cap (exit $rc, command $(pgrep -fx "sleep 3013[.]$$" >/dev/null && echo alive || echo gone))"; echo "$out" | tail -3 | sed 's/^/     /'; fails=$((fails + 1)); fi
  out="$(J box stop)"; st="$(J status)"
  if [[ "$out" == "box stopped"* && "$st" == *"your box: stopped"* ]] && ! pgrep -f "^/usr/bin/python3 -I [^ ]*lsk-boxd $T/" >/dev/null
  then echo "PASS box stop answers once the box has exited"
  else echo "FAIL box stop: '$out'; status: $(grep -o 'your box: [a-z]*' <<<"$st"); boxd $(pgrep -f "^/usr/bin/python3 -I [^ ]*lsk-boxd $T/" >/dev/null && echo alive || echo gone)"; fails=$((fails + 1)); fi
  # S-7: lsk-boxd's stdout is a pipe that lsk-logcap reads outside the box: code in the box that reopens it through /proc
  # floods only that pipe; box-<client>.log keeps LSK_LOG_MAX_MB
  cp "$T/lsk.conf.base" "$T/local.conf"; printf 'LSK_QUEUE_MIN=0\nLSK_LOG_MAX_MB=1\n' >> "$T/local.conf"
  mkdir -p "$T/home/lsk/ws/lsktest/FloodBox"
  cat > "$T/home/lsk/ws/lsktest/FloodBox/gradlew" <<'EOF'
#!/bin/sh
for p in /proc/[0-9]*; do case "$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)" in "/usr/bin/python3 -I "*lsk-boxd*) B="${p#/proc/}";; esac; done
echo "BOXD-OUT=$(readlink "/proc/$B/fd/1" | sed 's/:.*//')"
yes "a box that floods its log" | head -c 3000000 > "/proc/$B/fd/1"
echo BUILD SUCCESSFUL
EOF
  out="$(J gradle FloodBox :a:b)"; rc=$?
  boxd="$(pgrep -f "^/usr/bin/python3 -I [^ ]*lsk-boxd $T/" | head -1)"
  if [[ -n "$boxd" ]] && nsrec "$T/home/lsk/pidns/box-lsktest.json" "$boxd"
  then echo "PASS S-6: a box's PID namespace is recorded when it starts: bwrap's child, the namespace its lsk-boxd runs in"
  else echo "FAIL S-6: the box's namespace record: $(cat "$T/home/lsk/pidns/box-lsktest.json" 2>&1)"; fails=$((fails + 1)); fi
  J box stop >/dev/null
  for _ in $(seq 1 50); do pgrep -f "lsk-logcap $T/" >/dev/null || break; sleep 0.1; done
  sz="$(stat -c %s "$T/home/lsk/logs/box-lsktest.log")"
  if [[ $rc == 0 && "$out" == *BOXD-OUT=pipe* ]] && (( sz < 1100000 )) && grep -q "^dropped: " "$T/home/lsk/logs/box-lsktest.log"
  then echo "PASS S-7: the box's output is a pipe read outside it: a flood through /proc/<lsk-boxd>/fd/1 leaves its log at LSK_LOG_MAX_MB"
  else echo "FAIL S-7: box log flood (exit $rc, $(grep BOXD-OUT <<<"$out"), log $sz bytes)"; fails=$((fails + 1)); fi
  # S-6: a box that removes its own box.sock (its folder is its to write) gets no second box beside it, unrecorded: the
  # next start kills the recorded namespace through its first process, waits until it is gone, then records the new one
  stamp() { python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); print(d["pid"], d["ticks"])' "$1"; }
  ticks_of() { python3 -I -c 'import sys
try: s = open(f"/proc/{sys.argv[1]}/stat").read(); print(s[s.rindex(")") + 2:].split()[19])
except OSError: print("gone")' "$1"; }
  mkdir -p "$T/home/lsk/ws/lsktest/QuickBox"; printf '#!/bin/sh\necho BUILD SUCCESSFUL\n' > "$T/home/lsk/ws/lsktest/QuickBox/gradlew"
  J gradle QuickBox :a:b >/dev/null                  # a box runs, its namespace recorded
  read -r opid oticks <<<"$(stamp "$T/home/lsk/pidns/box-lsktest.json")"
  rm -f "$T/home/lsk/box/lsktest/box.sock"
  out="$(J gradle QuickBox :a:b)"; rc=$?
  read -r npid nticks <<<"$(stamp "$T/home/lsk/pidns/box-lsktest.json")"
  nbox="$(pgrep -fc "^/usr/bin/python3 -I [^ ]*lsk-boxd $T/")"
  if [[ $rc == 0 && "$(ticks_of "$opid")" != "$oticks" && "$npid $nticks" != "$opid $oticks" && "$nbox" == 1 ]] \
     && grep -q "lsk-job BOX .*box lsktest: its namespace ran with no lsk-boxd answering (box.sock gone): killed before a new start" "$T/home/lsk/logs/errors.log"
  then echo "PASS S-6: a box that removed its box.sock is killed (its namespace) before a new one starts and is recorded"
  else echo "FAIL S-6: a box without box.sock (exit $rc, old $opid $oticks now $(ticks_of "$opid"), new $npid $nticks, boxes $nbox)"; fails=$((fails + 1)); fi
  # never a box without its record: one whose namespace cannot be recorded is stopped and the job refused
  J box stop >/dev/null
  HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" LSK_PEER=s6norec \
    python3 -I -B - "$JOB" "$T" <<'PY' || fails=$((fails + 1))
import importlib, importlib.machinery, importlib.util, subprocess, sys, time
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
entry = importlib.util.module_from_spec(spec); spec.loader.exec_module(entry)
box, jobio, settings = (importlib.import_module(f"lsk_job.{n}") for n in ("box", "jobio", "settings"))
T = sys.argv[2]
settings.WS.mkdir(parents=True, exist_ok=True); settings.BOX.mkdir(parents=True, exist_ok=True)
jobio.record_pidns = lambda *a, **k: False
try:
    box.box_start(); why = "started"
except jobio.Refuse as e:
    why = str(e)
time.sleep(0.5)
left = subprocess.run(["pgrep", "-f", f"lsk-boxd {settings.BOX}/"], capture_output=True, text=True).stdout.split()
ok = "could not record its PID namespace, so it was stopped" in why and not left and not box.box_alive()
print(("PASS " if ok else "FAIL ") + "S-6: a box whose PID namespace cannot be recorded is stopped, the job refused"
      + ("" if ok else f" ({why}; left: {left})"))
sys.exit(0 if ok else 1)
PY
  # S-6: where bwrap has --disable-userns, code in the box makes no user or PID namespace of its own
  mkdir -p "$T/home/lsk/ws/lsktest/NsProj"
  printf '#!/bin/sh\nif unshare -Urpf true 2>/dev/null; then echo NESTED=yes; else echo NESTED=no; fi\necho BUILD SUCCESSFUL\n' \
    > "$T/home/lsk/ws/lsktest/NsProj/gradlew"
  out="$(J gradle NsProj :a:b)"; rc=$?; st="$(J status)"
  if [[ "$st" == *"no namespaces of its own inside it"* ]]; then
    if [[ $rc == 0 && "$out" == *NESTED=no* ]]; then echo "PASS S-6: in a box (bwrap --disable-userns) unshare -Urpf fails"
    else echo "FAIL S-6: a namespace made in the box (exit $rc, $(grep NESTED <<<"$out"))"; fails=$((fails + 1)); fi
  else echo "SKIP S-6: this bubblewrap has no --disable-userns: $(grep -o 'sandbox: [^)]*' <<<"$st")"; fi
  J box stop >/dev/null
  # a JDK outside /usr and /opt (LSK_JAVA_HOME): the box mounts that folder read-only and Gradle gets it
  XJ="$T/xjdk/jdk-17"; mkdir -p "$XJ/bin"; printf 'JAVA_VERSION="17.0.9"\n' > "$XJ/release"; : > "$XJ/bin/javac"
  printf '#!/bin/sh\necho "openjdk version \\"17.0.9-lsktest\\""\n' > "$XJ/bin/java"; chmod +x "$XJ/bin/java"
  cp "$T/lsk.conf.base" "$T/local.conf"; printf 'LSK_QUEUE_MIN=0\nLSK_JAVA_HOME=%s\n' "$XJ" >> "$T/local.conf"
  mkdir -p "$T/home/lsk/ws/lsktest/JdkProj"
  printf '#!/bin/sh\necho "JH=$JAVA_HOME"; "$JAVA_HOME/bin/java" -version; java -version; touch "$JAVA_HOME/w" 2>/dev/null && echo WRITABLE; echo BUILD SUCCESSFUL\n' \
    > "$T/home/lsk/ws/lsktest/JdkProj/gradlew"
  out="$(J gradle JdkProj :a:b)"; rc=$?
  if [[ $rc == 0 && "$out" == *"JH=$XJ"* && "$(grep -c 'version "17.0.9-lsktest"' <<<"$out")" == 2 && "$out" != *WRITABLE* ]]
  then echo "PASS box: a JDK outside /usr and /opt is mounted read-only; JAVA_HOME and java are that JDK"
  else echo "FAIL box: LSK_JAVA_HOME (exit $rc)"; echo "$out" | tail -6 | sed 's/^/     /'; fails=$((fails + 1)); fi
  st="$(J status)"
  if [[ "$st" == *"java: openjdk version \"17.0.9-lsktest\"  (Gradle's launcher in the box: $XJ, mounted read-only)"* ]]
  then echo "PASS status: the java line names LSK_JAVA_HOME's JDK"; else echo "FAIL status java line: $(grep '^java:' <<<"$st")"; fails=$((fails + 1)); fi
  J box stop >/dev/null
  mkdir -p "$T/home/bin"; cp "$XJ/bin/java" "$T/home/bin/java"       # the test's own home, made to look like a JDK
  printf 'LSK_JAVA_HOME=%s\n' "$T/home" >> "$T/local.conf"
  out="$(J gradle JdkProj :a:b)"; rc=$?; rm -f "$T/home/bin/java"
  if [[ $rc == 2 && "$out" == *"a CLIENT's box must not see"* && "$out" != *BUILD* ]]
  then echo "PASS box: LSK_JAVA_HOME at the home folder is refused, no box started"
  else echo "FAIL box: LSK_JAVA_HOME at the home folder (exit $rc)"; echo "$out" | tail -3 | sed 's/^/     /'; fails=$((fails + 1)); fi
  J box stop >/dev/null
  # two builds of one CLIENT at once (two slots), its box stopped: one box starts, both builds pass
  cp "$T/lsk.conf.base" "$T/local.conf"; printf 'LSK_MAX_GRADLE=2\nLSK_GRADLE_MIN_MB=1\nLSK_QUEUE_MIN=1\n' >> "$T/local.conf"
  for p in BoxA BoxB; do
    mkdir -p "$T/home/lsk/ws/lsktest/$p"
    printf '#!/bin/sh\necho GO\nsleep 2\necho BUILD SUCCESSFUL\n' > "$T/home/lsk/ws/lsktest/$p/gradlew"
  done
  J gradle BoxA :a:b > "$T/boxa.out" & A=$!; J gradle BoxB :a:b > "$T/boxb.out" & B=$!
  # once a build runs (its box up, after the reach audit), while both run
  for _ in $(seq 150); do grep -qs '^GO' "$T/boxa.out" "$T/boxb.out" && break; sleep 0.1; done
  nbox="$(pgrep -fc "^/usr/bin/python3 -I [^ ]*lsk-boxd $T/")"   # bwrap's own two and lsk-logcap not counted
  wait "$A"; ra=$?; wait "$B"; rb=$?
  if [[ $ra == 0 && $rb == 0 && "$nbox" == 1 ]]; then echo "PASS box: two builds of one CLIENT at once share one box, both pass"
  else echo "FAIL box: two builds at once (exit $ra/$rb, boxes $nbox)"; tail -n 3 "$T/boxa.out" "$T/boxb.out" | sed 's/^/     /'; fails=$((fails + 1)); fi
  J box stop >/dev/null
  cp "$T/lsk.conf.base" "$T/local.conf"
else
  echo "SKIP box: cancel and box stop in a real box (no working bwrap here)"
fi

# ---- a network of their own (LSK_NETWORK=own, S-1 and S-3): the real lsk-netd, bwrap and lsk-emud around the fakes
if bwrap --bind / / --dev-bind /dev /dev --tmpfs /dev/bus --proc /proc --unshare-user --unshare-pid --unshare-net \
     --cap-add CAP_NET_BIND_SERVICE true 2>/dev/null; then
  cp "$T/lsk.conf.base" "$T/local.conf"; printf 'LSK_NETWORK=own\nLSK_QUEUE_MIN=0\n' >> "$T/local.conf"
  # a listener on this host's loopback: nothing in a box or AVD of its own network may reach it
  python3 -I -c 'import socket,sys,time; s=socket.socket(); s.bind(("127.0.0.1",0)); s.listen(); open(sys.argv[1],"w").write(str(s.getsockname()[1])); time.sleep(900)' \
    "$T/sdk/emulator/host.port" & HLP=$!
  for _ in $(seq 50); do [[ -s "$T/sdk/emulator/host.port" ]] && break; sleep 0.1; done; HP="$(cat "$T/sdk/emulator/host.port")"
  # in its view (S-10) the AVD's folder is all the fake emulator may write: its calls go there
  EC="$T/avdhome/localavd.avd/emulator.calls"; mkdir -p "$T/avdhome/localavd.avd"; : > "$EC"; : > "$T/sdk/platform-tools/adb.calls"
  printf 'hw.lcd.density=420\n' > "$T/avdhome/localavd.avd/config.ini"
  rm -f "$T/home/.android/adbkey" "$T/home/.android/adbkey.pub"        # this host has no adb key yet: made once
  mkdir -p "$T/home/lsk/emus"; : > "$T/home/lsk/emus/localavd.d.tmp"      # a version before's folder name: cleared
  out="$(SSH_AUTH_SOCK="$T/agent.sock" DBUS_SESSION_BUS_ADDRESS="unix:path=$T/bus" DISPLAY=:9 J avd start localavd)"; rc=$?
  st="$(cat "$T/home/lsk/emus/localavd.json" 2>/dev/null)"
  RD="$(python3 -I -c 'import json, os, sys; print(os.path.dirname(json.load(open(sys.argv[1]))["adb"]))' "$T/home/lsk/emus/localavd.json" 2>/dev/null)"
  if [[ $rc == 0 && "$out" == *"In a network of its own"* && "$out" =~ booted\ as\ emulator-[^$'\n']*\;\ network=ok($'\n'|$) \
        && "$RD" =~ ^$T/home/lsk/emus/localavd@[0-9a-f]{16}\.d$ && ! -e "$T/home/lsk/emus/localavd.d.tmp" \
        && "$st" == *'"adb_id": ['* && "$st" == *'"ctl_id": ['* && "$(stat -c %a "$RD")" == 500 && -S "$RD/adb.sock" && -S "$RD/ctl.sock" \
        && ! -e "$RD/ready" ]]
  then echo "PASS own network: avd start runs the AVD in a namespace of its own (a run folder named for this start, sealed by lsk-netd, its sockets recorded), network=ok (L-28)"
  else echo "FAIL own network: avd start (exit $rc): $(tail -3 <<<"$out")"; fails=$((fails + 1)); fi
  emud="$(pgrep -f "^/usr/bin/python3 -I [^ ]*lsk-emud $RD" | head -1)"
  if [[ -n "$emud" ]] && nsrec "$T/home/lsk/pidns/avd-localavd.json" "$emud"
  then echo "PASS S-6: an AVD's own PID namespace is recorded when it starts: the namespace its lsk-emud runs in"
  else echo "FAIL S-6: the AVD's namespace record: $(cat "$T/home/lsk/pidns/avd-localavd.json" 2>&1)"; fails=$((fails + 1)); fi
  if grep -q -- "-avd localavd .* -http-proxy http://127.0.0.1:3128 -dns-server 127.0.0.53" "$EC" \
     && grep -q "^HOSTREACH no" "$EC" && grep -Eq -- "-L localfilesystem:/proc/self/fd/[0-9]+ -s emulator-" "$T/sdk/platform-tools/adb.calls" \
     && grep -q "^FDSOCK yes" "$T/sdk/platform-tools/adb.calls" && ! grep -q "^FDSOCK no" "$T/sdk/platform-tools/adb.calls" \
     && ! grep -q -- "-L localfilesystem:$T" "$T/sdk/platform-tools/adb.calls" && ! grep -q start-server "$T/sdk/platform-tools/adb.calls"
  then echo "PASS own network: the emulator gets the filter's proxy and DNS, cannot reach this host, and Lanstoke's adb calls use its own server, given as the checked descriptor, never a path"
  else echo "FAIL own network: emulator or adb calls"; grep -E 'localavd|HOSTREACH' "$EC" | sed 's/^/     /'
       grep -E 'start-server|-L' "$T/sdk/platform-tools/adb.calls" | head -3 | sed 's/^/     /'; fails=$((fails + 1)); fi
  if grep -Eq -- "-L localfilesystem:/proc/self/fd/[0-9]+ -s emulator-[0-9]+ shell svc data disable$" "$T/sdk/platform-tools/adb.calls" \
     && ! grep -q "shell svc wifi" "$T/sdk/platform-tools/adb.calls"
  then echo "PASS L-28: an AVD of its own network gets its mobile data turned off after the boot, through its own adb server (Wi-Fi the default network: no Wi-Fi cycle)"
  else echo "FAIL L-28: own network mobile data: $(grep 'shell svc' "$T/sdk/platform-tools/adb.calls" | tr '\n' '|')"; fails=$((fails + 1)); fi
  envs="$(grep -m1 '^ENV ' "$EC")"
  if [[ -n "$envs" && "$envs" != *SSH_AUTH_SOCK* && "$envs" != *DBUS_SESSION_BUS_ADDRESS* && "$envs" != *DISPLAY* \
        && "$envs" != *LSK_* && "$envs" == *" ANDROID_AVD_HOME "* && "$envs" == *" XDG_RUNTIME_DIR "* ]]
  then echo "PASS S-10: the AVD's chain gets an environment of its own: no ssh agent, session bus or display of lsk-job's"
  else echo "FAIL S-10: the AVD chain's environment: $envs"; fails=$((fails + 1)); fi
  if grep -q "^CFGW read-only" "$EC" && ! grep -q "^CFGW writable" "$EC"
  then echo "PASS S-10: in a -read-only boot the AVD's config.ini is read-only in its view (what this host's own emulator reads later)"
  else echo "FAIL S-10: config.ini in the view: $(grep '^CFGW' "$EC")"; fails=$((fails + 1)); fi
  if grep -qx "CAPS CapInh:0000000000000000 CapPrm:0000000000000000 CapEff:0000000000000000 CapBnd:0000000000000000 CapAmb:0000000000000000 NoNewPrivs:1 " "$EC" \
     && ! grep "^CAPS" "$EC" | grep -qv "CapEff:0000000000000000" && grep -q "^MODEM no" "$EC" && ! grep -q "^MODEM ok" "$EC" \
     && [[ "$(grep 'namespace:' "$T/home/lsk/logs/net-avd-localavd.log" | tail -1)" == *" namespace: ports from 53 unprivileged" ]]
  then echo "PASS S-10: the AVD's chain holds no capability (every set empty, no_new_privs); its namespace, set up from outside, lets lsk-emud take port 53; by default no fd00::1 on lo (LSK_AVD_MOBILE_DATA off: the modem's ::1 does not resolve)"
  else echo "FAIL S-10: the chain's capabilities or namespace: $(grep -E '^(CAPS|MODEM)' "$EC" | sort -u | tr '\n' '|'); $(grep namespace "$T/home/lsk/logs/net-avd-localavd.log" | tail -1)"; fails=$((fails + 1)); fi
  # L-28: with LSK_AVD_MOBILE_DATA off no modem is wanted: its namespace has no fd00::1, so the modem does not connect
  # (the fake's line is in the emulator's log, as on a SERVER), and avd start says nothing of it (no modem=none, no
  # errors.log line); the same lookup in a namespace with lo alone fails here too
  if [[ "$out" != *"modem=none"* ]] && grep -q "Unable to connect character device modem" "$T/home/lsk/logs/emu-localavd.log" \
     && ! grep -q "modem did not connect at start" "$T/home/lsk/logs/errors.log" \
     && unshare -Urn true 2>/dev/null && ! unshare -Urn python3 -I -c 'import socket; socket.getaddrinfo("::1", 5554, socket.AF_INET6, 0, 0, socket.AI_CANONNAME | socket.AI_ADDRCONFIG | socket.AI_V4MAPPED)' 2>/dev/null
  then echo "PASS L-28: an AVD of its own network, LSK_AVD_MOBILE_DATA off: no modem wanted, none said (no modem=none, no errors.log line), though its log names it"
  else echo "FAIL L-28: own network modem: $(grep -o 'network=[a-z]*\( modem=none\)\?' <<<"$out") | $(grep -c 'character device modem' "$T/home/lsk/logs/emu-localavd.log") log lines | $(grep -c 'modem did not connect at start' "$T/home/lsk/logs/errors.log") errors.log lines"; fails=$((fails + 1)); fi
  if grep -q "^FD1 pipe:" "$EC" && grep -q "lsk-emud: adb server on .*relays up" "$T/home/lsk/logs/emu-localavd.log"
  then echo "PASS S-7: the AVD's chain writes its log through a pipe lsk-logcap reads outside the view, never the file itself"
  else echo "FAIL S-7: the AVD chain's log: $(grep '^FD1' "$EC")"; fails=$((fails + 1)); fi
  if grep -q "^EMU5037 host:version -> OKAY" "$EC" && grep -q "^EMU5037 host:emulator:[0-9]* -> FAIL0007unknown" "$EC" \
     && grep -q "^EMU5037 host:forward:localfilesystem:/tmp/x;tcp:1 -> FAIL.*lsk-emud: only the emulator's own" "$EC" \
     && grep -q "^EMU5037 host-serial:emulator-5554:reverse:forward.* -> FAIL.*lsk-emud" "$EC"
  then echo "PASS S-10: in the AVD's namespace 127.0.0.1:5037 passes the emulator's own requests only: no forward or reverse"
  else echo "FAIL S-10: lsk-emud's 5037 relay:"; grep '^EMU5037' "$EC" | sed 's/^/     /'; fails=$((fails + 1)); fi
  if grep -q "^ADB keygen $T/home/.android/adbkey$" "$T/sdk/platform-tools/adb.calls" && [[ -s "$T/home/.android/adbkey" ]] \
     && grep -q '"ok": true' "$T/home/lsk/reach.json"
  then echo "PASS S-10: this host's adb key is made once when missing; the AVD's view passed its reach audit"
  else echo "FAIL S-10: adb key or audit: $(grep keygen "$T/sdk/platform-tools/adb.calls") $(cat "$T/home/lsk/reach.json" 2>&1)"; fails=$((fails + 1)); fi
  check "S-10: status shows the reach barrier on, and the last audit" 0 "reach barrier: on (a box, and an AVD's emulator" status
  check "own network: status shows it, and the AVD's network" 0 "network=own" status
  check "own network: status names the setting"  0 "network: own (LSK_NETWORK): each box and AVD started from now on" status
  out="$(J device localavd finger 1)"; rc=$?
  if [[ $rc == 0 ]] && grep -q "^CONSOLE finger touch 1" "$EC" && grep -q "^CONSOLE finger remove" "$EC"
  then echo "PASS own network: finger goes to the console inside the namespace (lsk-emud's control socket)"
  else echo "FAIL own network: finger (exit $rc): $out"; fails=$((fails + 1)); fi
  chmod 0700 "$RD"
  check "own network: no adb call while the AVD's own server is not ready" 2 "its own adb server is not ready" device localavd screenshot
  chmod 0500 "$RD"
  # test: the box (a network of its own) reaches this AVD's own adb server through the job's bridge, nothing of this host
  mkdir -p "$T/home/lsk/ws/lsktest/NetProj"
  cat > "$T/home/lsk/ws/lsktest/NetProj/gradlew" <<'EOF'
#!/bin/sh
echo "PROXYENV $https_proxy"
grep -q '^systemProp.https.proxyHost=127.0.0.1' "$GRADLE_USER_HOME/gradle.properties" && echo "PROPS ok"
python3 -I - "$HOSTPORT" <<'PY'
import socket, sys
try:
    s = socket.create_connection(("127.0.0.1", 5037), timeout=3); s.sendall(b"000chost:version"); print("ADB", s.recv(4).decode() or "closed")
except OSError as e:
    print("ADB", "no", type(e).__name__)
print("HOST", "yes" if socket.socket().connect_ex(("127.0.0.1", int(sys.argv[1]))) == 0 else "no")
s = socket.create_connection(("127.0.0.1", 3128), timeout=5); s.sendall(b"CONNECT 127.0.0.1:5037 HTTP/1.1\r\n\r\n")
print("PROXY", s.recv(64).decode().split("\r\n")[0])
PY
echo BUILD SUCCESSFUL
EOF
  out="$(J test NetProj localavd "env=HOSTPORT=$HP")"; rc=$?
  if [[ $rc == 0 && "$out" == *"PROXYENV http://127.0.0.1:3128"* && "$out" == *"PROPS ok"* && "$out" == *"ADB OKAY"* \
        && "$out" == *"HOST no"* && "$out" == *"PROXY HTTP/1.1 403 Forbidden"* && "$out" == *"network of its own"* ]] \
     && [[ ! -e "$T/home/lsk/box/lsktest/adb.sock" ]] && grep -q "REFUSED 127.0.0.1:5037" "$T/home/lsk/logs/net-box-lsktest.log"
  then echo "PASS own network: a test's box reaches its AVD's own adb server through the job's bridge, not this host; the filter refuses this host"
  else echo "FAIL own network: test (exit $rc)"; grep -E 'PROXYENV|PROPS|ADB|HOST|PROXY|REFUSE|box for' <<<"$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
  out="$(J gradle NetProj :a:b "env=HOSTPORT=$HP")"
  [[ "$out" == *"ADB closed"* || "$out" == *"ADB no"* ]] && echo "PASS own network: a plain gradle job's box finds no adb server (no test, no bridge)" \
    || { echo "FAIL own network: adb in a plain gradle job: $(grep ADB <<<"$out")"; fails=$((fails + 1)); }
  check "own network: env= never sets the proxy" 2 "env HTTPS_PROXY not allowed" gradle NetProj :a:b env=HTTPS_PROXY=http://x:1
  # a box on this host's network that cannot restart (another build of this CLIENT runs in it): a test on an AVD
  # of its own network is refused, never run against this host's adb server
  printf 'LSK_MAX_GRADLE=2\nLSK_GRADLE_MIN_MB=1\n' >> "$T/local.conf"
  mkdir -p "$T/home/lsk/ws/lsktest/SlowProj"; printf '#!/bin/sh\necho SLOWGO\nsleep 6\necho BUILD SUCCESSFUL\n' > "$T/home/lsk/ws/lsktest/SlowProj/gradlew"
  J gradle SlowProj :a > "$T/slow.out" & SLOW=$!
  for _ in $(seq 100); do grep -q '^SLOWGO' "$T/slow.out" && break; sleep 0.1; done
  printf 'shared' > "$T/home/lsk/boxnet/lsktest.mode"
  out="$(J test NetProj localavd "env=HOSTPORT=$HP")"; rc=$?
  wait "$SLOW"; printf 'own' > "$T/home/lsk/boxnet/lsktest.mode"
  if [[ $rc == 2 && "$out" == *"it changes when it next starts"* && "$out" == *"your box runs on this host's network and the AVD as emulator-"*"on a network of its own: a test cannot cross them"* ]]
  then echo "PASS own network: a box that cannot restart keeps its network, and a test across the two is refused"
  else echo "FAIL own network: test across networks (exit $rc): $(grep -E 'REFUSE|box|ADB' <<<"$out" | tr '\n' '|')"; fails=$((fails + 1)); fi
  # a box on this host's network (started before LSK_NETWORK=own) restarts at the next job, then has the proxy
  printf 'shared' > "$T/home/lsk/boxnet/lsktest.mode"
  mkdir -p "$T/home/lsk/ws/lsktest/EnvOnly"; printf '#!/bin/sh\necho "PROXYENV=${https_proxy:-none}"\n' > "$T/home/lsk/ws/lsktest/EnvOnly/gradlew"
  out="$(J gradle EnvOnly :a)"
  if [[ "$out" == *"your box ran on this host's network"*"restarting it"* && "$out" == *"PROXYENV=http://127.0.0.1:3128"* \
        && "$(cat "$T/home/lsk/boxnet/lsktest.mode")" == own && ! -e "$T/home/lsk/box/lsktest/net.mode" ]]
  then echo "PASS own network: a box on this host's network restarts at the next job, which gets the proxy"
  else echo "FAIL own network: box restart for the network: $(grep -E 'box|PROXYENV' <<<"$out" | tr '\n' '|')"; fails=$((fails + 1)); fi
  printf 'LSK_NETWORK=shared\n' >> "$T/local.conf"
  check "own network: an AVD in a network of its own while LSK_NETWORK=shared: test refused, the fix named" 2 \
    "avd localavd runs on a network of its own (started before LSK_NETWORK=shared took effect" test NetProj localavd
  printf 'LSK_NETWORK=own\n' >> "$T/local.conf"
  out="$(J avd stop localavd)"; rc=$?; sleep 1
  if [[ $rc == 0 ]] && grep -q "^CONSOLE kill" "$EC" && [[ ! -e "$RD" ]] \
     && ! pgrep -f "$T/home/lsk/emus/localavd@" >/dev/null && grep -q "network down" "$T/home/lsk/logs/net-avd-localavd.log"
  then echo "PASS own network: avd stop sends kill on the console inside; the namespace, its adb server and lsk-netd are gone"
  else echo "FAIL own network: avd stop (exit $rc): $out; left: $(pgrep -af "$T/home/lsk/emus/localavd@" | head -2)"; fails=$((fails + 1)); fi
  # L-28: LSK_AVD_MOBILE_DATA=on: the namespace gets fd00::1 on lo (lsk-netd --lo6), so the modem's ::1 resolves and
  # it connects; no modem=none, no errors.log line
  printf 'LSK_AVD_MOBILE_DATA=on\n' >> "$T/local.conf"; : > "$EC"
  n_emu="$(grep -c "Unable to connect character device modem" "$T/home/lsk/logs/emu-localavd.log")"
  n_adb="$(wc -l < "$T/sdk/platform-tools/adb.calls")"
  out="$(J avd start localavd)"; rc=$?
  if [[ $rc == 0 && "$out" =~ booted\ as\ emulator-[^$'\n']*\;\ network=ok($'\n'|$) ]] && grep -q "^MODEM ok" "$EC" && ! grep -q "^MODEM no" "$EC" \
     && [[ "$(grep 'namespace:' "$T/home/lsk/logs/net-avd-localavd.log" | tail -1)" == *" namespace: fd00::1/128 on lo, ports from 53 unprivileged" ]] \
     && [[ "$(grep -c "Unable to connect character device modem" "$T/home/lsk/logs/emu-localavd.log")" == "$n_emu" ]] \
     && ! grep -q "modem did not connect at start" "$T/home/lsk/logs/errors.log" && ! tail -n "+$((n_adb + 1))" "$T/sdk/platform-tools/adb.calls" | grep -q "shell svc data disable"
  then echo "PASS L-28: own network, LSK_AVD_MOBILE_DATA=on: fd00::1 on the namespace's lo (lsk-netd --lo6), the modem resolves ::1 and connects (no modem=none)"
  else echo "FAIL L-28: own network, LSK_AVD_MOBILE_DATA=on (exit $rc): $(grep 'booted as' <<<"$out") | $(grep -E '^MODEM' "$EC" | sort -u | tr '\n' '|') $(grep namespace "$T/home/lsk/logs/net-avd-localavd.log" | tail -1)"; fails=$((fails + 1)); fi
  J avd stop localavd >/dev/null; sleep 1
  printf 'LSK_AVD_MOBILE_DATA=off\n' >> "$T/local.conf"
  # config.ini with another name (a hard link a writable boot could have made) or a link: never started
  ln "$T/avdhome/localavd.avd/config.ini" "$T/avdhome/localavd.avd/cfglink"
  out1="$(J avd start localavd)"; rc1=$?; rm -f "$T/avdhome/localavd.avd/cfglink"
  mv "$T/avdhome/localavd.avd/config.ini" "$T/avdhome/cfg.real"; ln -s "$T/avdhome/cfg.real" "$T/avdhome/localavd.avd/config.ini"
  out2="$(J avd start localavd)"; rc2=$?; rm -f "$T/avdhome/localavd.avd/config.ini" "$T/avdhome/cfg.real"
  if [[ $rc1 == 2 && $rc2 == 2 && "$out1$out2" == *"its config.ini is a link, or has another name"* && "$out2" == *"its config.ini is a link"* \
        && ! -e "$T/home/lsk/emus/localavd.json" ]] && ! ls -d "$T/home/lsk/emus/localavd@"* >/dev/null 2>&1 \
        && grep -q "config.ini is a file with 2 names (hard links): not started" "$T/home/lsk/logs/errors.log"
  then echo "PASS S-10: an AVD whose config.ini has another name (a hard link) or is a link is not started (errors.log says which)"
  else echo "FAIL S-10: config.ini with another name (exit $rc1/$rc2): $(tail -1 <<<"$out1") | $(tail -1 <<<"$out2")"; fails=$((fails + 1)); fi
  # never an AVD without its PID namespace's record: one whose namespace cannot be recorded is stopped and refused
  HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
    LSK_PEER=lsktest python3 -I -B - "$JOB" "$T" <<'PY' || fails=$((fails + 1))
import importlib, importlib.machinery, importlib.util, subprocess, sys, time
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
entry = importlib.util.module_from_spec(spec); spec.loader.exec_module(entry)
emu, jobio, settings = (importlib.import_module(f"lsk_job.{n}") for n in ("emu", "jobio", "settings"))
jobio.record_pidns = lambda *a, **k: False
try:
    emu.emu_start("localavd"); why = "started"
except jobio.Refuse as e:
    why = str(e)
time.sleep(0.5)
left = subprocess.run(["pgrep", "-f", f"{settings.EMUS}/localavd@"], capture_output=True, text=True).stdout.split()
errors = (settings.LOGS / "errors.log").read_text()
ok = ("its PID namespace could not be recorded, so it was stopped" in why and not left
      and not (settings.EMUS / "localavd.json").exists() and not list(settings.EMUS.glob("localavd@*"))
      and "lsk-job AVD peer=lsktest" in errors and "avd localavd: its PID namespace could not be recorded" in errors)
print(("PASS " if ok else "FAIL ") + "S-6: an AVD whose PID namespace cannot be recorded is stopped, its run folder gone, "
      "the start refused" + ("" if ok else f" ({why}; left: {left})"))
sys.exit(0 if ok else 1)
PY
  # lsk-job writes the box's gradle.properties from outside, as this host's user: a link the box put at the file
  # or at its folder is replaced, never followed
  J box stop >/dev/null
  G="$T/home/lsk/box/lsktest/home/.gradle"; echo keep > "$T/sentinel"; mkdir -p "$T/outside"; echo keep > "$T/outside/gradle.properties"
  rm -f "$G/gradle.properties"; ln -s "$T/sentinel" "$G/gradle.properties"
  J gradle EnvOnly :a >/dev/null; J box stop >/dev/null
  if [[ "$(cat "$T/sentinel")" == keep && -f "$G/gradle.properties" && ! -L "$G/gradle.properties" ]] && grep -q '^org.gradle.daemon=true' "$G/gradle.properties"
  then echo "PASS box: a link at gradle.properties is replaced, its target untouched"
  else echo "FAIL box: gradle.properties link (sentinel: $(head -1 "$T/sentinel"))"; fails=$((fails + 1)); fi
  rm -rf "$G"; ln -s "$T/outside" "$G"
  J gradle EnvOnly :a >/dev/null; J box stop >/dev/null
  if [[ "$(cat "$T/outside/gradle.properties")" == keep && -d "$G" && ! -L "$G" && -f "$G/gradle.properties" ]]
  then echo "PASS box: a link at the box's .gradle folder is replaced by a folder, the folder it named untouched"
  else echo "FAIL box: .gradle link (outside: $(head -1 "$T/outside/gradle.properties"))"; fails=$((fails + 1)); fi
  # L-38: in the real box of its own network, a JVM given the system properties the init script names (as Gradle gives
  # them to a Test task's JVM: this gradlew stands in for Gradle) goes through lsk-netd, loopback direct
  mkdir -p "$T/home/lsk/ws/lsktest/JvmProj"
  cat > "$T/home/lsk/ws/lsktest/JvmProj/gradlew" <<'EOF'
#!/bin/sh
I="$GRADLE_USER_HOME/init.d/lsk-test-proxy.gradle"
grep -q 'tasks.withType(Test).configureEach' "$I" && echo "INIT ok"
props="$(sed -nE "s/^ *'([A-Za-z.]+)': '([^']*)',?$/-D\1=\2/p" "$I")"
jc=""; for c in "$JAVA_HOME/bin/javac" /usr/lib/jvm/*/bin/javac; do [ -x "$c" ] && { jc="$c"; break; }; done
[ -n "$jc" ] || { echo "PROBE no javac"; exit 0; }
mkdir -p /tmp/lsk-probe
cat > /tmp/lsk-probe/Probe.java <<'J'
import java.net.*;
public class Probe {
  public static void main(String[] a) throws Exception {
    ProxySelector ps = ProxySelector.getDefault();
    System.out.println("SELECT " + ps.select(new URI("https://repo1.maven.org/")) + " " + ps.select(new URI("http://127.0.0.1:5037/")));
    System.out.println("DIRECT " + ps.select(new URI("http://[::1]:5037/")) + ps.select(new URI("http://127.0.0.2:8080/"))
        + ps.select(new URI("http://localhost:8080/")) + ps.select(new URI("http://lsk-box-lsktest:8080/")));
    System.out.println("ROBOLECTRIC " + System.getProperty("robolectric.dependency.proxy.host") + ":"
        + System.getProperty("robolectric.dependency.proxy.port"));
    try {
      URLConnection c = new URL("https://192.0.2.1/").openConnection(); c.setConnectTimeout(5000); c.setReadTimeout(5000);
      c.connect(); System.out.println("FETCH connected");
    } catch (Exception e) { System.out.println("FETCH " + e.getMessage()); }
  }
}
J
set -f                     # the values hold * and [: never a file name pattern
"$jc" -d /tmp/lsk-probe /tmp/lsk-probe/Probe.java && "$(dirname "$jc")/java" $props -cp /tmp/lsk-probe Probe
echo BUILD SUCCESSFUL
EOF
  out="$(J gradle JvmProj :a:test)"; rc=$?
  if [[ "$out" == *"PROBE no javac"* ]]; then echo "SKIP L-38: the JVM probe in the box (no javac here)"
  elif [[ $rc == 0 && "$out" == *"INIT ok"* && "$out" == *"SELECT [HTTP @ "*"3128] [DIRECT]"* && "$out" == *"ROBOLECTRIC 127.0.0.1:3128"* \
          && "$out" == *"DIRECT [DIRECT][DIRECT][DIRECT][DIRECT]"* \
          && "$out" == *"FETCH "*"403 Forbidden"* ]] && grep -q "REFUSED 192.0.2.1:443" "$T/home/lsk/logs/net-box-lsktest.log"
  then echo "PASS L-38: in a box of its own network a JVM with the init script's properties goes through lsk-netd, loopback direct"
  else echo "FAIL L-38: the JVM probe in the box (exit $rc)"; grep -E 'INIT|SELECT|DIRECT|ROBOLECTRIC|FETCH|PROBE|error' <<<"$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
  J box stop >/dev/null; printf 'LSK_NETWORK=shared\n' >> "$T/local.conf"
  J gradle EnvOnly :a >/dev/null; J box stop >/dev/null
  if [[ -f "$G/init.d/lsk-test-proxy.gradle" ]] && ! grep -q proxyHost "$G/init.d/lsk-test-proxy.gradle" && ! grep -q '^systemProp' "$G/gradle.properties"
  then echo "PASS L-38: a box started on this host's network: the init script sets nothing, gradle.properties no proxy"
  else echo "FAIL L-38: the init script of a box on this host's network: $(grep -c proxyHost "$G/init.d/lsk-test-proxy.gradle" 2>&1)"; fails=$((fails + 1)); fi
  kill "$HLP" 2>/dev/null
  cp "$T/lsk.conf.base" "$T/local.conf"
else
  echo "SKIP own network: no bwrap with a user namespace here"
fi

# lsk-ssh-gate with a real rsync and rrsync: a project push that ends well is dated, since the folder
# keeps the CLIENT's own times; downloads and uploads to _in/ are not.
if command -v rsync >/dev/null && [[ -x /usr/bin/rrsync ]]; then
  port="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
  python3 -I -c 'import sys, http.server as h
class P(h.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"PONG")
    def log_message(self, *a): pass
h.HTTPServer(("127.0.0.1", int(sys.argv[1])), P).serve_forever()' "$port" & PINGPID=$!
  cat > "$T/gate-ssh" <<EOF
#!/usr/bin/env bash
# stands in for ssh + sshd: the remote command reaches the gate as SSH_ORIGINAL_COMMAND
while [[ \$# -gt 0 && "\$1" != rsync ]]; do shift; done
SSH_ORIGINAL_COMMAND="\$*" SSH_CLIENT="10.0.0.9 5000 22" exec python3 -I "$(dirname "$JOB")/lsk-ssh-gate" lsktest
EOF
  chmod +x "$T/gate-ssh"
  mkdir -p "$T/src/GateProj" "$T/down"; echo x > "$T/src/GateProj/gradlew"; touch -d 2020-01-01 "$T/src/GateProj"
  sleep 0.5
  G() { HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" LSK_PORT="$port" rsync -a -e "$T/gate-ssh" "$@" 2>&1; }
  out="$(G --delete "$T/src/GateProj/" x:GateProj/)"; rc=$?
  if [[ $rc == 0 && -f "$T/home/lsk/ws/lsktest/GateProj/gradlew" && -f "$T/home/lsk/pushed/lsktest/GateProj" ]]
  then echo "PASS gate: a project push goes through rrsync and is dated"
  else echo "FAIL gate: project push (exit $rc): $out"; fails=$((fails + 1)); fi
  check "projects: the push time, not the CLIENT's folder date" 0 "GateProj  (pushed $(date +%Y-%m-%d)" projects
  check "projects: a project pushed before dating says so"     0 "GProj  (push time unknown" projects
  G "$T/src/GateProj/gradlew" x:_in/ >/dev/null; G x:GateProj/gradlew "$T/down/" >/dev/null
  if [[ -f "$T/down/gradlew" && "$(ls "$T/home/lsk/pushed/lsktest")" == GateProj ]]
  then echo "PASS gate: a download and an upload to _in/ are not dated"
  else echo "FAIL gate: stamps after download/_in: $(ls "$T/home/lsk/pushed/lsktest")"; fails=$((fails + 1)); fi
else
  echo "SKIP gate: real rsync push (no rsync or /usr/bin/rrsync here)"
fi

# L-12: a stopped server gives DOWN (exit 3) saying how it ended; the server logs why it stops
dport="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
GD() { SSH_ORIGINAL_COMMAND="$1" SSH_CLIENT="10.0.0.9 5000 22" HOME="$T/home" LSK_HOME="$T/dhome" \
       LSK_CONF="$T/none.conf" LSK_PORT="$dport" python3 -I "$(dirname "$JOB")/lsk-ssh-gate" lsktest 2>&1; }
mkdir -p "$T/dhome/logs"; rm -f "$T/dhome/server.pid"
out="$(GD ping)"; rc=$?
if [[ $rc == 3 && "$out" == "DOWN lsk-server is not running on this host: it was stopped"* ]]
then echo "PASS gate: a stopped server gives DOWN, exit 3"; else echo "FAIL gate down (exit $rc): $out"; fails=$((fails + 1)); fi
sh -c 'exit 0' & dead=$!; wait "$dead"; echo "$dead" > "$T/dhome/server.pid"
out="$(GD "rsync --server -logDtpre.iLsfxCIvu . P/")"; rc=$?
if [[ $rc == 3 && "$out" == *"ended without lsk-server.sh stop"* ]]
then echo "PASS gate: a server that ended without stop is named so (rsync too)"; else echo "FAIL gate down, pid left (exit $rc): $out"; fails=$((fails + 1)); fi
# server.pid naming an lsk-server process that lives but has no token yet: running but did not answer, never "not
# running", with why and its errno; a pid that another program took again: it ended
python3 -I -c 'import time; time.sleep(60)' lsk-server.py & LIVE=$!
echo "$LIVE" > "$T/dhome/server.pid"; out="$(GD ping)"; rc=$?
echo "$$" > "$T/dhome/server.pid"; out2="$(GD ping)"; rc2=$?
kill "$LIVE"; wait "$LIVE" 2>/dev/null
if [[ $rc == 3 && "$out" == "DOWN lsk-server is running but did not answer: its token ~/lsk/server.token cannot be read: No such file or directory (ENOENT) (its process $LIVE)."*"errors.log on the SERVER"* \
      && $rc2 == 3 && "$out2" == *"ended without lsk-server.sh stop"* ]] \
   && grep -q "lsk-ssh-gate DOWN .*request='ping': DOWN lsk-server is running but did not answer: its token .* (ENOENT)" "$T/dhome/logs/errors.log"
then echo "PASS gate: an lsk-server that lives but did not answer: DOWN running, why and errno, logged; a pid taken again: ended"
else echo "FAIL gate down, live (exit $rc/$rc2): $out | $out2"; fails=$((fails + 1)); fi
rm -f "$T/dhome/server.pid"
LSK_HOME="$T/dhome" LSK_PORT="$dport" python3 -I "$(dirname "$JOB")/lsk-server.py" >/dev/null 2>&1 & SRV=$!
for _ in $(seq 50); do GD ping 2>/dev/null | grep -q PONG && break; sleep 0.1; done
python3 -I -c 'import http.client, sys; c = http.client.HTTPConnection("127.0.0.1", int(sys.argv[1]), timeout=5)
c.request("POST", "/job", "{}", {"Authorization": "Bearer wrong"}); c.getresponse().read()' "$dport" 2>/dev/null
kill -HUP "$SRV"; sleep 0.3; kill -TERM "$SRV"; wait "$SRV"
if grep -q "SIGHUP received: ignored" "$T/dhome/logs/server.log" && grep -q "stopping on SIGTERM" "$T/dhome/logs/server.log" \
   && tail -n 1 "$T/dhome/logs/server.log" | grep -q "stopped$"
then echo "PASS server: logs SIGHUP (ignored) and why it stops"; else echo "FAIL server stop log: $(tail -n 4 "$T/dhome/logs/server.log")"; fails=$((fails + 1)); fi

# errors.log: every refusal, failure and crash, with the caller and the job's words, for fixing later
E="$T/home/lsk/logs/errors.log"
if grep -q "lsk-job REFUSE peer=lsktest .*job='avd wipe localavd': avd localavd may not be changed by avd wipe" "$E"
then echo "PASS errors.log: a refusal, with the CLIENT and the job"; else echo "FAIL errors.log: no refusal entry"; fails=$((fails + 1)); fi
if grep -A40 "lsk-job FAIL peer=lsktest .*job='gradle TProj :app:assembleDebug': exit 1; job log" "$E" | grep -q "^    RESULT .* fail exit=1"
then echo "PASS errors.log: a failed job, with its job log and its last lines"; else echo "FAIL errors.log: no FAIL entry for TProj"; fails=$((fails + 1)); fi
printf 'LSK_MAX_EMUS=not-a-number\n' > "$T/crash.conf"
out="$(HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/crash.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I "$JOB" status 2>&1)"; rc=$?
if [[ $rc == 1 && "$out" == *"ERROR lsk-job failed: ValueError("*"the traceback is logged in"* ]] \
   && grep -A60 "lsk-job ERROR peer=lsktest .*job='status': lsk-job failed: ValueError" "$E" | grep -q "^    Traceback (most recent call last):"
then echo "PASS errors.log: a crash is reported in one line and logged with its traceback"
else echo "FAIL errors.log: crash (exit $rc): $(echo "$out" | tail -2)"; fails=$((fails + 1)); fi
if ! grep -vqE '^([0-9]{4}-[0-9]{2}-[0-9]{2} |    )' "$E"; then echo "PASS errors.log: every line is an entry or indented under one"
else echo "FAIL errors.log: a stray line: $(grep -vE '^([0-9]{4}-[0-9]{2}-[0-9]{2} |    )' "$E" | head -2)"; fails=$((fails + 1)); fi
if grep -q "lsk-ssh-gate DOWN peer='lsktest' ssh:10.0.0.9 request='ping': DOWN lsk-server is not running" "$T/dhome/logs/errors.log" \
   && grep -q "lsk-server DENY: bad or missing token" "$T/dhome/logs/errors.log"
then echo "PASS errors.log: the gate's DOWN and the server's DENY"
else echo "FAIL errors.log (gate/server): $(cat "$T/dhome/logs/errors.log" 2>&1 | tail -3)"; fails=$((fails + 1)); fi
mkdir -p "$T/biglog/logs"; head -c 6000000 /dev/zero | tr '\0' 'x' > "$T/biglog/logs/errors.log"
HOME="$T/home" LSK_HOME="$T/biglog" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I "$JOB" avd wipe nosuchavd >/dev/null 2>&1
if [[ "$(stat -c %s "$T/biglog/logs/errors.log.1")" -ge 6000000 && "$(cat "$T/biglog/logs/errors.log")" == *"REFUSE peer=lsktest"*"nosuchavd"* ]]
then echo "PASS errors.log: moved to errors.log.1 past 5 MB"; else echo "FAIL errors.log rotation"; fails=$((fails + 1)); fi
# M-12: errors mine|client: a CLIENT reads its own entries of errors.log, by the peer lsk-job wrote; mine: its session's
# label (the request's owner=<label>, as lsk-client.sh sends it). CLIENT A (lsktest, its session lblA): a refusal, a
# failed job and a crash; CLIENT B (errb): a refusal
JB() { HOME="$T/home" LSK_HOME="${JHOME:-$T/home/lsk}" LSK_CONF="${JCONF:-$T/local.conf}" ANDROID_HOME="$T/sdk" \
       ANDROID_AVD_HOME="$T/avdhome" LSK_PEER="${JPEER:-lsktest}" python3 -I "$JOB" "$@" 2>&1; }
JB avd owner=lblA wipe nosuchavd >/dev/null
JB device owner=lblA fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner class=a.B#m stage0=true >/dev/null
JCONF="$T/crash.conf" JB status owner=lblA >/dev/null
JPEER=errb JB avd wipe otheravd >/dev/null
out="$(JB errors owner=lblA mine)"; rc=$?
if [[ $rc == 0 && "$(wc -l <<< "$out")" == 3 && "$(sed -n 1p <<< "$out")" == *" ERROR status | lsk-job failed: ValueError("* \
      && "$(sed -n 2p <<< "$out")" =~ \ FAIL\ device\ fakeavd\ instrument\ .*\ \|\ exit\ 1\;\ job\ log\ job=[0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+$ \
      && "$(sed -n 3p <<< "$out")" == *" REFUSE avd wipe nosuchavd | "* && "$out" != *otheravd* && "$out" != *Traceback* \
      && "$out" != *"$T/"* && "$out" != *owner=* && -z "$(LC_ALL=C awk 'length($0) > 199' <<< "$out")" ]]
then echo "PASS M-12: errors mine: A's refusal, failed job and crash, newest first, one line each: no traceback, no path here, nothing of B's"
else echo "FAIL M-12: errors mine (exit $rc): $out"; fails=$((fails + 1)); fi
out="$(JPEER=errb JB errors client)"; rc=$?
[[ $rc == 0 && "$(wc -l <<< "$out")" == 1 && "$out" == *" REFUSE avd wipe otheravd | "* ]] \
  && echo "PASS M-12: errors client: B's one refusal, nothing of A's" || { echo "FAIL M-12: B's errors client (exit $rc): $out"; fails=$((fails + 1)); }
out="$(JB errors owner=lblA mine 2)"
[[ "$(wc -l <<< "$out")" == 2 && "$out" != *REFUSE* ]] && echo "PASS M-12: errors mine 2: the newest two" \
  || { echo "FAIL M-12: errors mine 2: $out"; fails=$((fails + 1)); }
ST='^errors 24h: yours ERROR ([0-9]+) FAIL ([0-9]+) REFUSE ([0-9]+); all CLIENTs ERROR ([0-9]+) FAIL ([0-9]+) REFUSE ([0-9]+) \(errors mine\|client\)$'
la="$(JB status | grep '^errors 24h: ')"; lb="$(JPEER=errb JB status | grep '^errors 24h: ')"
if [[ "$la" =~ $ST ]] && (( BASH_REMATCH[1] >= 1 && BASH_REMATCH[2] >= 1 && BASH_REMATCH[6] >= BASH_REMATCH[3] + 1 )) \
   && [[ "$lb" =~ $ST ]] && (( BASH_REMATCH[1] == 0 && BASH_REMATCH[2] == 0 && BASH_REMATCH[3] == 1 && BASH_REMATCH[6] >= 2 )) \
   && [[ "$la$lb" != *"$T/"* ]]
then echo "PASS M-12: status: errors of the last day by kind, the CLIENT's own and all CLIENTs', no path"
else echo "FAIL M-12: status's errors line: A: $la | B: $lb"; fails=$((fails + 1)); fi
# Privacy, on errors.log lines made by hand (CLIENT ca, its session lblA; CLIENT cb): a message holding peer=cb and a
# whole entry of cb after a ' | ' (as elog joins a message's lines), a forged entry of cb in an indented line under a
# traceback, a path under this host's home and under Lanstoke's home (here outside it), another line break (U+2028)
# before a forged entry, the gate's, lsk-server's and the reaper's entries, cb's entry with ca's label, an AVD note
# under ca naming cb's AVD, an entry older than a day, a refusal after an ACK (id=), a failed job (its log's id), jobs'
# own owner= word (no label)
EH="$T/errcraft"; mkdir -p "$EH/logs"; now="$(date '+%Y-%m-%d %H:%M:%S')"; old="$(date -d '-30 hours' '+%Y-%m-%d %H:%M:%S')"
{ printf '%s\n' "$now lsk-job REFUSE peer=ca who=ca@ssh:192.0.2.1 job='avd owner=lblA stop x': first peer=cb owner=lblB | $now lsk-job REFUSE peer=cb who= job='avd owner=lblB stop y': forged-after-bar" \
    "    $now lsk-job REFUSE peer=cb who= job='avd owner=lblB stop z': forged-in-detail" "    Traceback (most recent call last):" \
    "$now lsk-job ERROR peer=ca who= job='status owner=lblA': lsk-job failed: OSError('$T/home/secret/x') more"
  printf '%s lsk-job REFUSE peer=ca who= job=%s: a\xe2\x80\xa8%s lsk-job REFUSE peer=cb who= job=%s: forged-u2028\n' "$now" "'avd owner=lblA stop q'" "$now" "'avd stop q'"
  printf '%s\n' "$now lsk-ssh-gate REFUSE peer='cb' ssh:192.0.2.2 request='x': gate-refusal" \
    "$now lsk-server ERROR: cb@ssh:192.0.2.2 peer=cb server-entry" "$now lsk-job ERROR peer=_system who=reaper job='reap': reaper-error" \
    "$now lsk-job REFUSE peer=cb who= job='avd owner=lblA stop w': same-label-other-client" \
    "$now lsk-job AVD peer=ca who= job='avd owner=lblA list': avd bavd (emulator-5556, cb) exited" \
    "$old lsk-job REFUSE peer=ca who= job='avd owner=lblA stop o': an-old-one" \
    "$now lsk-job REFUSE peer=ca who= id=20261220-100000-gradle-42 job='gradle owner=lblA p :app:x': refused after its ACK" \
    "$now lsk-job FAIL peer=ca who= job='gradle owner=lblA p :app:y': exit 1; job log $EH/logs/20261220-100000-gradle-43.log" \
    "$now lsk-job REFUSE peer=ca who= job='jobs owner=lblA bad': jobs-own-owner-word"; } > "$EH/logs/errors.log"
outa="$(JHOME="$EH" JPEER=ca JB errors owner=lblA mine)"; ra=$?; outb="$(JHOME="$EH" JPEER=cb JB errors client)"; rb=$?
outl="$(JHOME="$EH" JPEER=cb JB errors owner=lblA mine)"; outo="$(JHOME="$EH" JPEER=ca JB errors owner=lblA mine since=48)"
if [[ $ra == 0 && "$(wc -l <<< "$outa")" == 5 && "$outa" == *" REFUSE avd stop x | first peer=cb owner=lblB"* \
      && "$outa" == *" ERROR status | lsk-job failed: OSError('"* && "$outa" == *" | refused after its ACK job=20261220-100000-gradle-42"* \
      && "$outa" == *" FAIL gradle p :app:y | exit 1; job log job=20261220-100000-gradle-43"* && "$outa" == *" | a?"*"forged-u2028"* \
      && "$outa" != *forged-after-bar* && "$outa" != *forged-in-detail* && "$outa" != *Traceback* && "$outa" != *"$T/"* \
      && "$outa" != *secret* && "$outa" != *same-label* && "$outa" != *bavd* && "$outa" != *an-old-one* && "$outa" != *jobs-own* \
      && "$outa" != *gate-refusal* && "$outa" != *server-entry* && "$outa" != *reaper-error* && "$outo" == *an-old-one* ]]
then echo "PASS M-12: errors.log made by hand: CLIENT ca's own entries only, each cut at a path here, a ' | ' or a traceback; an older one with since="
else echo "FAIL M-12: ca's errors from hand-made lines (exit $ra): $outa"; fails=$((fails + 1)); fi
if [[ $rb == 0 && "$outb" == *" REFUSE avd stop w | same-label-other-client" && "$(wc -l <<< "$outb")" == 1 && "$outl" == "$outb" ]]
then echo "PASS M-12: errors.log made by hand: CLIENT cb sees its one entry, never ca's (a forged one after a ' | ', in a traceback, after U+2028), the gate's or the reaper's"
else echo "FAIL M-12: cb's errors from hand-made lines (exit $rb): $outb | $outl"; fails=$((fails + 1)); fi
la="$(JHOME="$EH" JPEER=ca JB status | grep '^errors 24h: ')"
[[ "$la" == "errors 24h: yours ERROR 1 FAIL 1 REFUSE 4; all CLIENTs ERROR 1 FAIL 1 REFUSE 5 (errors mine|client)" ]] \
  && echo "PASS M-12: status counts only lsk-job's entries of CLIENTs, of the last day, by kind (not the reaper's, the gate's, an AVD note)" \
  || { echo "FAIL M-12: status's errors line from hand-made lines: $la"; fails=$((fails + 1)); }
# M-1's cap: 12 entries as wide as lsk-job writes them (the job's words cut at 300 characters, a long message, the widest
# job id): 10 lines, each within 200 bytes, together within 2,000
w300="gradle owner=lblW $(printf 'a%.0s' $(seq 1 120)) $(printf 'é%.0s' $(seq 1 160))"
for i in $(seq 10 21); do
  printf '%s\n' "$now lsk-job REFUSE peer=cw who=cw@ssh:192.0.2.3 id=20261220-1000$i-sdk-install-4194303 job='${w300:0:300}': $(printf 'ü%.0s' $(seq 1 400)) | second line"
done >> "$EH/logs/errors.log"
out="$(JHOME="$EH" JPEER=cw JB errors client)"
if [[ "$(wc -l <<< "$out")" == 10 && "$(LC_ALL=C wc -c <<< "$out")" -le 2000 && -z "$(LC_ALL=C awk 'length($0) > 199' <<< "$out")" \
      && "$(head -1 <<< "$out")" == *" job=20261220-100021-sdk-install-4194303" ]]
then echo "PASS M-12: M-1's cap: 10 of the widest entries, $(LC_ALL=C wc -c <<< "$out") bytes <= 2000, each line within 200, its job id whole"
else echo "FAIL M-12: the widest entries: $(wc -l <<< "$out") lines, $(LC_ALL=C wc -c <<< "$out") bytes: $(head -2 <<< "$out")"; fails=$((fails + 1)); fi
# words it refuses: no scope, mine with no label, n and since= out of their ranges or twice, another word
bad=""
for w in "" "mine" "client 0" "client 31" "client since=0" "client since=721" "client 5 6" "client since=2 since=3" "other" "client 5 since=2 x"; do
  # shellcheck disable=SC2086
  out="$(JHOME="$EH" JPEER=ca JB errors $w)"; rc=$?
  [[ $rc == 2 && "$out" == "REFUSE "* ]] || bad+=" [errors $w: exit $rc: $out]"
done
[[ -z "$bad" ]] && echo "PASS M-12: errors refuses no scope, mine with no label, n and since= out of range or twice, another word" \
  || { echo "FAIL M-12: not refused:$bad"; fails=$((fails + 1)); }
# the rotated log: an entry only in errors.log.1 (moved there past 5 MB) is found; when the two do not reach back to
# since=, the answer says how far they do (an older log may have gone), never "none in the last <hours> h" for what it
# no longer holds; a log never rotated holds all there was: nothing said
ER="$T/errrot"; mkdir -p "$ER/logs"; h2="$(date -d '-2 hours' '+%Y-%m-%d %H:%M:%S')"; h40="$(date -d '-40 hours' '+%Y-%m-%d %H:%M:%S')"
echo "$h40 lsk-job REFUSE peer=ca who= job='avd owner=lblA stop r1': rotated-one" > "$ER/logs/errors.log.1"
printf '%s\n' "$h2 lsk-job REFUSE peer=ca who= job='avd owner=lblA stop r2': recent-one" \
  "$now lsk-job REFUSE peer=cb who= job='avd stop r3': cb-new" > "$ER/logs/errors.log"
o1="$(JHOME="$ER" JPEER=ca JB errors owner=lblA mine since=720)"; o2="$(JHOME="$ER" JPEER=ca JB errors owner=lblA mine)"
o5="$(JHOME="$ER" JPEER=cc JB errors client since=720)"
mv "$ER/logs/errors.log.1" "$ER/logs/old.keep"
o3="$(JHOME="$ER" JPEER=ca JB errors owner=lblA mine since=48)"; o4="$(JHOME="$ER" JPEER=cc JB errors client since=48)"
if [[ "$(sed -n 1p <<<"$o1")" == *" REFUSE avd stop r2 | recent-one" && "$(sed -n 2p <<<"$o1")" == *" REFUSE avd stop r1 | rotated-one" \
      && "$(sed -n 3p <<<"$o1")" == "(errors.log reaches back to ${h40:5:11} only)" && "$(wc -l <<<"$o1")" == 3 \
      && "$o2" == *" REFUSE avd stop r2 | recent-one" && "$(wc -l <<<"$o2")" == 1 \
      && "$o5" == "no errors of yours since ${h40:5:11} (errors.log keeps nothing older)" \
      && "$o3" == *" REFUSE avd stop r2 | recent-one" && "$(wc -l <<<"$o3")" == 1 && "$o4" == "no errors of yours in the last 48 h" ]]
then echo "PASS M-12: errors reads errors.log.1 too; a rotated log that does not reach back to since= says how far it does"
else echo "FAIL M-12: the rotated log: $o1 | $o2 | $o5 | $o3 | $o4"; fails=$((fails + 1)); fi
# two logs over the 10 MB errors reads: the oldest entries are not read, and the answer says so, never that the log
# keeps nothing older (a 6 MB errors.log.1 whose first entry is ca's, a 5 MB errors.log of cb's, ca's newest last)
rm -f "$ER/logs/"*; python3 -I - "$ER/logs" <<'EOF'
import sys, time
def t(h): return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(time.time() - h * 3600))
with open(f"{sys.argv[1]}/errors.log.1", "w") as f:
    f.write(f"{t(100)} lsk-job REFUSE peer=ca who= job='avd owner=lblA stop old': not-read\n")
    f.writelines(f"{t(90 - i * 0.005)} lsk-job REFUSE peer=cb who= job='avd stop f': {'x' * 900}\n" for i in range(6500))
with open(f"{sys.argv[1]}/errors.log", "w") as f:
    f.writelines(f"{t(50 - i * 0.005)} lsk-job REFUSE peer=cb who= job='avd stop g': {'x' * 900}\n" for i in range(5500))
    f.write(f"{t(1)} lsk-job REFUSE peer=ca who= job='avd owner=lblA stop new': recent-one\n")
EOF
o1="$(JHOME="$ER" JPEER=ca JB errors owner=lblA mine since=720)"; o2="$(JHOME="$ER" JPEER=cc JB errors client since=720)"
if [[ "$(sed -n 1p <<<"$o1")" == *" REFUSE avd stop new | recent-one" && "$(wc -l <<<"$o1")" == 2 \
      && "$(sed -n 2p <<<"$o1")" == "(errors.log read back to "?????" "?????" only: older entries not read (10 MB))" \
      && "$o2" == "no errors of yours since "?????" "?????" (older entries not read (10 MB))" && "$o1$o2" != *not-read* ]]
then echo "PASS M-12: errors over 10 MB of logs: the oldest entries not read, and said so"
else echo "FAIL M-12: errors over 10 MB of logs: $o1 | $o2"; fails=$((fails + 1)); fi
rm -rf "$ER"

# avd start names why the emulator exited (BACKLOG L-13): an AVD made in Android Studio whose skin folder is gone
mkdir -p "$T/avdhome/skinavd.avd" "$T/sdk/skins/pixel_2_xl"
printf 'path=%s\n' "$T/avdhome/skinavd.avd" > "$T/avdhome/skinavd.ini"
printf 'image.sysdir.1=system-images/android-36/google_apis/x86_64/\nskin.name=pixel_2_xl\nskin.path=%s\n' "$T/gone/skins/pixel_2_xl" \
  > "$T/avdhome/skinavd.avd/config.ini"
echo "an earlier start: ERROR        | not this one" > "$T/home/lsk/logs/emu-skinavd.log"
seq 5554 2 5584 > "$T/sdk/platform-tools/adb.absent"
out="$(J avd start skinavd)"; rc=$?; rm -f "$T/sdk/platform-tools/adb.absent"
if [[ $rc == 2 && "$out" == *"avd skinavd did not start: the emulator exited (code 1): unknown skin name 'pixel_2_xl'. Its config.ini names the skin pixel_2_xl at $T/gone/skins/pixel_2_xl, which is not on $(hostname) ($T/sdk/skins/pixel_2_xl is: set skin.path to it in that config.ini). Only $(hostname)'s user can fix that AVD"*"Meanwhile use another AVD from avd list; log: "* \
      && "$out" != *"not this one"* && ! -e "$T/home/lsk/emus/skinavd.json" ]]
then echo "PASS avd start: an emulator that exits names its cause (a skin folder that is gone) and who fixes it"
else echo "FAIL avd start: emulator exit cause (exit $rc): $out"; fails=$((fails + 1)); fi
rm -rf "$T/avdhome/skinavd.avd" "$T/avdhome/skinavd.ini"
# L-14: an emulator that finds its AVD's lock held. With nothing running that AVD, Lanstoke removes the emulator's pid locks
# in its folder (logged) and starts it once more; never an empty flock file, a link, a file of other words, or a lock
# while an emulator runs that AVD outside Lanstoke
LK="lockavd$RUN"; L="$T/avdhome/$LK.avd"; mkdir -p "$L"; printf 'path=%s\n' "$L" > "$T/avdhome/$LK.ini"
printf 'image.sysdir.1=system-images/android-36/google_apis/x86_64/\n' > "$L/config.ini"
plant() { printf '5\0' > "$L/snapshot.lock.lock"; printf '7\0' > "$L/hardware-qemu.ini.lock"; }
plant; : > "$L/multiinstance.lock"; echo keep > "$T/victim.lock"; ln -s "$T/victim.lock" "$L/evil.lock"; echo hello > "$L/notes.lock"
cp "$T/local.conf" "$T/local.keep4"; printf 'LSK_HOLD=off\n' >> "$T/local.conf"
touch "$T/sdk/emulator/emulator.stay"
absent() { seq 5554 2 5584 > "$T/sdk/platform-tools/adb.absent"; }      # no port answers until an emulator runs
absent; out="$(J avd start "$LK")"; rc=$?
if [[ $rc == 0 && "$out" == *"nothing runs that AVD, so Lanstoke removed hardware-qemu.ini.lock, snapshot.lock.lock (logged in avd-changes.log) and starts it once more"* \
      && "$out" == *"avd $LK booted as "* && -e "$L/multiinstance.lock" && -L "$L/evil.lock" && -e "$L/notes.lock" \
      && "$(cat "$T/victim.lock")" == keep && ! -e "$L/snapshot.lock.lock" ]] \
   && grep -q "$LK stale emulator locks removed (avd start: the emulator found its lock held): hardware-qemu.ini.lock (pid 7, .*), snapshot.lock.lock (pid 5, " "$T/home/lsk/logs/avd-changes.log"
then echo "PASS avd start: a lock an earlier emulator left is removed (only the pid locks), logged, and the AVD boots"
else echo "FAIL avd start with a stale lock (exit $rc): $out"; ls -la "$L"; fails=$((fails + 1)); fi
# L-31: the booted line says whether the AVD settled (here at once, unless this host's own load is over its CPUs)
re="avd $LK booted as emulator-[0-9]+ in [0-9]+s, (settled after 0 s \(load [0-9.]+ on $NCPU cpus, the launcher in front\)|not settled after 0 s: load [0-9.]+ on $NCPU cpus; going on)"
if [[ "$out" =~ $re ]]; then echo "PASS L-31: avd start: the booted line says whether the AVD settled"
else echo "FAIL L-31: the booted line: $(grep 'booted as' <<< "$out")"; fails=$((fails + 1)); fi
if grep -q '"versions": {"webview": "124.0.6367.219", "gms": "24.26.32"}' "$T/home/lsk/emus/$LK.json" \
   && J avd list | grep -q "^$LK  running .*  webview=124.0.6367.219 gms=24.26.32\$"
then echo "PASS L-37: avd start reads the WebView and Play services versions once, at boot; avd list shows them"
else echo "FAIL L-37: versions at boot: $(cat "$T/home/lsk/emus/$LK.json")"; fails=$((fails + 1)); fi
J avd stop "$LK" >/dev/null
plant; absent; ( exec -a qemu-system-x86_64 python3 -I -c 'import time; time.sleep(30)' -avd "$LK" ) & QPID=$!
sleep 0.5
check "avd start: a lock held by an emulator outside Lanstoke is never removed" 2 \
  "The emulator found a lock in that AVD's folder held (L-14): Lanstoke removed nothing, since an emulator runs that AVD outside Lanstoke (pid $QPID): its lock is not stale; its lock files now: hardware-qemu.ini.lock (pid 7, " \
  avd start "$LK"
kill "$QPID" 2>/dev/null; wait "$QPID" 2>/dev/null
[[ -e "$L/snapshot.lock.lock" ]] && echo "PASS avd start: the outside emulator's locks stay" || { echo "FAIL avd start: removed a held lock"; fails=$((fails + 1)); }
touch "$T/sdk/emulator/lock.always"
check "avd start: a lock that does not go after its removal: refused, naming what was tried" 2 \
  "Lanstoke had removed hardware-qemu.ini.lock, snapshot.lock.lock, and it still did not start. Only $(hostname)'s user can look further" \
  avd start "$LK"
rm -f "$T/sdk/emulator/lock.always" "$T/sdk/emulator/emulator.stay" "$T/sdk/platform-tools/adb.absent"; cp "$T/local.keep4" "$T/local.conf"
rm -rf "$L" "$T/avdhome/$LK.ini"
# L-15: a -read-only boot closes a "not responding" dialog that has the focus; an instrumented run closes one that
# came up later. L-28: no app is disabled or stopped for it (disabling the image's setup app deleted the guest's
# only Wi-Fi network, which that app had created)
touch "$T/sdk/emulator/emulator.stay" "$T/sdk/platform-tools/adb.anr"
: > "$T/sdk/platform-tools/adb.calls"
check "avd start: the guest's network checked, then a 'not responding' dialog closed" 0 \
  "; network=ok; a 'not responding' dialog of com.android.systemui had the focus: closed (CLOSE_SYSTEM_DIALOGS, HOME)" \
  avd start localavd
if ! grep -q "disable-user\|force-stop\|googlesdksetup\| pm disable" "$T/sdk/platform-tools/adb.calls"
then echo "PASS L-28: avd start disables and stops no app (the setup app's Wi-Fi network stays)"
else echo "FAIL L-28: avd start touched an app: $(grep "disable\|force-stop\|sdksetup" "$T/sdk/platform-tools/adb.calls")"; fails=$((fails + 1)); fi
J avd stop localavd >/dev/null
# L-28: a name that does not resolve in the guest: said in the booted line, logged in errors.log; the AVD runs on (D-4)
touch "$T/sdk/platform-tools/adb.nodns"; rm -f "$T/sdk/platform-tools/adb.anr"
check "L-28: avd start, a name lookup that fails: network=none (name lookup failed), the AVD runs on" 0 \
  "; network=none (name lookup failed)" avd start localavd
if grep -q "lsk-job AVD peer=lsktest .*: avd localavd (emulator-5[0-9]*, lsktest) booted with no network: none (name lookup failed) (L-28)\$" \
     "$T/home/lsk/logs/errors.log" && [[ -e "$T/home/lsk/emus/localavd.json" ]]
then echo "PASS L-28: an AVD with no network is logged in errors.log, and it runs on"
else echo "FAIL L-28: no network: $(grep -c 'booted with no network' "$T/home/lsk/logs/errors.log") log lines"; fails=$((fails + 1)); fi
J avd stop localavd >/dev/null
# L-28: an emulator whose log of this start says its modem did not connect: modem=none, one errors.log line; the
# next start, whose log does not, says nothing of it
rm -f "$T/sdk/platform-tools/adb.nodns"; touch "$T/sdk/emulator/emulator.nomodem"
check "L-28: avd start, the emulator connected no modem: modem=none in the booted line" 0 \
  "; network=ok modem=none" avd start localavd
J avd stop localavd >/dev/null
rm -f "$T/sdk/emulator/emulator.nomodem"
out="$(J avd start localavd)"; rc=$?
if [[ $rc == 0 && "$out" =~ \;\ network=ok($'\n'|$) && "$out" != *"modem=none"* ]] \
   && [[ "$(grep -c "avd localavd (emulator-5[0-9]*, lsktest) the emulator's modem did not connect at start, so no cellular network, unless a retry connected it later: WARNING .*| Unable to connect character device modem: address resolution failed for ::1:54321: Name or service not known (L-28)\$" \
          "$T/home/lsk/logs/errors.log")" == 1 ]]
then echo "PASS L-28: no modem: one errors.log line with the emulator's own; only that start's log counts"
else echo "FAIL L-28: modem (exit $rc): $out | $(grep -c "modem did not connect at start" "$T/home/lsk/logs/errors.log") log lines"; fails=$((fails + 1)); fi
J avd stop localavd >/dev/null
# the emulator's log moved to .1 during the start (lsk-logcap, Step 2b), after a long log: this start's lines are read
# from .1 (the modem line, from where the start began) and from the new file (the RAM line, from its first byte)
L="$T/home/lsk/logs/emu-localavd.log"; head -c 300000 /dev/zero | tr '\0' '#' >> "$L"; echo >> "$L"
rm -f "$T/home/lsk/emus/ram/localavd.json"; echo 4608 > "$T/sdk/emulator/emulator.ram"
touch "$T/sdk/emulator/emulator.nomodem" "$T/sdk/emulator/emulator.rotate"
out="$(J avd start localavd)"; rc=$?
if [[ $rc == 0 && "$out" =~ \;\ network=ok\ modem=none($'\n'|$) && -s "$L.1" && "$(stat -c %s "$L")" -lt 300000 ]] \
   && grep -q '"ram_mb": 4608' "$T/home/lsk/emus/ram/localavd.json" && grep -q "Unable to connect character device modem" "$L.1" \
   && ! grep -q "Unable to connect character device modem" "$L" && grep -q "Increasing RAM size to 4608MB" "$L"
then echo "PASS log moved to .1 during avd start: this start's lines read from .1 and from the new log (modem, RAM)"
else echo "FAIL log moved to .1 (exit $rc): $(grep 'booted as' <<< "$out") | $(cat "$T/home/lsk/emus/ram/localavd.json" 2>&1)"
     fails=$((fails + 1)); fi
J avd stop localavd >/dev/null
rm -f "$T/sdk/emulator/emulator.nomodem" "$T/sdk/emulator/emulator.rotate" "$T/sdk/emulator/emulator.ram" "$L.1"
# L-28: the booted line's "in N s" is the boot alone, never the network check's wait (here 2 polls, 4 s)
echo 2 > "$T/sdk/platform-tools/adb.netlate"; t0=$SECONDS
out="$(J avd start localavd)"; rc=$?
re="avd localavd booted as emulator-[0-9]+ in [0-2]s(, [^;]*(; going on)?)?; network=ok("$'\n'"|$)"
if [[ $rc == 0 && "$out" =~ $re && $((SECONDS - t0)) -ge 4 ]]
then echo "PASS L-28: the booted line's time leaves the network check's wait out"
else echo "FAIL L-28: booted time with a late network ($((SECONDS - t0)) s, exit $rc): $(grep 'booted as' <<< "$out")"; fails=$((fails + 1)); fi
J avd stop localavd >/dev/null
# L-28: a network Android never validates costs at most NET_VALID_S (10 s) more after the lookup, not NET_WAIT_S (30)
rm -f "$T/sdk/platform-tools/adb.netlate"; touch "$T/sdk/platform-tools/adb.novalid"; : > "$T/sdk/platform-tools/adb.calls"
t0=$SECONDS; out="$(J avd start localavd)"; rc=$?; took=$((SECONDS - t0))
polls="$(grep -c "shell dumpsys connectivity" "$T/sdk/platform-tools/adb.calls")"
if [[ $rc == 0 && "$out" =~ \;\ network=ok\ \(not\ validated\)($'\n'|$) && $took -ge 10 && $took -le 22 \
      && $polls -ge 5 && $polls -le 8 ]]
then echo "PASS L-28: VALIDATED waited for at most 10 s after the lookup, then network=ok (not validated)"
else echo "FAIL L-28: the wait for VALIDATED ($took s, $polls dumpsys calls, exit $rc): $(grep 'booted as' <<< "$out")"
     fails=$((fails + 1)); fi
J avd stop localavd >/dev/null
rm -f "$T/sdk/emulator/emulator.stay" "$T/sdk/platform-tools/adb.novalid"; touch "$T/sdk/platform-tools/adb.anr"
check "instrument: a 'not responding' dialog that came up later is closed before the run" 1 \
  "a 'not responding' dialog of com.android.systemui had the focus: closed (CLOSE_SYSTEM_DIALOGS, HOME)" \
  device fakeavd instrument a.b.test/androidx.test.runner.AndroidJUnitRunner
rm -f "$T/sdk/platform-tools/adb.anr"
# the defaults end to end (LSK_CPUS_PER_AVD, LSK_EMU_OVERHEAD_MB and LSK_EMU_SETTLE_S as SETTINGS.md gives them: none
# set) on a faked host of 8 CPUs, load 0.5 and 16000 MB available, beside fakeavd: a second AVD starts and settles, a
# test runs on it, avd list and status count it
cp "$T/local.conf" "$T/local.keepD"
grep -vE '^LSK_(CPUS_PER_AVD|EMU_OVERHEAD_MB|EMU_SETTLE_S)=' "$T/local.keepD" > "$T/local.conf"
D="$T/avdhome/defavd.avd"; mkdir -p "$D"; printf 'path=%s\n' "$D" > "$T/avdhome/defavd.ini"
printf 'image.sysdir.1=system-images/android-36/google_apis/x86_64/\nhw.ramSize=2048\n' > "$D/config.ini"
touch "$T/sdk/emulator/emulator.stay"
export CPUS=8 MEM=16000
out="$(JH avd start defavd)"; rc=$?
re="avd defavd booted as emulator-[0-9]+ in [0-9]+s, settled after 0 s \(load 0\.5 on 8 cpus, the launcher in front\)"
if [[ $rc == 0 && "$out" =~ $re ]]; then echo "PASS defaults: a second AVD beside one on 8 cpus starts and settles at once"
else echo "FAIL defaults: avd start (exit $rc): $out"; fails=$((fails + 1)); fi
RUNNER=JH check "defaults: a test on it runs" 0 " pass exit=0" test EProj defavd
RUNNER=JH check "defaults: avd list counts its RAM and the overhead" 0 "needs 4608 MB to run (RAM 2560: the emulator's least" avd list
RUNNER=JH check "defaults: the capacity line" 0 \
  "capacity: cpus 8 (2 for each AVD, and for a build beside one)  load 0.5  memory available 16000 MB" status
unset CPUS MEM
J avd stop defavd >/dev/null
rm -f "$T/sdk/emulator/emulator.stay"; rm -rf "$D" "$T/avdhome/defavd.ini"; cp "$T/local.keepD" "$T/local.conf"

# W-1: a job's watcher, each measure on its own (here quiet after 1.2 s, LSK_WATCH_QUIET_S=1.2): a tool that redraws
# one line, one that only polls, one that writes, one that burns a CPU; a phase whose processes cannot be found
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I -B - "$JOB" <<'PY' || fails=$((fails + 1))
import importlib, importlib.machinery, importlib.util, json, os, sys, threading, time, types
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
entry = importlib.util.module_from_spec(spec); spec.loader.exec_module(entry)
MODS = [importlib.import_module(f"lsk_job.{n}") for n in sys.modules["lsk_job"].MODULES]
class Modules:
    def _home(self, name):
        for mod in MODS:
            if name in vars(mod) and not isinstance(vars(mod)[name], types.ModuleType):
                return mod
        raise AttributeError(name)
    def __getattr__(self, name):
        return getattr(self._home(name), name)
    def __setattr__(self, name, value):
        setattr(self._home(name), name, value)
m = Modules()
bad = 0
def ok(name, cond):
    global bad
    print(("PASS " if cond else "FAIL ") + name); bad += 0 if cond else 1
for v, want in (("0.02", 60), ("2", 120), ("x", 600), ("0", 600), ("-3", 600)):
    m.CONF["LSK_WATCH_QUIET_MIN"] = v
    ok(f"W-1: LSK_WATCH_QUIET_MIN={v}: the quiet limit is {want} s (at least a minute; no number above 0: 10 minutes)",
       m.quiet_s() == want)
os.environ["LSK_WATCH_QUIET_S"] = "1.2"        # a test setup's seconds, from the environment only
ok("W-1: LSK_WATCH_QUIET_S in the environment: that many seconds, whatever lsk.local.conf says", m.quiet_s() == 1.2)
got = []
m.out = lambda data: got.append(bytes(data))          # the answer, read back
tool, real_cli = m.HOME / "w1-tool", m.ANDROID_CLI
seen = {}
def run(py, off=False, peek=None):
    """A job that runs py as the SDK tool (its own phase, sdk-install): (its answer, its record, its id)."""
    got.clear(); seen.clear()
    m.CONF["LSK_WATCH"] = "off" if off else "warn"
    tool.write_text("#!/bin/sh\nexec python3 -I -c '" + "import os, sys, time\nt = time.time()\n" + py + "'\n"); tool.chmod(0o755)
    m.ANDROID_CLI = str(tool)
    jid = m.job_start("sdk-install", ["sdk", "install", "w1"])
    if peek:
        threading.Timer(peek, lambda: seen.update(m.read_progress(jid) or {})).start()
    try:
        m.sdk_tool(["sdk", "install", "w1"], "sdk install w1", stall_s=60, phase="sdk-install")
    finally:
        m.ANDROID_CLI = real_cli
    m.job_end("pass", "w1")
    return b"".join(got).decode(errors="replace"), json.loads((m.JOBS / f"{jid}.json").read_text()), jid
loop = "while time.time() - t < {}:\n    {}\n"
out, rec, jid = run(loop.format(3, 'sys.stdout.write("\\r[==] 10%"); sys.stdout.flush(); time.sleep(0.1)'), peek=2.5)
ok("W-1: a tool that redraws one line unchanged: quiet, said once, with what it printed last",
   out.count("quiet: ") == 1 and " in sdk-install: no new output, CPU, disk writes or network; last output " in out
   and " ago: [==] 10%\n" in out and "moving again" not in out)
print("     " + out) if out.count("quiet: ") != 1 else None
ok("W-1: its progress file meanwhile: quiet, in its phase", seen.get("state") == "quiet" and seen.get("phase") == "sdk-install"
   and m.progress_text(seen)[0] == "quiet")
ok("W-1: its record keeps each phase's time and longest quiet gap; the progress file is gone",
   rec["phases"]["sdk-install"]["watched"] and rec["phases"]["sdk-install"]["quiet"] >= 1.0 and rec["run_s"] >= 2.5
   and not (m.JOBS / f"{jid}.progress").exists())
out, rec, _ = run(loop.format(3, 'open("/proc/self/stat").read(); time.sleep(0.05)'))
ok("W-1: a tool that only polls /proc: quiet (reads are no progress)", out.count("quiet: ") == 1 and "last output" not in out)
out, rec, _ = run(loop.format(3, 'pass'))
ok("W-1: a tool that burns a CPU: never quiet", "quiet: " not in out and rec["phases"]["sdk-install"]["quiet"] < 1.0)
def own_write_bytes():
    return int(next(l for l in open("/proc/self/io") if l.startswith("write_bytes:")).split()[1])
wb0 = own_write_bytes(); (m.HOME / "wb-probe").write_bytes(b"x" * 100_000)
if own_write_bytes() > wb0:
    out, rec, _ = run(loop.format(3, f'f = open("{m.HOME}/w1.bin", "ab"); f.write(b"x" * 200_000); f.close(); time.sleep(0.1)'))
    ok("W-1: a tool that writes 200 KB every 0.1 s: never quiet", "quiet: " not in out)
else:
    print("SKIP W-1: write_bytes: this test's folder is on a file system that counts none (tmpfs?)")
(m.HOME / "wb-probe").unlink(); (m.HOME / "w1.bin").unlink(missing_ok=True)
out, rec, _ = run('time.sleep(2.2)\n' + loop.format(4, 'pass'))
ok("W-1: quiet, then moving again: one line each, in that order",
   out.count("quiet: ") == 1 and out.count("moving again: sdk-install was quiet for ") == 1
   and out.index("quiet: ") < out.index("moving again: ") and "; now cpu " in out)
print("     " + out) if "moving again" not in out else None
out, rec, _ = run(loop.format(3, 'time.sleep(0.1)'), off=True)
ok("W-1: LSK_WATCH=off: nothing said; the record keeps the quiet gap all the same",
   "quiet: " not in out and rec["phases"]["sdk-install"]["quiet"] >= 1.0)
m.CONF["LSK_WATCH"] = "warn"; got.clear()
jid = m.job_start("shell", ["device", "fakeavd", "shell", "w1"])
with m.phase("lost", procs=lambda: [], output=False):
    time.sleep(2.0)
    p = m.read_progress(jid)
m.job_end("pass", "w1")
ok("W-1: a phase whose processes cannot be found is unknown, never quiet",
   "quiet: " not in b"".join(got).decode() and p["state"] == "unknown" and m.progress_text(p)[0] == "unknown")
ok("W-1: a progress file its watcher stopped writing reads unknown",
   m.progress_text(dict(p, mono=time.monotonic() - 600))[0] == "unknown")
ok("W-1: no progress file: unknown", m.progress_text(None)[0] == "unknown")
# a watcher whose measure fails, at its start, while it runs and at its last sample: the job's verdict stands, logged
real_measure = m.Watch.measure
def boom(self, ph, now):
    raise RuntimeError("a measure that fails")
m.Watch.measure = boom
got.clear()
jid = m.job_start("shell", ["device", "fakeavd", "shell", "w1"])
with m.phase("boom", procs=lambda: [], output=False):
    time.sleep(0.6)
    m.job_end("pass", "w1")
m.Watch.measure = real_measure
rec = json.loads((m.JOBS / f"{jid}.json").read_text())
ok("W-1: a watcher whose measure fails (its start, its run, its last sample): the job's verdict stands, logged once",
   rec["status"] == "pass" and f"RESULT {jid} pass" in b"".join(got).decode()
   and (m.LOGS / "errors.log").read_text().count("a sample failed (RuntimeError('a measure that fails'))") == 1
   and not (m.JOBS / f"{jid}.progress").exists())
# M-3: a cancel (SIGTERM) that comes in the job's end, as its log is copied into _out, and one just after its end, before
# lsk-job exits (dispatch.run ends a cancelled job): the job ends once, its first verdict stands in its record, its
# answer and its change file (one RESULT line, the one its followers read), and lsk-job exits with that verdict's code
import signal
dsp, chm = sys.modules["lsk_job.dispatch"], sys.modules["lsk_job.changes"]
def new_job():
    """As a new lsk-job: another job id (an id is its second and its pid: a job started in the second of the one
    before here would take its id, its record and its end), nothing of the last job's end."""
    s0 = int(time.time())
    while int(time.time()) == s0:
        time.sleep(0.05)
    m.ENDED.clear(); chm.RESULT_SAID["id"] = None
new_job()
got.clear()
real_oc, real_main, ended = m.out_copy, dsp.main, []
def cancel_in_end(*a, **k):
    os.kill(os.getpid(), signal.SIGTERM)
    return real_oc(*a, **k)
def late_main(argv):
    ended.append(m.job_start("shell", ["device", "fakeavd", "shell", "w1"]))
    m.out_copy = cancel_in_end
    m.job_end("pass", "w1")
    m.out_copy = real_oc
    os.kill(os.getpid(), signal.SIGTERM)
    time.sleep(2)
    return 0
dsp.main, code = late_main, None
try:
    dsp.run(["device", "fakeavd", "shell", "w1"])
except SystemExit as e:
    code = e.code
finally:
    dsp.main, m.out_copy = real_main, real_oc
jid = ended[0] if ended else "none"
rec = m.read_record(m.JOBS / f"{jid}.json") or {}
chg = chm.path_of(jid).read_text() if chm.path_of(jid).exists() else ""
ok("M-3: a cancel during the job's end and one just after it: the job ends once, pass in its record, its answer and "
   "its one RESULT line; lsk-job exits 0",
   code == 0 and rec.get("status") == "pass" and chg.count("RESULT ") == 1 and f"RESULT {jid} pass " in chg
   and b"".join(got).decode().count("RESULT ") == 1 and (m.LOGS / f"{jid}.log").exists())
print(f"     exit {code}, {rec.get('status')}, {chg!r}") if not (code == 0 and chg.count("RESULT ") == 1) else None
# ... a cancel while the job's end is stuck (its watcher's end hangs): END_HOLD_S later it cuts the end, whose record was
# not written yet, and dispatch.run ends the job: aborted cancelled, in its record, its answer and its one RESULT line,
# exit 130. A record whose write fails once (ENOSPC): the error's end writes it, aborted error, one RESULT, exit 1. A
# job.log that cannot be copied into _out after a pass: a warning in errors.log, pass, exit 0
wtm = sys.modules["lsk_job.watch"]
def end_run(job_main, patch):
    """lsk-job's run of job_main with patch() applied in it: (exit code, record, change file, answer, its job id). As
    a new lsk-job (new_job)."""
    new_job()
    got.clear(); ids = []
    def main_(argv):
        ids.append(m.job_start("shell", ["device", "fakeavd", "shell", "w1"]))
        patch()
        return job_main()
    real = (m.out_copy, m.write_record, wtm.finish, m.END_HOLD_S)
    dsp.main, code = main_, None
    try:
        dsp.run(["device", "fakeavd", "shell", "w1"])
    except SystemExit as e:
        code = e.code
    finally:
        dsp.main = real_main
        m.out_copy, m.write_record, wtm.finish, m.END_HOLD_S = real
    j = ids[0] if ids else "none"
    return (code, m.read_record(m.JOBS / f"{j}.json") or {},
            chm.path_of(j).read_text() if chm.path_of(j).exists() else "", b"".join(got).decode(), j)
real_finish, real_wr = wtm.finish, m.write_record
def stuck_finish():
    wtm.finish = real_finish                    # the second end's own: as it is
    os.kill(os.getpid(), signal.SIGTERM)
    time.sleep(20)
def p_stuck():
    m.END_HOLD_S, wtm.finish = 1.5, stuck_finish
def end_pass():
    m.job_end("pass", "w1")
    return 0
t0_ = time.monotonic()
code, rec, chg, ans, jid = end_run(end_pass, p_stuck)
ok("M-3: a cancel while the job's end hangs: cut at END_HOLD_S, then ended by dispatch.run: aborted cancelled in its "
   "record, its answer and its one RESULT line; exit 130",
   code == 130 and rec.get("status") == "aborted" and str(rec.get("summary")).startswith("cancelled")
   and chg.count("RESULT ") == 1 and f"RESULT {jid} aborted cancelled" in chg
   and ans.count("RESULT ") == 1 and f"RESULT {jid} aborted cancelled" in ans and time.monotonic() - t0_ < 15)
print(f"     exit {code}, {rec.get('status')}, {chg!r}, {ans[-300:]!r}") if code != 130 else None
def failing_once(path, d):                      # the job's record, its first write at its end
    if os.path.basename(path) != f"{m.JOB_ID}.json" or d.get("status") == "running":
        return real_wr(path, d)
    m.write_record = real_wr
    raise OSError(28, "No space left on device")
def p_enospc():
    m.write_record = failing_once
code, rec, chg, ans, jid = end_run(end_pass, p_enospc)
ok("M-3: a record whose write at the job's end fails once: the error's end writes it, aborted error, in its record, its "
   "answer and its one RESULT line; exit 1",
   code == 1 and rec.get("status") == "aborted" and str(rec.get("summary")).startswith("error: OSError(28")
   and chg.count("RESULT ") == 1 and f"RESULT {jid} aborted error: OSError(28" in chg
   and ans.count("RESULT ") == 1 and f"RESULT {jid} aborted error" in ans)
print(f"     exit {code}, {rec.get('status')}, {chg!r}") if code != 1 else None
real_oc2 = m.out_copy
def oc_fails(src, rel, *a, **k):
    if rel == "job.log":
        raise OSError(28, "No space left on device")
    return real_oc2(src, rel, *a, **k)
def p_log():
    m.out_copy = oc_fails
code, rec, chg, ans, jid = end_run(end_pass, p_log)
ok("M-3: a job.log that cannot be copied into _out after a pass: a warning in errors.log, pass in its record, its "
   "answer and its one RESULT line; exit 0",
   code == 0 and rec.get("status") == "pass" and chg.count("RESULT ") == 1 and f"RESULT {jid} pass " in chg
   and ans.count("RESULT ") == 1
   and f"job {jid}: its log was not copied into _out/{jid}/" in (m.LOGS / "errors.log").read_text())
print(f"     exit {code}, {rec.get('status')}, {chg!r}") if code != 0 else None
def cut_after_write(path, d):                   # the job's end cut at END_HOLD_S just after its record said pass
    real_wr(path, d)
    if os.path.basename(path) == f"{m.JOB_ID}.json" and d.get("status") != "running":
        m.write_record = real_wr
        os.kill(os.getpid(), signal.SIGTERM)
        time.sleep(20)
def p_cut_written():
    m.END_HOLD_S, m.write_record = 1.5, cut_after_write
t0_ = time.monotonic()
code, rec, chg, ans, jid = end_run(end_pass, p_cut_written)
ok("M-3: a cancel that cuts the job's end just after its record said pass: the record's end stands, pass in its "
   "record, its answer and its one RESULT line; exit 0",
   code == 0 and rec.get("status") == "pass" and chg.count("RESULT ") == 1 and f"RESULT {jid} pass " in chg
   and ans.count("RESULT ") == 1 and f"RESULT {jid} pass " in ans and time.monotonic() - t0_ < 15)
print(f"     exit {code}, {rec.get('status')}, {chg!r}, {ans[-300:]!r}") if code != 0 else None
# each counter once, by (pid, start ticks): a child's writes, reaped into its parent's count, are not counted again; a
# parent's CPU is its own (a reaped child's was counted while it ran); a pid whose start time differs is not read
ok("W-1: a reaped child's writes, moved to its parent, count once",
   m.writes_delta({(10, 1): (100, 1), (11, 2): (50, 10)}, {(10, 1): (165, 1)}) == 15
   and m.writes_delta({(10, 1): (100, 1)}, {(10, 1): (120, 1), (12, 3): (7, 10)}) == 27
   and m.writes_delta({(10, 1): (100, 1), (11, 2): (50, 99)}, {(10, 1): (100, 1)}) == 0)
import subprocess
burn = subprocess.Popen([sys.executable, "-I", "-c", "import os, sys, time\npid = os.fork()\nif pid == 0:\n    t = time.time()\n"
    "    while time.time() - t < 0.8: pass\n    os._exit(0)\nos.waitpid(pid, 0); print(flush=True); time.sleep(30)"],
    stdout=subprocess.PIPE)
burn.stdout.readline()
key = (burn.pid, int(m.stat_fields(burn.pid)[19]))
cpu = m.cpu_ticks([key]).get(key)
burn.kill(); burn.wait()
ok("W-1: a parent's CPU is its own, never its reaped child's", cpu is not None and cpu / m.CLK_TCK < 0.4)
me = (os.getpid(), int(m.stat_fields(os.getpid())[19]))
ok("W-1: a pid whose start time is another's is not read (writes, CPU)",
   m.proc_writes([(me[0], me[1] + 1)]) is None and m.cpu_ticks([(me[0], me[1] + 1)]) == {} and me in (m.proc_writes([me]) or {}))
sys.exit(1 if bad else 0)
PY
# W-1, W-2: avd start is a job of its own; a fake AVD held offline (its process idle) reads quiet in its boot, once
touch "$T/sdk/emulator/emulator.stay"; echo offline > "$T/sdk/platform-tools/adb.state"
( sleep 3; rm -f "$T/sdk/platform-tools/adb.state" ) & HOLD=$!
out="$(LSK_WATCH_QUIET_S=1.2 J avd start localavd)"; rc=$?
wait "$HOLD"
jid="$(sed -n 's/^RESULT \([^ ]*\) pass avd start localavd as emulator-[0-9]*$/\1/p' <<< "$out")"
if [[ $rc == 0 && "$out" == *$'\n'"quiet: "*" in boot: no CPU, disk writes or network"* && "$jid" == *-avd-start-* \
      && "$(grep -c '^quiet: ' <<< "$out")" == 1 && ! -e "$T/home/lsk/jobs/$jid.progress" ]] \
   && python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); b = d["phases"]["boot"]
sys.exit(not (d["status"] == "pass" and b["watched"] and b["quiet"] >= 1 and d["run_s"] >= 2))' "$T/home/lsk/jobs/$jid.json"
then echo "PASS W-1: an AVD held offline: one quiet line in its boot; its record keeps the boot's quiet gap"
else echo "FAIL W-1: an AVD held offline (exit $rc): $out"; fails=$((fails + 1)); fi
check "W-2: jobs lists avd start" 0 "$jid  pass" jobs
J avd stop localavd >/dev/null
rm -f "$T/sdk/emulator/emulator.stay"
# W-1: the reaper removes a progress file whose job no longer runs; a running job's stays
printf '{"id":"20261219-000000-gradle-7","status":"running","pid":%s,"boot_id":"x","ticks":1}' $$ > "$T/home/lsk/jobs/20261219-000000-gradle-7.json"
echo '{}' > "$T/home/lsk/jobs/20261219-000000-gradle-7.progress"; echo '{}' > "$T/home/lsk/jobs/20261219-000000-gradle-8.progress"
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=_system python3 -I "$JOB" reap >/dev/null 2>&1
if [[ ! -e "$T/home/lsk/jobs/20261219-000000-gradle-7.progress" && ! -e "$T/home/lsk/jobs/20261219-000000-gradle-8.progress" ]]
then echo "PASS W-1: the reaper removes the progress files of jobs that no longer run (another boot's, none's)"
else echo "FAIL W-1: reaper and progress files: $(ls "$T/home/lsk/jobs/" | grep progress)"; fails=$((fails + 1)); fi
rm -f "$T/home/lsk/jobs/20261219-000000-gradle-7.json"
# ... and a broken progress file or the tmp file of a write that was cut off, once older than an hour (a newer one stays)
mkdir -p "$T/home/lsk/emus" "$T/home/lsk/pidns"
for f in jobs/20261219-000000-gradle-9.progress.broken jobs/.20261219-000000-gradle-9.json.4242.tmp emus/.fakeavd.json.4243.tmp \
         pidns/.box-x.json.4244.tmp jobs/.20261219-000000-gradle-10.progress.4245.tmp; do
  echo '{' > "$T/home/lsk/$f"; touch -d '2 hours ago' "$T/home/lsk/$f"
done
echo '{' > "$T/home/lsk/jobs/.20261219-000000-gradle-11.json.4246.tmp"
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=_system python3 -I "$JOB" reap >/dev/null 2>&1
left="$(cd "$T/home/lsk" && ls -A jobs emus pidns | grep -E '\.tmp$|\.progress\.broken$')"
if [[ "$left" == ".20261219-000000-gradle-11.json.4246.tmp" ]]
then echo "PASS W-1: the reaper removes broken progress files and cut-off writes' tmp files older than an hour; a new one stays"
else echo "FAIL W-1: left after the reaper: $(tr '\n' ' ' <<<"$left")"; fails=$((fails + 1)); fi
rm -f "$T/home/lsk/jobs/.20261219-000000-gradle-11.json.4246.tmp"

# W-2: the read model, ~/lsk/db/index.db: made from the job records by the reaper's pass, read-only for readers; one
# deleted, damaged (in its header or mid-file) or of another version is built again from the files
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=_system python3 -I "$JOB" reap >/dev/null 2>&1
[[ -f "$T/home/lsk/db/index.db" && "$(stat -c %a "$T/home/lsk/db")" == 700 && "$(stat -c %a "$T/home/lsk/db/index.db")" == 600 ]] \
  && echo "PASS W-2: the reaper makes the index: ~/lsk/db 0700, index.db 0600" \
  || { echo "FAIL W-2: the index after a reap: $(ls -la "$T/home/lsk/db" 2>&1 | tr '\n' '|')"; fails=$((fails + 1)); }
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I -B - "$JOB" <<'PY' || fails=$((fails + 1))
import importlib, importlib.machinery, importlib.util, json, os, sqlite3, sys, time, types
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
entry = importlib.util.module_from_spec(spec); spec.loader.exec_module(entry)
MODS = [importlib.import_module(f"lsk_job.{n}") for n in sys.modules["lsk_job"].MODULES]
class Modules:
    def _home(self, name):
        for mod in MODS:
            if name in vars(mod) and not isinstance(vars(mod)[name], types.ModuleType):
                return mod
        raise AttributeError(name)
    def __getattr__(self, name):
        return getattr(self._home(name), name)
    def __setattr__(self, name, value):
        setattr(self._home(name), name, value)
m = Modules()
bad = 0
def ok(name, cond):
    global bad
    print(("PASS " if cond else "FAIL ") + name); bad += 0 if cond else 1
t = time.time()
def rec(jid, status, run_s, cmd, end, peer="lsktest"):
    m.write_record(m.JOBS / f"{jid}.json", {"id": jid, "peer": peer, "cmd": cmd, "status": status, "start": end - run_s,
        "end": end, "run_s": run_s, "phases": {"build": {"s": run_s, "quiet": 2.5, "watched": True}}})
for i, s in enumerate([100, 120, 90, 300, 110, 105]):
    rec(f"20261219-00010{i}-gradle-{300 + i}", "pass", s, ["gradle", "EtaProj", "assembleDebug"], t - 100 + i)
rec("20261219-000110-gradle-310", "fail", 5, ["gradle", "EtaProj", "assembleDebug"], t)
rec("20261219-000111-gradle-311", "pass", 7, ["gradle", "EtaProj", "assembleDebug"], t, peer="otherpeer")
words = "gradle EtaProj assembleDebug"
ok("W-2: no ETA before the reaper's pass has seen the runs", m.eta("gradle", words, "EtaProj", "lsktest") is None)
wrote, _ = m.sync()
ok("W-2: the pass indexes what changed; the ETA: the median of the last 5 passing runs of the same words, the caller's only",
   wrote >= 8 and m.eta("gradle", words, "EtaProj", "lsktest") == (110.0, 5, "same words"))
ok("W-2: other words in the same project: the project's runs", m.eta("gradle", "gradle EtaProj lint", "EtaProj", "lsktest")[2] == "same project")
ok("W-2: a pass with nothing changed writes nothing", m.sync() == (0, 0))
(m.JOBS / "20261219-000105-gradle-305.json").unlink()
ok("W-2: a record that is gone leaves the index", m.sync() == (0, 1) and m.eta("gradle", words, "EtaProj", "lsktest") == (110.0, 5, "same words"))
db = m.DB.read_bytes()
m.DB.write_bytes(db[:4096] + b"\x00 damaged " * (len(db) // 10))       # its first page whole, every other one damaged
for f in m.files()[1:]:
    f.unlink(missing_ok=True)
# a reader does not check the whole file (the writer's pass does); the pages it reads are damaged here
ok("W-2: an index damaged past its first page: no ETA, never a crash", m.eta("gradle", words, "EtaProj", "lsktest") is None)
m.sync()
ok("W-2: ... and the next pass builds it again from the files, logged",
   m.eta("gradle", words, "EtaProj", "lsktest") == (110.0, 5, "same words") and "could not be read" in (m.LOGS / "errors.log").read_text())
m.DB.write_bytes(b"not a database " * 100)
ok("W-2: an index that is no database: no ETA", m.eta("gradle", words, "EtaProj", "lsktest") is None)
m.sync()
ok("W-2: ... built again", m.eta("gradle", words, "EtaProj", "lsktest") == (110.0, 5, "same words"))
c = sqlite3.connect(m.DB); c.execute("PRAGMA user_version=99"); c.commit(); c.close()
ok("W-2: an index of another version: not read", m.eta("gradle", words, "EtaProj", "lsktest") is None)
m.sync()
ok("W-2: ... built again", m.eta("gradle", words, "EtaProj", "lsktest") == (110.0, 5, "same words"))
c = sqlite3.connect(m.DB); c.execute("UPDATE meta SET v = 'older code' WHERE k = 'code'"); c.commit(); c.close()
ok("W-2: an index another version of the code built (an update undone): not read", m.eta("gradle", words, "EtaProj", "lsktest") is None)
m.sync()
ok("W-2: ... built again", m.eta("gradle", words, "EtaProj", "lsktest") == (110.0, 5, "same words"))
for f in m.files():
    f.unlink(missing_ok=True)
ok("W-2: an index deleted: no ETA until the next pass makes it", m.eta("gradle", words, "EtaProj", "lsktest") is None
   and m.sync()[0] >= 7 and m.eta("gradle", words, "EtaProj", "lsktest") == (110.0, 5, "same words"))
def ro_refuses():
    d = m.open_ro()
    try:
        d.execute("DELETE FROM jobs")
        return False
    except sqlite3.Error:
        return True
    finally:
        d.close()
ok("W-2: a reader opens it read-only (query_only): a write is refused", ro_refuses())
mode = m.journal_mode()
ok(f"W-2: journal mode {mode} (WAL, DELETE on eCryptfs)", mode == ("DELETE" if m.fs_type(os.path.realpath(m.DB_DIR)) == "ecryptfs" else "WAL"))
real = m.CONF["LSK_BOX_TMP_ROOT"]; m.CONF["LSK_BOX_TMP_ROOT"] = str(m.DB_DIR.parent.parent)
real_dir, m.DB_DIR = m.DB_DIR, m.DB_DIR.parent.parent / "lsk-box-x" / "db"
ok("W-2: never inside a box's /tmp", "a box's /tmp" in (m.refusal() or ""))
m.DB_DIR, m.CONF["LSK_BOX_TMP_ROOT"] = real_dir, real
# one writer: a pass while another holds the flock index skips, silently (nothing said, nothing logged)
rec("20261219-000112-gradle-312", "pass", 50, ["gradle", "EtaProj", "lint"], t)
held = m.Lock("index"); held.__enter__()
said, logged = list(m.SAID), (m.LOGS / "errors.log").read_text()
skipped = m.sync()
held.__exit__(None, None, None)
ok("W-2: one writer: a pass while another holds the lock index skips it, silently",
   skipped == (0, 0) and list(m.SAID) == said and (m.LOGS / "errors.log").read_text() == logged and m.sync()[0] == 1)
# a busy index (another connection holds its write lock): that pass is skipped and logged; the index is kept, not
# rebuilt. In WAL the pass meets the lock when it writes; with a rollback journal (eCryptfs) already when it opens
real_mode, m.BUSY_S = m.journal_mode, 0.2
for n, mode in ((313, "WAL"), (314, "DELETE")):
    m.journal_mode = lambda: mode
    if mode == "DELETE":
        for f in m.files():
            f.unlink(missing_ok=True)
        m.sync()
    rec(f"20261219-000113-gradle-{n}", "pass", 60, ["gradle", "EtaProj", f"lint{n}"], t)
    ino, before = m.DB.stat().st_ino, len((m.LOGS / "errors.log").read_text())
    other = sqlite3.connect(m.DB, isolation_level=None); other.execute("BEGIN EXCLUSIVE")
    skipped = m.sync()
    other.execute("ROLLBACK"); other.close()
    log = (m.LOGS / "errors.log").read_text()[before:]
    ok(f"W-2: a busy index ({mode}): the pass is skipped and logged, the index kept (never removed or built again)",
       skipped == (0, 0) and "busy or not writable" in log and "made anew" not in log and m.DB.stat().st_ino == ino
       and m.sync()[0] == 1 and m.DB.stat().st_ino == ino)
m.journal_mode, m.BUSY_S = real_mode, 5
for f in m.files():
    f.unlink(missing_ok=True)
# a home whose name has ?, # and %: the reader opens that index read-only, never the file the name's start names
odd = m.DB_DIR.parent.parent / "a?b#c%41"
real_dir, real_db = m.DB_DIR, m.DB
m.DB_DIR = odd / "lsk" / "db"; m.DB = m.DB_DIR / "index.db"
try:
    odd.mkdir()
except OSError:                               # a temp folder on a file system that takes no such name
    print("SKIP W-2: a home named with ?, # and %: this temp folder takes no such name")
else:
    m.sync()
    ok("W-2: a home named with ?, # and %: the reader reads its own index, read-only, and makes no other file",
       m.eta("gradle", words, "EtaProj", "lsktest") == (110.0, 5, "same words") and ro_refuses()
       and not (odd.parent / "a").exists() and not (odd.parent / "a?b#cA").exists())
m.DB_DIR, m.DB = real_dir, real_db
for f in m.JOBS.glob("20261219-0001*-gradle-3*.json"):
    f.unlink()
m.sync()
sys.exit(1 if bad else 0)
PY

# M-4: state: one line per job (running: its watcher's word, phase, quiet time, an ETA from the index), AVD and box of
# the caller; another CLIENT's work only counted; after=<cursor> lists only what changed; a died job's progress file
# stays with when the reaper saw the death, so that after= lists it once
sleep 600 & SPID=$!; sleep 600 & OPID=$!
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I -B - "$JOB" "$SPID" "$OPID" <<'PY'
import importlib, importlib.machinery, importlib.util, sys, time
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
entry = importlib.util.module_from_spec(spec); spec.loader.exec_module(entry)
from lsk_job import jobio, settings, watch
t, m, boot = time.time(), time.monotonic(), jobio.boot_id()
def rec(jid, peer, status, cmd, **kw):
    jobio.write_record(settings.JOBS / f"{jid}.json", {"id": jid, "peer": peer, "cmd": cmd, "status": status, **kw})
for i, s in enumerate([100, 120, 90, 300, 110]):     # five passing runs of the same words: the ETA's median is 110 s
    rec(f"20261219-00020{i}-gradle-{400 + i}", "lsktest", "pass", ["gradle", "StateProj", "assembleDebug"],
        start=t - 7200, end=t - 7200 + s, run_s=s, summary="exit=0")
rec("20261219-000300-gradle-500", "lsktest", "running", ["gradle", "StateProj", "assembleDebug"], start=t - 300,
    mono_start=m - 300, **jobio.proc_stamp(int(sys.argv[2])))
# its watcher's last write in the future: the file stays fresh for the length of the test
jobio.write_record(watch.progress_path("20261219-000300-gradle-500"), {
    "id": "20261219-000300-gradle-500", "boot_id": boot, "mono": m + 600, "phase": "build", "phase_mono": m - 280,
    "watched": True, "state": "quiet", "why": "", "moved_mono": m - 200, "changed_mono": m - 50, "out_mono": m - 200,
    "last": "> Task :app:compileDebugKotlin", "unmoved": "no new output, CPU, disk writes or network", "phases": {}})
rec("20261219-000301-gradle-501", "lsktest", "fail", ["gradle", "StateProj", "lint"], start=t - 41, end=t - 1,
    mono_end=m - 1, boot_id=boot, summary="exit=1 40s")     # the newest that ended: state lists the last 10
rec("20261219-000302-gradle-502", "otherpeer", "running", ["gradle", "SecretProj", "assembleDebug"], start=t - 100,
    **jobio.proc_stamp(int(sys.argv[3])))
# died with no progress file: one of this boot (the reaper marks it), one whose record is two days old (never listed)
rec("20261219-000303-gradle-503", "lsktest", "running", ["gradle", "StateProj", "test"], start=t - 30, pid=999999,
    boot_id=boot, ticks=5)
rec("20261219-000304-gradle-504", "lsktest", "running", ["gradle", "StateProj", "old"], start=t - 2 * 86400, pid=999998,
    boot_id=boot, ticks=5)
import os
os.utime(settings.JOBS / "20261219-000304-gradle-504.json", (t - 2 * 86400, t - 2 * 86400))
jobio.PIDNS.mkdir(parents=True, exist_ok=True)              # another CLIENT's box (its namespace's first process)
jobio.write_record(jobio.PIDNS / "box-otherpeer.json", jobio.proc_stamp(int(sys.argv[3])))
PY
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=_system python3 -I "$JOB" reap >/dev/null 2>&1
out="$(J state)"; rc=$?
if [[ $rc == 0 && "$out" == *"job 20261219-000300-gradle-500 running, quiet, started 5m"*" ago, "*" past its usual 1m50s (median of 5 runs, same words): gradle StateProj assembleDebug; build 4m4"*", quiet 3m2"*"s: no new output, CPU, disk writes or network; last output 3m2"*"s ago: > Task :app:compileDebugKotlin"* \
      && "$out" == *$'\n'"job 20261219-000301-gradle-501 fail 40s, ended "*" ago: gradle StateProj lint; exit=1 40s"* \
      && "$out" == *$'\n'"other CLIENTs: 1 job running, "*", 1 box running (what they run is theirs to see)"$'\n'"cursor: "* \
      && "$out" != *SecretProj* && "$out" != *-gradle-502* && "$out" != *-gradle-400* && "$out" == *$'\n'"box: "* ]]
then echo "PASS M-4: state: a running job quiet with its phase, quiet time, last output and an ETA from the index; one ended; another CLIENT's counted only"
  if [[ "$out" == *"job 20261219-000303-gradle-503 died: "* && "$out" != *-gradle-504* ]] \
      && grep -q '"died_mono"' "$T/home/lsk/jobs/20261219-000303-gradle-503.progress" && [[ ! -e "$T/home/lsk/jobs/20261219-000304-gradle-504.progress" ]]
  then echo "PASS M-4: a died job with no progress file: the reaper marks it, state lists it; one whose record is two days old: neither"
  else echo "FAIL M-4: died without a progress file: $(ls "$T/home/lsk/jobs/" | grep -c progress) progress files"; fails=$((fails + 1)); fi
else echo "FAIL M-4: state (exit $rc):"; echo "$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
cur="$(sed -n -E 's/^cursor: ([0-9a-f]+\.[0-9]+)([; ].*)?$/\1/p' <<<"$out")"
[[ "$(tail -1 <<<"$out")" =~ ^cursor:\ [0-9a-f]{8}\.[0-9]+$ ]] && echo "PASS M-4: state's last line: the cursor alone (state after=<cursor>: the skill says it)" \
  || { echo "FAIL M-4: state's cursor line: $(tail -1 <<<"$out")"; fails=$((fails + 1)); }
check "M-4: state after its cursor: nothing changed, only the cursor" 0 "cursor: " state "after=$cur"
[[ "$(J state "after=$cur" | grep -c '^job 20261219-0003')" == 0 ]] && echo "PASS M-4: ... and no line of a job that did not change (a died one is not told again)" \
  || { echo "FAIL M-4: state after=: $(J state "after=$cur")"; fails=$((fails + 1)); }
check "M-4: state <id> of another CLIENT's job is refused" 2 "REFUSE not your job" state 20261219-000302-gradle-502
check "M-4: state with a bad cursor is refused" 2 "REFUSE bad word for state: after=12" state after=12
check "M-4: state with two job ids is refused" 2 "REFUSE bad word for state" state 20261219-000300-gradle-500 20261219-000301-gradle-501
check "M-4: state <id> after=<cursor> of an ended job: listed all the same" 0 "job 20261219-000301-gradle-501 fail " \
  state 20261219-000301-gradle-501 "after=$cur"
check "M-4: a cursor of another boot is taken as none" 0 "job 20261219-000300-gradle-500 running, quiet, " state after=00000000.5
out="$(HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=local python3 -I "$JOB" state 2>&1)"
[[ "$out" == *"job 20261219-000302-gradle-502 running, unknown, "* && "$out" != *"other CLIENTs"* \
   && "$out" == *"job 20261219-000300-gradle-500 running, quiet, "*" past its usual 1m50s (median of 5 runs, same words)"* \
   && "$out" == *$'\n'"box: running for otherpeer"* ]] \
  && echo "PASS M-4: the SERVER's own user sees every CLIENT's jobs (each ETA from its owner's runs) and boxes, and no count" \
  || { echo "FAIL M-4: state as local: $out"; fails=$((fails + 1)); }
# the job dies: before the reaper's pass state <id> says died at once; the pass keeps its progress file with when it
# saw the death; state after a cursor from before lists the death once, after a newer one no more
kill "$SPID"; wait "$SPID" 2>/dev/null
check "M-4: a job whose lsk-job ended without a verdict reads died" 0 "job 20261219-000300-gradle-500 died: gradle StateProj" \
  state 20261219-000300-gradle-500 "after=$cur"
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=_system python3 -I "$JOB" reap >/dev/null 2>&1
if grep -q '"died_mono"' "$T/home/lsk/jobs/20261219-000300-gradle-500.progress" 2>/dev/null \
    && [[ "$(J state "after=$cur" | grep -c '^job 20261219-000300-gradle-500 died: ')" == 1 ]]
then echo "PASS M-4: the reaper keeps a died job's progress file with when it saw it; state after an older cursor lists the death"
else echo "FAIL M-4: died and the reaper: $(cat "$T/home/lsk/jobs/20261219-000300-gradle-500.progress" 2>&1 | head -c 300)"; fails=$((fails + 1)); fi
cur2="$(J state | sed -n -E 's/^cursor: ([0-9a-f]+\.[0-9]+)([; ].*)?$/\1/p')"
[[ "$(J state "after=$cur2" | grep -c '^job 20261219-0003')" == 0 ]] && echo "PASS M-4: ... and after a newer cursor no more" \
  || { echo "FAIL M-4: died listed again: $(J state "after=$cur2")"; fails=$((fails + 1)); }
# a died job that no reaper's pass has seen yet (no progress file): dated by its record's last write, so a cursor
# taken after that does not list it again
python3 -I - "$T/home/lsk/jobs" <<'PY'
import json, os, sys, time
f = os.path.join(sys.argv[1], "20261219-000305-gradle-505.json")
with open(f, "w") as fh:
    json.dump({"id": "20261219-000305-gradle-505", "peer": "lsktest", "cmd": ["gradle", "StateProj", "unreaped"],
               "status": "running", "start": time.time() - 200, "pid": 999997, "ticks": 5,
               "boot_id": open("/proc/sys/kernel/random/boot_id").read().strip()}, fh)
os.utime(f, (time.time() - 100, time.time() - 100))
PY
out3="$(J state 20261219-000305-gradle-505)"; cur3="$(sed -n -E 's/^cursor: ([0-9a-f]+\.[0-9]+)([; ].*)?$/\1/p' <<<"$out3")"
if [[ "$out3" == "job 20261219-000305-gradle-505 died: "* && "$(J state "after=$cur3" | grep -c -- '-gradle-505')" == 0 \
      && ! -e "$T/home/lsk/jobs/20261219-000305-gradle-505.progress" ]]
then echo "PASS M-4: a died job no reaper's pass has seen: listed, dated by its record's last write, not again after a later cursor"
else echo "FAIL M-4: unreaped died job: $(tr '\n' '|' <<<"$out3") / $(J state "after=$cur3" | tr '\n' '|')"; fails=$((fails + 1)); fi
kill "$OPID"; wait "$OPID" 2>/dev/null
rm -f "$T"/home/lsk/jobs/20261219-0002*-gradle-*.json "$T"/home/lsk/jobs/20261219-0003*-gradle-* "$T/home/lsk/pidns/box-otherpeer.json"
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=_system python3 -I "$JOB" reap >/dev/null 2>&1

# M-9: the line. LSK_MAX_GRADLE=1 (the default), no sandbox, the CPUs not counted: builds in three projects sent in a
# row start in that order, 10 rounds of 10; each is sent, and each build let go, on an event (a QUEUED line, a start),
# never after a sleep. JL: J through this test's own wrapper, which looks at its place every 0.1 s (lsk-job: 1 s)
cat > "$T/job-line.py" <<'EOF'
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
spec.loader.exec_module(importlib.util.module_from_spec(spec))
from lsk_job import tickets, dispatch
tickets.POLL_S = 0.1
dispatch.run(sys.argv[2:])
EOF
JL() { HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
       LSK_PEER="${PEER:-lsktest}" python3 -I "$T/job-line.py" "$JOB" "$@" 2>&1; }
upto() { local i; for ((i = 0; i < 400; i++)); do "$@" && return 0; sleep 0.05; done; return 1; }   # an event, 20 s at most
Q="$T/home/lsk/queue"
cp "$T/lsk.conf.base" "$T/local.conf"
printf 'LSK_SANDBOX=0\nLSK_HOLD=off\nLSK_QUEUE_MIN=2\nLSK_GRADLE_MIN_MB=1\nLSK_CPUS_PER_AVD=0\nLSK_MAX_GRADLE=1\n' >> "$T/local.conf"
for p in A B C D; do
  mkdir -p "$T/home/lsk/ws/lsktest/Fair$p"
  printf '#!/bin/sh\necho %s >> "%s/fair.order"\nwhile [ ! -e "%s/fair.go.%s" ]; do sleep 0.05; done\necho BUILD SUCCESSFUL\n' \
    "$p" "$T" "$T" "$p" > "$T/home/lsk/ws/lsktest/Fair$p/gradlew"
done
started() { grep -qx "$1" "$T/fair.order" 2>/dev/null; }
said() { grep -qE "$2" "$T/fair$1.out" 2>/dev/null; }
fair_round() {   # A, B, C: B sent once A runs, C once B stands in line; A let go, then B once C moved up, then C
  local a b c ok=1
  rm -f "$T/fair.order" "$T"/fair.go.? "$T"/fair?.out
  JL gradle FairA :a > "$T/fairA.out" & a=$!
  upto started A || ok=0
  JL gradle FairB :a > "$T/fairB.out" & b=$!
  upto said B '^QUEUED .* pos=1/2 ' || ok=0
  JL gradle FairC :a > "$T/fairC.out" & c=$!
  upto said C '^QUEUED .* pos=2/3 ' || ok=0
  touch "$T/fair.go.A"; upto started B || ok=0; upto said C '^QUEUED .* pos=1/2 ' || ok=0
  touch "$T/fair.go.B"; upto started C || ok=0
  touch "$T/fair.go.C"; wait "$a" "$b" "$c"
  echo "$(tr -d '\n' < "$T/fair.order") $(grep -c '^QUEUED ' "$T/fairB.out") $(grep '^QUEUED ' "$T/fairC.out" | grep -o 'pos=[0-9/]*' | tr '\n' ' ')$ok"
}
r1="$(fair_round)"; b1="$(grep '^QUEUED ' "$T/fairB.out")"; c1="$(grep -m1 '^QUEUED ' "$T/fairC.out")"
out="$r1|"; for i in $(seq 2 10); do out+="$(fair_round)|"; done
b10="$(grep '^QUEUED ' "$T/fairB.out")"; c10="$(grep -m1 '^QUEUED ' "$T/fairC.out")"
[[ "$out" == "$(printf 'ABC 1 pos=2/3 pos=1/2 1|%.0s' $(seq 1 10))" ]] \
  && echo "PASS M-9: three builds sent in a row start in that order, 10 rounds of 10; the second says QUEUED once (pos=1/2), the third once at each place" \
  || { echo "FAIL M-9: three builds in a row: $out"; fails=$((fails + 1)); }
qre='^QUEUED [0-9]{8}-[0-9]{6}-gradle-[0-9]+ '
if [[ "$b1" =~ ${qre}pos=1/2\ start~\?\ waits=gradle\ \(ahead:\ 1\ running,\ 0\ waiting\)$ \
      && "$c1" =~ ${qre}pos=2/3\ start~\?\ waits=gradle\ \(ahead:\ 1\ running,\ 1\ waiting\)$ \
      && "$b10" =~ ${qre}pos=1/2\ start~1m\ waits=gradle\ \(ahead:\ 1\ running\ eta~1m,\ 0\ waiting\)$ \
      && "$c10" =~ ${qre}pos=2/3\ start~2m\ waits=gradle\ \(ahead:\ 1\ running\ eta~1m,\ 1\ waiting\)$ ]]
then echo "PASS M-9: QUEUED's place, start and what runs and waits before it; with no runs before start~?, later the usual times of the runs before"
else echo "FAIL M-9: QUEUED lines: '$b1' '$c1' '$b10' '$c10'"; fails=$((fails + 1)); fi
# what a follower (watch, wait: M-3) gets of a job in line: its place as a change line, the first and once it is next,
# within the job's 18 change lines and its RESULT
bid="$(cut -d' ' -f2 <<<"$b10")"; cid="$(cut -d' ' -f2 <<<"$c10")"
bq="$(grep -E "^job $bid pos=" "$T/home/lsk/jobs/$bid.changes" 2>/dev/null | sed -E 's/ t=[0-9a-z]+$//' | tr '\n' '|')"
cq="$(grep -E "^job $cid pos=" "$T/home/lsk/jobs/$cid.changes" 2>/dev/null | sed -E 's/ t=[0-9a-z]+$//' | tr '\n' '|')"
if [[ "$bq" == "job $bid pos=1/2 waits=gradle|" && "$cq" == "job $cid pos=2/3 waits=gradle|job $cid pos=1/2 waits=gradle|" ]] \
   && grep -qE "^job $cid pos=2/3 waits=gradle t=[0-9a-z]+$" "$T/home/lsk/jobs/$cid.changes" \
   && [[ "$(wc -l < "$T/home/lsk/jobs/$cid.changes")" -le 19 ]] && tail -1 "$T/home/lsk/jobs/$cid.changes" | grep -q "^RESULT $cid pass"
then echo "PASS M-9: a job in line gives its followers its place as a change line: the first, and once it is next; its RESULT last"
else echo "FAIL M-9: the place's change lines: '$bq' '$cq' | $(tr '\n' '|' < "$T/home/lsk/jobs/$cid.changes" 2>&1)"; fails=$((fails + 1)); fi
[[ -z "$(ls -A "$Q/gradle")" ]] && echo "PASS M-9: every ticket gone once its job started" \
  || { echo "FAIL M-9: tickets left: $(ls -A "$Q/gradle")"; fails=$((fails + 1)); }
# a waiting job killed (-9) never blocks the next: its ticket, its process gone, is skipped and removed; a cancelled
# one's ticket goes with it; queue=no is refused at once while jobs wait, standing in no line
rm -f "$T/fair.order" "$T"/fair.go.? "$T"/fair?.out
JL gradle owner=lab-one FairA :a > "$T/fairA.out" & a=$!; upto started A
JL gradle owner=lab-two FairB :a > "$T/fairB.out" & b=$!; upto said B '^QUEUED .* pos=1/2 '
JL gradle FairC :a > "$T/fairC.out" & c=$!; upto said C '^QUEUED .* pos=2/3 '
kid="$(grep -m1 -oE '^QUEUED [^ ]+' "$T/fairB.out" | cut -d' ' -f2)"
out="$(J gradle FairD queue=no :a)"; rc=$?
if [[ $rc == 2 && "$out" == "REFUSE busy (queue=no): $(hostname)/gradle held by "* && "$out" != *QUEUED* && "$(ls "$Q/gradle" | wc -l)" == 2 ]]
then echo "PASS M-9: queue=no while jobs wait in line: refused at once, no ticket"
else echo "FAIL M-9: queue=no beside the line (exit $rc): $out"; fails=$((fails + 1)); fi
# another CLIENT's queue (S-8): another CLIENT and times, never a name, a project, a label or a job id; only with
# LSK_QUEUE_NAMES=on (this host's user's choice) its name
own="$(JL queue)"; hidden="$(PEER=otherpeer JL queue)"
cp "$T/local.conf" "$T/local.m9"; printf 'LSK_QUEUE_NAMES=on\n' >> "$T/local.conf"; named="$(PEER=otherpeer JL queue)"; cp "$T/local.m9" "$T/local.conf"
if [[ "$own" =~ ^queue\ gradle\ 1/1:\ [0-9]{8}-[0-9]{6}-gradle-[0-9]+\ yours\ owner=lab-one\ t=0m\ eta~1m\ \|\ waiting\ 2:\ yours\ owner=lab-two\ start~1m,\ yours\ start~2m$'\n'queue\ emus\ [0-9]+/[0-9]+:\  \
      && "$hidden" == "queue gradle 1/1: another CLIENT t=0m eta~1m | waiting 2: another CLIENT start~1m, another CLIENT start~2m"$'\n'* \
      && "$hidden" != *lsktest* && "$hidden" != *lab-* && "$hidden" != *Fair* && ! "$hidden" =~ -gradle- \
      && "$named" =~ ^queue\ gradle\ 1/1:\ CLIENT\ lsktest\ t=0m\ eta~1m\ \|\ waiting\ 2:\ CLIENT\ lsktest\ start~1m,\ CLIENT\ lsktest\ start~2m$'\n' \
      && "$named" != *lab-* && "$named" != *Fair* && ! "$named" =~ -gradle- ]]
then echo "PASS M-9: queue: yours with job id, label, times; another CLIENT's as another CLIENT with times only; LSK_QUEUE_NAMES=on: its name too"
else echo "FAIL M-9: queue:"; printf '     %s\n' "$own" "$hidden" "$named"; fails=$((fails + 1)); fi
kill -KILL "${kid##*-}"; wait "$b" 2>/dev/null
upto said C '^QUEUED .* pos=1/2 '; ok=$?
[[ $ok == 0 && "$(ls "$Q/gradle")" != *"$kid"* ]] && echo "PASS M-9: a waiting job killed (-9): the next moves up, the dead ticket is removed" \
  || { echo "FAIL M-9: killed waiter: $(ls "$Q/gradle")"; fails=$((fails + 1)); }
rm -f "$T/home/lsk/jobs/$kid".*                     # its record still says running
JL gradle FairD :a > "$T/fairD.out" & d=$!; upto said D '^QUEUED .* pos=2/3 '
did="$(grep -m1 -oE '^QUEUED [^ ]+' "$T/fairD.out" | cut -d' ' -f2)"
J cancel "$did" > /dev/null; wait "$d"; rc=$?
[[ $rc == 1 && "$(ls "$Q/gradle")" != *"$did"* ]] && grep -q "^RESULT $did aborted exit=130 " "$T/fairD.out" \
  && echo "PASS M-9: a waiting job cancelled: its ticket goes with it" \
  || { echo "FAIL M-9: cancelled waiter (exit $rc): $(ls "$Q/gradle")"; fails=$((fails + 1)); }
touch "$T/fair.go.A"; upto started C; touch "$T/fair.go.C"; wait "$a" "$c"
[[ "$(tr -d '\n' < "$T/fair.order")" == AC ]] && echo "PASS M-9: ... and the job behind them starts in its turn" \
  || { echo "FAIL M-9: after the killed and the cancelled one: $(tr -d '\n' < "$T/fair.order")"; fails=$((fails + 1)); }
# the reaper: a ticket whose process is gone, a link named as a ticket (never followed), a crash's old tmp file
echo keep > "$T/m9.target"
printf '{"kind": "gradle", "job": "20261220-000000-gradle-999999", "peer": "x", "pid": 999999, "boot_id": "%s", "ticks": 5}' \
  "$(cat /proc/sys/kernel/random/boot_id)" > "$Q/gradle/0000000000000000001-20261220-000000-gradle-999999.json"
ln -s "$T/m9.target" "$Q/gradle/0000000000000000002-20261220-000000-gradle-999998.json"
: > "$Q/emus/.lsk-1.tmp"; touch -d '2 hours ago' "$Q/emus/.lsk-1.tmp"
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=_system python3 -I "$JOB" reap >/dev/null 2>&1
[[ -z "$(ls -A "$Q/gradle" "$Q/emus" | grep -v ':$' | grep .)" && "$(cat "$T/m9.target")" == keep ]] \
  && echo "PASS M-9: the reaper removes a dead ticket, a link named as one (not what it names), an old tmp file" \
  || { echo "FAIL M-9: the reaper left: $(ls -A "$Q/gradle" "$Q/emus")"; fails=$((fails + 1)); }
# a ticket lsk-job cannot read (mode 000) past its grace holds the line no more: queue=no runs; the ticket is moved
# aside to <name>.broken and logged once (errors.log, QUEUE: never shown to a CLIENT), however many looks follow
TK="0000000000000000003-20261220-000000-gradle-999997.json"
printf '{}' > "$Q/gradle/$TK"; touch -d '1 minute ago' "$Q/gradle/$TK"; chmod 000 "$Q/gradle/$TK"
rm -f "$T/fair.order"; touch "$T/fair.go.D"
out="$(J gradle FairD queue=no :a)"; rc=$?
J queue > /dev/null; PEER=otherpeer JL queue > /dev/null
nlog="$(grep -c " lsk-job QUEUE .*queue/gradle/$TK.broken (PermissionError: " "$T/home/lsk/logs/errors.log")"
if [[ $rc == 0 && "$out" != *"held for the line"* && "$(cat "$T/fair.order" 2>/dev/null)" == D && -e "$Q/gradle/$TK.broken" \
      && ! -e "$Q/gradle/$TK" && $nlog == 1 ]]
then echo "PASS M-9: a ticket no look can read (mode 000), past its grace: queue=no runs; moved aside, logged once"
else echo "FAIL M-9: an unreadable ticket (exit $rc, logged $nlog): $out | $(ls -A "$Q/gradle")"; fails=$((fails + 1)); fi
chmod 600 "$Q/gradle/$TK.broken" 2>/dev/null; rm -f "$Q/gradle/$TK.broken" "$T/fair.go.D" "$T/fair.order"
# avd start queue=<min>: every AVD slot taken (LSK_MAX_EMUS: as many as run now, one of them this test's), it waits in
# line; an avd start without queue= is refused at once meanwhile; the slot frees (that AVD's process ends): it starts
sleep 600 & QPID=$!
read -r QBOOT QTICKS < <(python3 -I -c 'import sys; print(open("/proc/sys/kernel/random/boot_id").read().strip(),
  open(f"/proc/{sys.argv[1]}/stat").read().rsplit(")", 1)[1].split()[19])' "$QPID")
printf '{"avd":"qslot%s","peer":"lsktest","pid":%s,"boot_id":"%s","ticks":%s,"port":5590,"serial":"emulator-5590","started":0,"last_used":%s}' \
  "$RUN" "$QPID" "$QBOOT" "$QTICKS" "$(date +%s)" > "$T/home/lsk/emus/qslot$RUN.json"
n="$(J queue | sed -n 's#^queue emus \([0-9]*\)/.*#\1#p')"; printf 'LSK_MAX_EMUS=%s\n' "$n" >> "$T/local.conf"
touch "$T/sdk/emulator/emulator.stay"
JL avd start localavd queue=1 > "$T/q.out" & qp=$!
upto grep -qE "^QUEUED [0-9]{8}-[0-9]{6}-avd-start-[0-9]+ pos=1/$((n + 1)) start~\? waits=emus \(ahead: $n running, 0 waiting\)$" "$T/q.out"; ok=$?
out="$(J avd start localavd)"; rc=$?
if [[ $ok == 0 && $rc == 2 && "$out" == *"REFUSE busy: $(hostname): 1 AVD start(s) wait in line for a slot (avd start <avd> queue=<min>)"* ]]
then echo "PASS M-9: avd start queue=1 with no AVD slot free waits in line (QUEUED waits=emus); one without queue= is refused at once"
else echo "FAIL M-9: avd start queue= (waiting $ok, exit $rc): $out | $(cat "$T/q.out")"; fails=$((fails + 1)); fi
qid="$(sed -n 's/^QUEUED \([^ ]*\) .*/\1/p' "$T/q.out")"
printf '1\n' > "$T/sdk/platform-tools/adb.bootlate"           # its boot takes one more look: state sees it booting
kill "$QPID"; wait "$QPID" 2>/dev/null
seen=""; for ((w = 0; w < 200; w++)); do
  st="$(J state)"
  if [[ "$st" == *"avd localavd booting as "* ]]; then
    seen="$(grep "^job $qid running" <<<"$st")"; [[ "$seen" == *"; boot "* ]] && break; fi
  sleep 0.1; done
wait "$qp"; rc=$?; rm -f "$T/sdk/platform-tools/adb.bootlate"
if [[ $rc == 0 && "$(grep -c '^QUEUED ' "$T/q.out")" == 1 ]] && grep -q '^avd localavd booted as ' "$T/q.out" && [[ -z "$(ls -A "$Q/emus")" ]] \
   && [[ "$seen" == *", moving, "*"; boot "* && "$seen" != *"; queue "* && "$seen" != *" pos="* ]]
then echo "PASS M-9: ... the slot frees: it starts, its ticket gone; while it boots, its job is in its boot phase, watched"
else echo "FAIL M-9: avd start queue= after the slot freed (exit $rc; state while booting: '$seen'): $(tail -3 "$T/q.out")"; fails=$((fails + 1)); fi
check "M-9: avd start queue= beyond LSK_QUEUE_MIN is refused" 2 "usage: avd start <avd> [gpu=" avd start localavd queue=3
J avd stop localavd > /dev/null
# a test waits in no AVD line: test ... queue=<min> is refused before anything boots, saying what to send instead
out="$(J test FairA localavd queue=5)"; rc=$?
if [[ $rc == 2 && "$out" == "REFUSE test takes no queue=<min> (only queue=no): avd start localavd queue=<min> first, then test" \
      && ! -e "$T/home/lsk/emus/localavd.json" ]]
then echo "PASS M-9: test ... queue=<min>: refused before its AVD boots, naming avd start <avd> queue=<min> first"
else echo "FAIL M-9: test ... queue=5 (exit $rc): $out | $(ls "$T/home/lsk/emus")"; fails=$((fails + 1)); fi
# the first in line whose boot meets a lock an earlier emulator left (L-14) keeps its slot for the retry, though a real
# start waits behind it (before, that start could take the slot as the emulator exited, and the retry was refused);
# the start behind it boots only once that AVD stops
LQ="lockavdq$RUN"; LD="$T/avdhome/$LQ.avd"; mkdir -p "$LD"; printf 'path=%s\n' "$LD" > "$T/avdhome/$LQ.ini"
printf 'image.sysdir.1=system-images/android-36/google_apis/x86_64/\n' > "$LD/config.ini"
printf '5\0' > "$LD/snapshot.lock.lock"; printf '7\0' > "$LD/hardware-qemu.ini.lock"
sleep 600 & QPID=$!
read -r QBOOT QTICKS < <(python3 -I -c 'import sys; print(open("/proc/sys/kernel/random/boot_id").read().strip(),
  open(f"/proc/{sys.argv[1]}/stat").read().rsplit(")", 1)[1].split()[19])' "$QPID")
printf '{"avd":"qslot%s","peer":"lsktest","pid":%s,"boot_id":"%s","ticks":%s,"port":5590,"serial":"emulator-5590","started":0,"last_used":%s}' \
  "$RUN" "$QPID" "$QBOOT" "$QTICKS" "$(date +%s)" > "$T/home/lsk/emus/qslot$RUN.json"
n="$(J queue | sed -n 's#^queue emus \([0-9]*\)/.*#\1#p')"; printf 'LSK_MAX_EMUS=%s\n' "$n" >> "$T/local.conf"
seq 5554 2 5584 > "$T/sdk/platform-tools/adb.absent"          # no port answers until an emulator runs
JL avd start "$LQ" queue=1 > "$T/q2.out" & qp=$!
upto grep -qE "^QUEUED [^ ]+ pos=1/$((n + 1)) start~\? waits=emus " "$T/q2.out"; ok=$?
PEER=otherpeer JL avd start localavd queue=1 > "$T/q3.out" & bp=$!
upto grep -qE "^QUEUED [^ ]+ pos=2/$((n + 2)) start~\? waits=emus " "$T/q3.out"; ok2=$?
kill "$QPID"; wait "$QPID" 2>/dev/null
wait "$qp"; rc=$?
behind="$(kill -0 "$bp" 2>/dev/null && echo waiting)"; booted3="$(grep -c '^avd localavd booted as ' "$T/q3.out")"
J avd stop "$LQ" > /dev/null
wait "$bp"; rc3=$?
if [[ $ok == 0 && $ok2 == 0 && $rc == 0 && $behind == waiting && $booted3 == 0 && $rc3 == 0 ]] \
   && grep -q "starts it once more" "$T/q2.out" && grep -q "^avd $LQ booted as " "$T/q2.out" \
   && grep -q "^avd localavd booted as " "$T/q3.out" && [[ -z "$(ls -A "$Q/emus")" ]]
then echo "PASS M-9: the first in line whose boot met a stale lock (L-14) keeps its slot for the retry; the start behind it boots after it stops"
else echo "FAIL M-9: a stale lock's retry with a start in line behind it (waiting $ok $ok2, exits $rc $rc3, behind '$behind'): $(tail -3 "$T/q2.out") | $(tail -3 "$T/q3.out")"
     fails=$((fails + 1)); fi
PEER=otherpeer JL avd stop localavd > /dev/null; rm -f "$T/sdk/platform-tools/adb.absent"
rm -f "$T/sdk/emulator/emulator.stay" "$T/home/lsk/emus/qslot$RUN.json"; rm -rf "$LD" "$T/avdhome/$LQ.ini"
# in process: the wait of avd start queue=5 runs out (its clock faked: 30 s a look): refused after 5 min, one QUEUED
# line, its ticket gone; one that can never fit is refused at once; one that gave up and is sent again goes behind the
# start that came meanwhile; a start's turn taken passes the line for its retry, and one whose AVD runs leaves the line;
# a test that must boot is refused while starts wait, naming avd start <avd> queue=<min>; a ticket in line keeps a free
# Gradle slot from a job standing in no line (queue=no's check); a test's reserved build goes after the builds in line
# before its AVD's admission, before the later ones; tight CPUs: a test's AVD needs room for the line's first build too;
# a ticket that cannot be read now counts and stays; a QUEUED line at its widest: 200 bytes
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I -B - "$JOB" <<'PY' || fails=$((fails + 1))
import errno, importlib.machinery, importlib.util, json, os, sys, time
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
spec.loader.exec_module(importlib.util.module_from_spec(spec))
from lsk_job import emu, gradle, host, jobio, locks, overview, settings, tickets
bad = 0
def ok(name, cond):
    global bad
    print(("PASS " if cond else "FAIL ") + name); bad += 0 if cond else 1
said, clock = [], [0.0]
jobio.say = lambda *a: said.append(" ".join(map(str, a)))
tickets.line_clock = lambda: clock[0]
tickets.line_pause = tick = lambda s: clock.__setitem__(0, clock[0] + 30)
locks.local_user = lambda res: ""
stamp = jobio.proc_stamp(os.getpid())          # a process that lives as long as these checks: tickets, AVD states
emus_q, gradle_q = settings.LSK / "queue" / "emus", settings.LSK / "queue" / "gradle"
def ticket(d, job, ns=None, peer="otherpeer"):
    n = f"{ns or time.monotonic_ns():019d}-{job}.json"
    (d / n).write_text(json.dumps({"kind": d.name, "job": job, "peer": peer, **stamp}))
    return d / n
def avd_state(avd, peer, port):
    (settings.EMUS / f"{avd}.json").write_text(json.dumps({"avd": avd, "peer": peer, **stamp, "port": port,
                                                            "serial": f"emulator-{port}", "started": 0, "last_used": time.time()}))
avd_state("qhold", "lsktest", 5592)            # the one AVD slot, taken all along
settings.CONF.update(LSK_MAX_EMUS="1", LSK_QUEUE_MIN="20")
jobio.JOB_ID = "20261220-000000-avd-start-1"
try:
    emu.emu_start("localavd", queue_s=300)
    ok("M-9: avd start queue=5 with no slot all along: refused", False)
except jobio.Refuse as e:
    ok("M-9: avd start queue=5 with no slot all along: refused after 5 min, one QUEUED line, its ticket gone",
       str(e).endswith("; waited 5 min in line (queue=5)") and 300 <= clock[0] <= 330
       and sum(s.startswith("QUEUED ") for s in said) == 1 and not os.listdir(emus_q))
for conf, words, what in (({"LSK_MAX_EMUS": "0"}, "(LSK_MAX_EMUS=0)", "no AVD slot at all"),
                          ({"LSK_EMU_MIN_MB": "99999999"}, "needs 99999999 MB (RAM ", "more memory than the SERVER has")):
    keep, t, n = dict(settings.CONF), clock[0], len(said)
    settings.CONF.update(conf)
    try:
        emu.emu_start("localavd", queue_s=300)
        ok(f"M-9: avd start queue= that can never fit ({what}): refused", False)
    except jobio.Refuse as e:
        ok(f"M-9: avd start queue= that can never fit ({what}): refused at once, never in line",
           "; it never fits: " in str(e) and words in str(e) and str(e).endswith(", so it waits in no line (queue=)")
           and clock[0] == t and not any(x.startswith("QUEUED ") for x in said[n:]) and not os.listdir(emus_q))
    settings.CONF.clear(); settings.CONF.update(keep)
first = []
def pause_first(s):
    tick(s)
    first or first.append(ticket(emus_q, "20261220-000004-avd-start-4"))      # a start comes behind it
tickets.line_pause, n = pause_first, len(said)
try:
    emu.emu_start("localavd", queue_s=60)
except jobio.Refuse:
    pass
behind = []
tickets.line_pause = lambda s: (tick(s), behind.append(tickets.MINE.get("emus", "") > first[0].name))
try:
    emu.emu_start("localavd", queue_s=60)
except jobio.Refuse:
    pass
queued = [x for x in said[n:] if x.startswith("QUEUED ")]
ok("M-9: a start that gave up and is sent again at once goes behind the start that came meanwhile",
   behind and all(behind) and len(queued) == 2 and " pos=1/" in queued[0] and " pos=2/" in queued[1])
tickets.line_pause = tick
ok("M-9: a start whose turn is taken passes the line for its retry (a stale lock, another job's boot)",
   tickets.ahead_of("emus") == 1 and (tickets.take_turn("emus") or tickets.ahead_of("emus") == 0))
tickets.TURN.clear()
line = tickets.Line("emus", 60).join()
mine = emus_q / tickets.MINE["emus"]
avd_state("localavd", "otherpeer", 5594)
try:
    emu.start_once("localavd")
    ok("M-9: the first in line whose AVD runs leaves the line", False)
except jobio.Refuse as e:
    ok("M-9: the first in line whose AVD runs (or boots under another job) leaves the line at once",
       "in use by another CLIENT" in str(e) and "emus" not in tickets.MINE and not mine.exists() and "emus" in tickets.TURN)
(settings.EMUS / "localavd.json").unlink(); tickets.TURN.clear()
try:
    emu.emu_start("localavd", kind="test")
    ok("M-9: a test that must boot while starts wait: refused", False)
except jobio.Refuse as e:
    ok("M-9: a test that must boot while starts wait in line: refused, naming avd start <avd> queue=<min> first",
       str(e) == f"busy: {settings.HOST}: 1 AVD start(s) wait in line for a slot: avd start localavd queue=<min> first, then test")
first[0].unlink(); (settings.EMUS / "qhold.json").unlink()
gone = ticket(emus_q, "20261220-000008-avd-start-8")
gone.write_text(json.dumps({**json.loads(gone.read_text()), "launched": "lockgone"}))
up = len(overview.emus_running())               # AVDs of earlier checks may run: one slot more than those
settings.CONF.update(LSK_MAX_EMUS=str(up + 1))
try:
    emu.emu_start("localavd")
    ok("M-9: a start whose emulator exited on a stale lock keeps its slot", False)
except jobio.Refuse as e:
    good = (tickets.others("emus") == 0 and tickets.held_slots("emus", {"lockgone"}) == 0
            and str(e).startswith(f"busy: {settings.HOST} already runs {up} emulator(s) (max {up + 1}): ")
            and str(e).endswith("1 start(s) of the line launching again"))
    ok("M-9: a start whose emulator exited on a stale lock keeps its slot until its retry, and waits in line no more", good)
    good or print(f"  refused: {e}")
gone.unlink()
# a live ticket of another job: in line before any job that stands in none
old = ticket(gradle_q, "20261220-000001-gradle-2", ns=5, peer="lsktest")
settings.CONF.update(LSK_MAX_GRADLE="1", LSK_CPUS_PER_AVD="0")
ok("M-9: a free slot, a job waiting in line: a job in no line waits behind it",
   locks.GradleSlot(0).why_not() == "held for the line: 1 job(s) waiting before it")
try:
    gradle.queue_check("FairA")
    ok("M-9: queue=no with a job in line: refused", False)
except jobio.Refuse as e:
    ok("M-9: queue=no with a job in line: refused at once", str(e) == f"busy (queue=no): {settings.HOST}/gradle held for the line: 1 job(s) waiting before it")
locks.reserve_build("localavd", slot=False)
later = ticket(gradle_q, "20261220-000002-gradle-3")
ok("M-9: a test's reserved build goes after the builds in line before its AVD's admission",
   locks.GradleSlot(0).why_not() == "held for the line: 1 job(s) waiting before it")
old.unlink()
ok("M-9: ... and before the builds that came in line after it", locks.GradleSlot(0).why_not() == "")
locks.unreserve()
keep = host.cpus, host.load1, overview.avds_up, overview.builds_counted, overview.builds_running, emu.ensure_emu_memory
host.cpus, host.load1, overview.avds_up, overview.builds_counted = (lambda: 3), (lambda: 0.0), (lambda: ["otheravd"]), (lambda: 0)
overview.builds_running = lambda: 0
settings.CONF.update(LSK_CPUS_PER_AVD="1", LSK_MAX_EMUS="4")
try:
    emu.emu_start("localavd", kind="test")
    ok("M-9: tight CPUs, a build in line: a test's AVD refused", False)
except jobio.Refuse as e:
    ok("M-9: tight CPUs, a build in line: a test's AVD needs room for the line's first build too (refused, nothing reserved)",
       overview.cpu_room("test") == "" and str(e).startswith(f"busy: {settings.HOST} has no CPU room: ")
       and str(e).endswith(", and an AVD, its build and the first build in line need 3 (LSK_CPUS_PER_AVD): avd start "
                           "localavd queue=<min> first, then test")
       and not locks.has_reservation() and not (settings.EMUS / "localavd.json").exists())
# the defaults' CPUs (2 each) on 8, an AVD up and a build running, a build in line: with the one Gradle slot taken that
# build starts only as the running one ends (its CPUs counted already): the test's AVD is admitted (here: stopped at
# its memory check); with a second slot free it may start beside them: refused, pointing to avd start queue=<min>
class Admitted(Exception):
    pass
def admitted(avd=None, extra_mb=0):
    raise Admitted(extra_mb)
host.cpus, overview.builds_counted, overview.builds_running, emu.ensure_emu_memory = (lambda: 8), (lambda: 1), (lambda: 1), admitted
settings.CONF.update(LSK_CPUS_PER_AVD="2", LSK_MAX_GRADLE="1")
try:
    emu.emu_start("localavd", kind="test")
    ok("M-9: every Gradle slot taken, a build in line: a test's AVD admitted", False)
except Admitted as a:
    ok("M-9: every Gradle slot taken, a build in line: a test's AVD is admitted, the line's first not counted twice",
       a.args == (0,) and locks.has_reservation() and tickets.others("gradle") == 1)
except jobio.Refuse as e:
    ok(f"M-9: every Gradle slot taken, a build in line: a test's AVD admitted (refused: {e})", False)
locks.unreserve()
settings.CONF.update(LSK_MAX_GRADLE="2")
try:
    emu.emu_start("localavd", kind="test")
    ok("M-9: a Gradle slot free, a build in line: a test's AVD refused", False)
except Admitted:
    ok("M-9: a Gradle slot free, a build in line: a test's AVD refused (admitted)", False)
except jobio.Refuse as e:
    line = f"REFUSE {e}"
    ok("M-9: ... a Gradle slot free: refused, counting the line's first build, pointing to avd start queue=, one line "
       f"within 240 bytes ({len(line.encode())})", line == f"REFUSE busy: {settings.HOST} has no CPU room: Lanstoke runs 1 AVD and "
       "1 build, 4 of 8 cpus at 2 each, and an AVD, its build and the first build in line need 6 (LSK_CPUS_PER_AVD): avd "
       "start localavd queue=<min> first, then test" and len(line.encode()) <= 240 and not locks.has_reservation())
widest = [f"REFUSE {emu.test_refusal('busy: ' + 'h' * 64 + ' has ' + overview.cpu_fit(16, 16, 3, 99.5, 999, 99, needs='an AVD, its build and the first build in line need'), a)}"
          for a in ("e2e_api34", "a" * 64)]
ok(f"M-9: ... at its widest (a 64-character host name, 64-character AVD): one line of {max(len(w.encode()) for w in widest)} "
   "bytes <= 240, the hint kept", all(len(w.encode()) <= 240 and w.endswith(" queue=<min> first, then test") for w in widest))
# a test refused for memory, or with every AVD slot taken: the same hint as for CPU room (a test waits in no line)
def low_memory(avd=None, extra_mb=0):
    raise emu.NoSlot(f"low memory on {settings.HOST}: 900 MB available, an emulator of avd {avd} needs 4608 MB")
host.cpus, emu.ensure_emu_memory = (lambda: 64), low_memory
settings.CONF.update(LSK_MAX_GRADLE="1")
try:
    emu.emu_start("localavd", kind="test")
    ok("M-9: a test's AVD with no memory for it: refused", False)
except jobio.Refuse as e:
    ok("M-9: a test's AVD with no memory for it: refused, pointing to avd start queue= first, one line within 240 bytes",
       str(e) == f"low memory on {settings.HOST}: 900 MB available, an emulator of avd localavd needs 4608 MB: avd start "
       "localavd queue=<min> first, then test" and len(f"REFUSE {e}".encode()) <= 240)
locks.unreserve()
real_state, real_names, real_max = emu.emu_state, emu.lsk_avd_names, settings.CONF["LSK_MAX_EMUS"]
emu.emu_state = lambda n: {"avd": n, "peer": settings.PEER, "port": 5556} if n == "otheravd" else None
emu.lsk_avd_names = lambda: ["otheravd"]
settings.CONF.update(LSK_MAX_EMUS="1")
try:
    emu.emu_start("localavd", kind="test")
    ok("M-9: a test's AVD with every AVD slot taken: refused", False)
except jobio.Refuse as e:
    ok("M-9: a test's AVD with every AVD slot taken: refused, pointing to avd start queue= first, one line within 240 "
       "bytes", str(e).startswith(f"busy: {settings.HOST} already runs 1 emulator(s) (max 1): otheravd(")
       and str(e).endswith(": avd start localavd queue=<min> first, then test") and len(f"REFUSE {e}".encode()) <= 240)
finally:
    emu.emu_state, emu.lsk_avd_names = real_state, real_names
    settings.CONF.update(LSK_MAX_EMUS=real_max)
    locks.unreserve()
host.cpus, host.load1, overview.avds_up, overview.builds_counted, overview.builds_running, emu.ensure_emu_memory = keep
settings.CONF.update(LSK_CPUS_PER_AVD="0", LSK_MAX_GRADLE="1")
# a ticket no look can read: live while its error passes (too many open files) or it is under its grace; past that
# moved aside to <name>.broken and logged once, out of the line
later.chmod(0)
ok("M-9: a ticket that cannot be read (here: no permission), under its grace: counts as live and stays",
   any(n == later.name for n, _ in tickets.live("gradle")) and tickets.others("gradle") == 1 and later.exists())
os.utime(later, (time.time() - 60, time.time() - 60))
qfd = tickets.line_fd("gradle")
ok("M-9: ... a passing error (too many open files) leaves it live, also past its grace",
   isinstance(tickets.unreadable(qfd, later.name, "gradle", OSError(errno.EMFILE, "Too many open files")), tickets.Unread)
   and later.exists())
os.close(qfd)
errlog = settings.LSK / "logs" / "errors.log"
n0 = errlog.read_text().count(f"queue/gradle/{later.name}.broken") if errlog.exists() else 0
ok("M-9: ... past its grace: out of the line, moved aside to <name>.broken, logged once",
   tickets.others("gradle") == 0 and tickets.others("gradle") == 0 and not later.exists()
   and later.with_name(later.name + ".broken").exists()
   and errlog.read_text().count(f"queue/gradle/{later.name}.broken") == n0 + 1)
later.with_name(later.name + ".broken").chmod(0o600); later.with_name(later.name + ".broken").unlink()
wide = tickets.queued_text("20261220-000000-orchestrate-4194303", "gradle", 99, 199, 360000, 99, 360000, 98,
                           tickets.shown_why("x" * 300))
ok(f"M-9: a QUEUED line at its widest: {len(('QUEUED ' + wide + chr(10)).encode())} bytes <= {tickets.QUEUED_MAX}, its newline counted",
   len(("QUEUED " + wide + "\n").encode()) <= tickets.QUEUED_MAX and wide.endswith(")"))
# its why never cut mid-word (seen on a SERVER: "... and an AVD and a bui)"): no CPU room said short and whole, at the
# widest counts too; any other long reason ends at a whole word with "…"; the line within QUEUED_MAX all the same
cpu_whys = [overview.cpu_fit(1, 0, 2, None, 4, 2, needs="an AVD and a build need"),
            overview.cpu_fit(99, 99, 99, None, 128, 128, needs="an AVD, its build and the first build in line need"),
            overview.cpu_fit(0, 0, 1, 999.95, 128, 64, needs="an AVD and its build need")]
shorts = [tickets.shown_why(f"busy: {settings.HOST} has {w}") for w in cpu_whys]
long_why = "not enough memory: " + " ".join(["building"] * 20)
cut = tickets.shown_why(long_why)
lines = [("QUEUED " + tickets.queued_text("20261220-000000-orchestrate-4194303", "emus", 999, 999, 360000, 99, 360000,
                                          998, w) + "\n").encode() for w in shorts + [cut]]
ok(f"M-9: a QUEUED line's why, no CPU room at its widest: whole and short ({shorts[1]}); another long one ends at a word: {cut}",
   all(w.startswith("no CPU room: ") and w.endswith(" needed (LSK_CPUS_PER_AVD)") and len(w.encode()) <= 90 for w in shorts)
   and cut.endswith(" building…") and long_why.startswith(cut[:-1] + " ") and len(cut.encode()) <= 90
   and all(len(b) <= tickets.QUEUED_MAX and b.endswith(b")\n") and b"\xe2\x80\xa6)" not in b[:-2] for b in lines[:3]))
sys.exit(1 if bad else 0)
PY
cp "$T/lsk.conf.base" "$T/local.conf"; rm -f "$T/home/lsk/emus/qslot$RUN.json"

# M-10: AVD windows. reserve emus <n> for=<min> [in=<min>] [note=<word>] answers one line; queue and state show the
# window, to its own CLIENT with its number, label and note, to another CLIENT as its times alone: one field, no line
# more; another owner's avd start says one note: line and goes on (LSK_RESERVE=note); its owner's start turns it into
# that AVD's line, and avd stop of the AVD releases it; LSK_RESERVE=slot keeps its slot from another owner's start
# (refused with the window's end time, or waiting in line with queue=) until it is released; each refusal
printf 'LSK_HOLD=off\nLSK_MAX_EMUS=2\n' >> "$T/local.conf"
RV="$Q/reservations"; HM='[0-9]{2}:[0-9]{2}-[0-9]{2}:[0-9]{2}'
touch "$T/sdk/emulator/emulator.stay"
st0="$(J state | wc -l)"
NR="$(J queue | sed -n 's#^queue emus \([0-9]*\)/.*#\1#p')"      # the AVDs earlier checks left running (fakeavd)
out="$(J reserve owner=lab-a emus 1 for=20 note=e2e-run)"; rc=$?
rid="$(sed -n 's/^RESERVED \(r[0-9]*\) .*/\1/p' <<<"$out")"; sp="$(sed -n 's/^RESERVED r[0-9]* emus=1 \([0-9:-]*\) .*/\1/p' <<<"$out")"
if [[ $rc == 0 && "$(wc -l <<<"$out")" == 1 && "$(printf '%s\n' "$out" | wc -c)" -le 241 && -n "$rid" && -f "$RV/$rid.json" \
      && "$(stat -c %a "$RV/$rid.json")" == 600 && "$(stat -c %a "$RV")" == 700 ]] \
   && grep -qE "^RESERVED r[0-9]+ emus=1 $HM owner=lab-a note=e2e-run \(an announcement, LSK_RESERVE=note; it ends at [0-9:]{5} unless an AVD of yours starts in it\)$" <<<"$out"
then echo "PASS M-10: reserve emus 1 for=20 note=: RESERVED r<n> emus=1 HH:MM-HH:MM owner= note=, one line within 240 bytes; its file 0600 in a 0700 folder"
else echo "FAIL M-10: reserve emus (exit $rc): $out | $(ls -la "$RV" 2>&1)"; fails=$((fails + 1)); fi
check "M-10: a second open window of one owner: refused" 2 \
  "REFUSE owner=lab-a has $rid already (reserved $sp): one open window an owner; reserve release $rid first" reserve owner=lab-a emus 1 for=5 in=60
check "M-10: for= over 30 min: refused" 2 "REFUSE for=31: a window lasts 1 to 30 min" reserve owner=lab-b emus 1 for=31
check "M-10: in= over 120 min: refused" 2 "REFUSE in=121: a window starts within 120 min" reserve owner=lab-b emus 1 for=5 in=121
check "M-10: more AVDs than LSK_MAX_EMUS: refused" 2 "REFUSE emus 3: 1 to 2, the AVDs $(hostname) runs at once (LSK_MAX_EMUS)" \
  reserve owner=lab-b emus 3 for=5
check "M-10: emus 0: refused" 2 "REFUSE emus 0: 1 to 2" reserve owner=lab-b emus 0 for=5
check "M-10: no for=: refused with the usage" 2 "REFUSE usage: reserve emus <count> for=<minutes, 1 to 30>" reserve owner=lab-b emus 1
check "M-10: a note that is no plain word: refused" 2 "REFUSE usage: reserve emus" reserve owner=lab-b emus 1 for=5 note=a/b
check "M-10: a word twice: refused" 2 "REFUSE usage: reserve emus" reserve owner=lab-b emus 1 for=5 for=6
check "M-10: reserve alone: refused with the usage" 2 "REFUSE usage: reserve emus" reserve
check "M-10: reserve release of no window's name: refused" 2 "REFUSE usage: reserve emus" reserve owner=lab-b release 3
check "M-10: more slots at once than LSK_MAX_EMUS with the windows over it: refused" 2 \
  "the 2 AVD slot(s) are reserved for part of it already (reserved $sp $rid yours owner=lab-a note=e2e-run): reserve list, then another in=" \
  reserve owner=lab-b emus 2 for=10
# at most 2 windows a CLIENT, open or to come, whatever their labels: a third label's refused, naming both and when one
# frees; another CLIENT's goes on
o2="$(J reserve owner=lab-b emus 1 for=5 in=90)"; r2="$(sed -n 's/^RESERVED \(r[0-9]*\) .*/\1/p' <<<"$o2")"
s2="$(sed -n 's/^RESERVED r[0-9]* emus=1 \([0-9:-]*\) .*/\1/p' <<<"$o2")"
o3="$(J reserve owner=lab-c emus 1 for=5 in=100)"; rc=$?; o4="$(PEER=otherpeer JL reserve owner=x emus 1 for=5 in=110)"
r4="$(sed -n 's/^RESERVED \(r[0-9]*\) .*/\1/p' <<<"$o4")"
if [[ -n "$r2" && $rc == 2 && "$o3" == "REFUSE this CLIENT has 2 AVD windows already ($rid $sp, $r2 $s2): at most 2 a CLIENT, whatever its labels; one frees at "?????" (or reserve release r<n>)" \
      && -n "$r4" && "$(printf '%s\n' "$o3" | wc -c)" -le 241 ]]
then echo "PASS M-10: a third window of one CLIENT (another label): refused, naming its 2 and when one frees; another CLIENT's goes on"
else echo "FAIL M-10: 2 windows a CLIENT (exit $rc):"; printf '     %s\n' "$o2" "$o3" "$o4"; fails=$((fails + 1)); fi
J reserve owner=lab-b release "$r2" > /dev/null; PEER=otherpeer JL reserve owner=x release "$r4" > /dev/null
own="$(J queue)"; other="$(PEER=otherpeer JL queue)"
printf 'LSK_QUEUE_NAMES=on\n' >> "$T/local.conf"; named="$(PEER=otherpeer JL queue)"; sed -i '/^LSK_QUEUE_NAMES=on$/d' "$T/local.conf"
if [[ "$(wc -l <<<"$own")" == 2 && "$(wc -l <<<"$other")" == 2 && ${#own} -le 500 \
      && "$own" == *$'\n'"queue emus $NR/2: "*" free | reserved $sp $rid yours owner=lab-a note=e2e-run" \
      && "$other" == *$'\n'"queue emus $NR/2: "*" free | reserved $sp" && "$named" == *" | reserved $sp CLIENT lsktest" \
      && "$other$named" != *"$rid"* && "$other$named" != *lab-a* && "$other$named" != *e2e-run* ]]
then echo "PASS M-10: queue: the window one field of the AVD line: to its CLIENT with number, label, note; to another as its times (LSK_QUEUE_NAMES=on: its name)"
else echo "FAIL M-10: queue with a window:"; printf '     %s\n' "$own" "$other" "$named"; fails=$((fails + 1)); fi
sto="$(J state)"; sth="$(PEER=otherpeer JL state)"
if [[ "$(wc -l <<<"$sto")" == "$st0" && "$(tail -1 <<<"$sto")" == "cursor: "*"; reserved $sp $rid yours" \
      && "$(tail -1 <<<"$sth")" =~ ^cursor:\ [0-9a-f]{8}\.[0-9]+$ && "$sth" != *"$rid"* && "$sth" != *lab-a* ]]
then echo "PASS M-10: state: its CLIENT's window short, a field of its last line (no line more); another CLIENT's state names none"
else echo "FAIL M-10: state with a window ($st0 lines before):"; printf '     %s\n' "$sto" "$sth"; fails=$((fails + 1)); fi
lo="$(J reserve list)"; lh="$(PEER=otherpeer JL reserve list)"
if [[ "$lo" == "reserved $sp $rid yours owner=lab-a note=e2e-run: open until ${sp#*-}; it ends at "*" unless an AVD of yours starts in it"$'\n'"reserve: LSK_RESERVE=note on $(hostname): "* \
      && "$lh" == "reserved $sp"$'\n'"reserve: LSK_RESERVE=note on $(hostname): "* && "$(wc -l <<<"$lh")" == 2 ]]
then echo "PASS M-10: reserve list: its CLIENT's window with where it stands, another CLIENT's as its times; what windows bind there"
else echo "FAIL M-10: reserve list:"; printf '     %s\n' "$lo" "$lh"; fails=$((fails + 1)); fi
check "M-10: reserve release of another label's window: refused, naming any-owner" 2 \
  "REFUSE window $rid ($sp) was reserved by owner=lab-a of this CLIENT (open); to release it anyway: reserve release $rid any-owner" \
  reserve owner=lab-b release "$rid"
out="$(PEER=otherpeer JL reserve owner=x release "$rid" any-owner)"; rc=$?
if [[ $rc == 2 && "$out" == "REFUSE no window $rid of yours on $(hostname) (reserve list)" && -f "$RV/$rid.json" ]]
then echo "PASS M-10: reserve release of another CLIENT's window, any-owner too: refused as none of its own (S-8)"
else echo "FAIL M-10: another CLIENT's release (exit $rc): $out"; fails=$((fails + 1)); fi
# LSK_RESERVE=note: another label's start and another CLIENT's say one note: line and go on; the window stays
ec0="$(wc -l < "$T/sdk/emulator/emulator.calls")"
out="$(J avd owner=lab-b start localavd)"; rc=$?; J avd owner=lab-b stop localavd > /dev/null
out2="$(PEER=otherpeer JL avd start localavd)"; rc2=$?; PEER=otherpeer JL avd stop localavd > /dev/null
if [[ $rc == 0 && $rc2 == 0 && "$(grep -c '^note: ' <<<"$out")" == 1 && "$(grep -c '^note: ' <<<"$out2")" == 1 ]] \
   && grep -qx "note: reserved $sp by owner=lab-a" <<<"$out" && grep -qx "note: reserved $sp by another CLIENT" <<<"$out2" \
   && grep -q '^avd localavd booted as ' <<<"$out" && grep -q '^avd localavd booted as ' <<<"$out2" && [[ -f "$RV/$rid.json" ]]
then echo "PASS M-10: LSK_RESERVE=note: another label's avd start (another CLIENT's: by another CLIENT) says one note: line and boots"
else echo "FAIL M-10: a start beside a window (exits $rc $rc2):"; printf '     %s\n' "$out" "$out2"; fails=$((fails + 1)); fi
# its owner's start inside it: no note; the window keeps no slot (queue: no field), the AVD is in it; avd stop of
# that AVD releases it
out="$(J avd owner=lab-a start localavd)"; rc=$?
q="$(J queue)"; lo="$(J reserve list)"; st="$(J avd owner=lab-a stop localavd)"
if [[ $rc == 0 && "$out" != *"note: "* && "$q" != *"reserved "* && "$lo" == "reserved $sp $rid yours owner=lab-a note=e2e-run: open until ${sp#*-}, in it: avd localavd"$'\n'* \
      && "$st" == *"stopped localavd"$'\n'"released $rid $sp owner=lab-a: its AVD localavd stopped" && ! -e "$RV/$rid.json" \
      && "$(J reserve list)" == "no AVD window reserved on $(hostname)"$'\n'"reserve: "* ]]
then echo "PASS M-10: its owner's AVD started in the window turns it into that AVD's line; avd stop of it says released r<n> and ends it"
else echo "FAIL M-10: the owner's start in its window (exit $rc):"; printf '     %s\n' "$out" "$q" "$lo" "$st"; fails=$((fails + 1)); fi
# LSK_RESERVE=slot, one AVD slot free (beside the AVDs left running): another label's and another CLIENT's start refused
# with the window's end time, never launched; status and queue count the slot as kept; released, the start passes
printf 'LSK_RESERVE=slot\nLSK_MAX_EMUS=%s\n' "$((NR + 1))" >> "$T/local.conf"
out="$(J reserve owner=lab-a emus 1 for=10)"
rid="$(sed -n 's/^RESERVED \(r[0-9]*\) .*/\1/p' <<<"$out")"; sp="$(sed -n 's/^RESERVED r[0-9]* emus=1 \([0-9:-]*\) .*/\1/p' <<<"$out")"
e5="$(sed -n 's/.*; it ends at \([0-9:]*\) unless .*/\1/p' <<<"$out")"     # 5 min after its start: its slot kept till then
ec0="$(wc -l < "$T/sdk/emulator/emulator.calls")"
r1="$(J avd owner=lab-b start localavd)"; rc1=$?; r2="$(PEER=otherpeer JL avd start localavd)"; rc2=$?
cs="$(PEER=otherpeer JL status | grep -o 'can start now: .*')"; qo="$(PEER=otherpeer JL queue | tail -1)"
if [[ "$out" == *"(its slots kept for you while it is open, LSK_RESERVE=slot; "* && $rc1 == 2 && $rc2 == 2 \
      && -n "$e5" && "$r1" == *"REFUSE busy: $(hostname) keeps an AVD slot until $e5 for a window reserved $sp by owner=lab-a (LSK_RESERVE=slot), or until it is released (avd start <avd> queue=<min>)"* \
      && "$r2" == *"REFUSE busy: $(hostname) keeps an AVD slot until $e5 for a window reserved $sp by another CLIENT (LSK_RESERVE=slot), or until it is released (avd start <avd> queue=<min>)"* \
      && "$r2" != *lab-a* && "$cs" == *"emulators 0 (reserved)"* && "$qo" == "queue emus $NR/$((NR + 1)): "*" | free~? | reserved $sp" \
      && "$(wc -l < "$T/sdk/emulator/emulator.calls")" == "$ec0" ]]
then echo "PASS M-10: LSK_RESERVE=slot: another owner's avd start in the open window refused, naming when its slot goes (5 min after its start), never launched; status and queue count it"
else echo "FAIL M-10: slot (exits $rc1 $rc2):"; printf '     %s\n' "$out" "$r1" "$r2" "$cs" "$qo"; fails=$((fails + 1)); fi
rl="$(J reserve owner=lab-a release "$rid")"; r3="$(J avd owner=lab-b start localavd)"; rc3=$?; J avd owner=lab-b stop localavd > /dev/null
if [[ "$rl" == "released $rid emus=1 $sp owner=lab-a" && $rc3 == 0 && "$r3" == *$'\n'"avd localavd booted as "* && "$r3" != *"note: "* ]]
then echo "PASS M-10: ... after reserve release r<n> (released r<n> ..., one line) it passes"
else echo "FAIL M-10: the start after the release:"; printf '     %s\n' "$rl" "$r3"; fails=$((fails + 1)); fi
# with queue=<min> another CLIENT's start waits in line behind the window, and starts at once when it is released
out="$(J reserve owner=lab-a emus 1 for=10)"; rid="$(sed -n 's/^RESERVED \(r[0-9]*\) .*/\1/p' <<<"$out")"
PEER=otherpeer JL avd start localavd queue=1 > "$T/r.out" & rp=$!
upto grep -q "^QUEUED [^ ]* pos=1/[0-9]* .*waits=emus .*; keeps an AVD slot until [0-9:]* for a window reserved " "$T/r.out"; ok=$?
sleep 0.5; waiting="$(kill -0 "$rp" 2>/dev/null && echo yes)"
t1=$SECONDS; J reserve owner=lab-a release "$rid" > /dev/null; wait "$rp"; rc=$?; t2=$((SECONDS - t1))
PEER=otherpeer JL avd stop localavd > /dev/null
if [[ $ok == 0 && $waiting == yes && $rc == 0 && $t2 -lt 8 ]] && grep -q '^avd localavd booted as ' "$T/r.out" && [[ -z "$(ls -A "$Q/emus")" ]]
then echo "PASS M-10: slot: avd start queue=1 of another CLIENT waits in line behind the window (QUEUED names it); released, it starts at once (${t2}s)"
else echo "FAIL M-10: a start in line behind a window (waiting '$ok' '$waiting', exit $rc, ${t2}s): $(cat "$T/r.out")"; fails=$((fails + 1)); fi
# the AVD started in a window stopped by the reaper (idle), no avd stop: the window ends with it (each reader sees its
# AVD run no more; the reaper's pass removes its file), and its slot is another owner's at once
out="$(J reserve owner=lab-a emus 1 for=10)"; rid="$(sed -n 's/^RESERVED \(r[0-9]*\) .*/\1/p' <<<"$out")"
J avd owner=lab-a start localavd > "$T/r.out"; rc=$?; inw="$(J reserve list | head -1)"
python3 -I -c 'import json, sys; p = sys.argv[1]; d = json.load(open(p)); d["last_used"] = 0; json.dump(d, open(p, "w"))' \
  "$T/home/lsk/emus/localavd.json"
printf 'LSK_EMU_IDLE_MIN=1\n' >> "$T/local.conf"
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=_system python3 -I "$JOB" reap >/dev/null 2>&1
sed -i '/^LSK_EMU_IDLE_MIN=1$/d' "$T/local.conf"
gone="$([[ -e "$T/home/lsk/emus/localavd.json" ]] || echo yes)"; lo="$(J reserve list | head -1)"
r3="$(J avd owner=lab-b start localavd)"; rc3=$?; J avd owner=lab-b stop localavd > /dev/null
if [[ $rc == 0 && "$inw" == "reserved "*" $rid yours owner=lab-a: open until "*", in it: avd localavd" && $gone == yes \
      && ! -e "$RV/$rid.json" && "$lo" == "no AVD window reserved on $(hostname)" && $rc3 == 0 && "$r3" == *$'\n'"avd localavd booted as "* \
      && "$r3" != *"note: "* ]]
then echo "PASS M-10: the reaper stops the AVD started in a window (no avd stop): the window ends with it, its slot free at once"
else echo "FAIL M-10: a window whose AVD the reaper stopped (exits $rc $rc3, gone '$gone'):"; printf '     %s\n' "$inw" "$lo" "$r3" "$(ls -A "$RV")"
     fails=$((fails + 1)); fi
# LSK_RESERVE=off: reserve refused, not logged as an error; a window kept from before is shown nowhere
out="$(J reserve owner=lab-z emus 1 for=10)"
printf 'LSK_RESERVE=off\n' >> "$T/local.conf"
n0="$(cat "$T/home/lsk/logs/errors.log" 2>/dev/null | grep -c 'takes no AVD window')"
off="$(J reserve owner=lab-a emus 1 for=5)"; rc=$?
if [[ $rc == 2 && "$off" == "REFUSE $(hostname) takes no AVD window (LSK_RESERVE=off): its user turned reservations off" \
      && "$(cat "$T/home/lsk/logs/errors.log" 2>/dev/null | grep -c 'takes no AVD window')" == "$n0" && "$(J queue)" != *"reserved "* \
      && "$(J state | tail -1)" != *"reserved "* && "$out" == "RESERVED "* ]]
then echo "PASS M-10: LSK_RESERVE=off: reserve refused (not an error for errors.log); a window from before is shown nowhere"
else echo "FAIL M-10: LSK_RESERVE=off (exit $rc): $off | $(J queue)"; fails=$((fails + 1)); fi
# the reaper: an ended window's file (one whose AVD runs no more too), a link named as one (never what it names), a
# crash's old tmp file; a live one, one that ended unused less than 30 min ago (its label waits) and the last number
# given stay
live="$(ls "$RV" | grep '^r[0-9]*\.json$')"; ts="$(date +%s)"
printf '{"id": "r900", "peer": "lsktest", "owner": "", "count": 1, "start": 1, "end": 2, "made": 1, "used": []}' > "$RV/r900.json"
printf '{"id": "r902", "peer": "lsktest", "owner": "q", "count": 1, "start": %s, "end": %s, "made": 1, "used": []}' \
  "$((ts - 400))" "$((ts + 600))" > "$RV/r902.json"
printf '{"id": "r903", "peer": "lsktest", "owner": "q", "count": 1, "start": %s, "end": %s, "made": 1, "used": ["nosuchavd"]}' \
  "$((ts - 60))" "$((ts + 600))" > "$RV/r903.json"
echo keep > "$T/m10.target"; ln -s "$T/m10.target" "$RV/r901.json"; touch -h -d '1 minute ago' "$RV/r901.json"
: > "$RV/.lsk-1.tmp"; touch -d '2 hours ago' "$RV/.lsk-1.tmp"
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=_system python3 -I "$JOB" reap >/dev/null 2>&1
if [[ ! -e "$RV/r900.json" && ! -L "$RV/r901.json" && ! -e "$RV/.lsk-1.tmp" && -n "$live" && -f "$RV/$live" && -f "$RV/last" \
      && "$(cat "$T/m10.target")" == keep && -f "$RV/r902.json" && ! -e "$RV/r903.json" ]]
then echo "PASS M-10: the reaper removes an ended window's file (its AVD gone too), a link named as one (not what it names), an old tmp file; a live one and one ended unused within 30 min stay"
else echo "FAIL M-10: the reaper left: $(ls -A "$RV")"; fails=$((fails + 1)); fi
rm -f "$T/sdk/emulator/emulator.stay" "$T/m10.target"; rm -rf "$RV"; cp "$T/lsk.conf.base" "$T/local.conf"
# in process (the windows' clock moved by the test): the 5 min an unused window lives; the slot it keeps, and from
# whom (LSK_RESERVE=slot); its place against M-9's line: a start in line from before it opened goes first, its owner
# passes the starts that came after; the note line; what each caller sees; release; overlaps; each line at its widest
HOME="$T/home" LSK_HOME="$T/home/lsk" LSK_CONF="$T/local.conf" ANDROID_HOME="$T/sdk" ANDROID_AVD_HOME="$T/avdhome" \
  LSK_PEER=lsktest python3 -I -B - "$JOB" <<'PY' || fails=$((fails + 1))
import importlib.machinery, importlib.util, json, os, sys, time
spec = importlib.util.spec_from_loader("lskjob", importlib.machinery.SourceFileLoader("lskjob", sys.argv[1]))
spec.loader.exec_module(importlib.util.module_from_spec(spec))
from lsk_job import emu, jobio, reserve, settings, tickets
bad = 0
def ok(name, cond):
    global bad
    print(("PASS " if cond else "FAIL ") + name); bad += 0 if cond else 1
said, now = [], [time.time()]
jobio.say = lambda *a: said.append(" ".join(map(str, a)))
reserve.clock = lambda: now[0]
stamp = jobio.proc_stamp(os.getpid())
emus_q, rv = settings.LSK / "queue" / "emus", settings.LSK / "queue" / "reservations"
made = []
def avd_state(avd, peer, owner=""):
    made.append(settings.EMUS / f"m10{avd}.json")
    made[-1].write_text(json.dumps({"avd": f"m10{avd}", "peer": peer, "owner": owner, **stamp, "port": 5592,
                                    "serial": "emulator-5592", "started": 0, "last_used": time.time()}))
def ticket(job, arrived, peer="otherpeer"):
    made.append(emus_q / f"{time.monotonic_ns():019d}-{job}.json")
    made[-1].write_text(json.dumps({"kind": "emus", "job": job, "peer": peer, "arrived": arrived, **stamp}))
    return made[-1]
def as_(peer, owner=""):
    settings.PEER, settings.OWNER = peer, owner
def make(*words):
    n = len(said)
    reserve.make(list(words))
    return said[n]
def clear():
    for f in [*rv.glob("r*.json"), *made]:
        f.unlink(missing_ok=True)
    made.clear()
emus_q.mkdir(parents=True, exist_ok=True)
settings.CONF.update(LSK_MAX_EMUS="1", LSK_RESERVE="note", LSK_QUEUE_NAMES="off")
as_("lsktest", "lab-a")
rid, t0 = make("1", "for=20").split()[1], now[0]
now[0] = t0 + 299
ok("M-10: an unused window lives 299 s after its start", [w["id"] for w in reserve.live(now[0])] == [rid])
now[0] = t0 + 301
ok("M-10: ... and is gone 5 min after it (queue, state, reserve list: none)", reserve.live(now[0]) == [] and reserve.fields(120, {}) == "")
now[0] = t0
clear()
rid = make("1", "for=20").split()[1]
avd_state("w1", "lsktest", "lab-a")
reserve.launched("m10w1", {})
used = json.loads((rv / f"{rid}.json").read_text())["used"]
now[0] = t0 + 600
ok("M-10: an AVD its owner starts in its window is the window's; past 5 min it lives on, keeping no slot (its AVD's line)",
   used == ["m10w1"] and [w["id"] for w in reserve.live(now[0])] == [rid] and reserve.fields(120, reserve.up_now()) == "")
now[0] = t0 + 20 * 60
ok("M-10: ... until its end", reserve.live(now[0]) == [])
now[0] = t0
clear()
settings.CONF.update(LSK_RESERVE="slot")
w = reserve.live(now[0])[0] if make("1", "for=20", "note=e2e") else None
as_("lsktest", "lab-b")
n, kw = reserve.kept({})
ok("M-10: slot: another label's start, the window open: its slot is kept from it", n == 1 and kw["id"] == w["id"])
as_("otherpeer", "x")
ok("M-10: slot: another CLIENT's start too", reserve.kept({})[0] == 1)
as_("local")
ok("M-10: slot: never this host's own user", reserve.kept({})[0] == 0)
as_("lsktest", "")
ok("M-10: slot: a request of its CLIENT with no label goes as before (M-8): not kept", reserve.kept({})[0] == 0)
as_("lsktest", "lab-a")
ok("M-10: slot: its owner: nothing kept, its own window open", reserve.kept({})[0] == 0 and reserve.own_window({})["id"] == w["id"])
(rv / f"{w['id']}.json").write_text(json.dumps({**w, "used": ["w1"]}))
as_("otherpeer", "x")
ok("M-10: slot: once an AVD started in it runs, the window keeps no slot (that AVD holds it)",
   reserve.kept({"w1": ("lsktest", "lab-a")})[0] == 0)
ok("M-10: ... an AVD of that name that another owner started is not the window's: its own runs no more, so the window "
   "ended (a crash, the reaper, any stop: read from the AVDs that run), keeping nothing",
   reserve.kept({"w1": ("otherpeer", "x")})[0] == 0 and reserve.live(now[0], {"w1": ("otherpeer", "x")}) == []
   and reserve.live(now[0], {}) == [] and reserve.state_field({}) == "")
(rv / f"{w['id']}.json").write_text(json.dumps(w))
t_before = ticket("20261220-000001-avd-start-1", w["start"] - 60)
t_after = ticket("20261220-000002-avd-start-2", w["start"] + 10)
tickets.MINE["emus"] = t_before.name
ok("M-10: slot: a start that stood in line before the window opened is not kept out by it", reserve.kept({})[0] == 0)
tickets.MINE["emus"] = t_after.name
ok("M-10: slot: one that came into line after it opened is", reserve.kept({})[0] == 1)
tickets.MINE.pop("emus")
as_("lsktest", "lab-a")
ok("M-10: slot: its owner's start waits behind the start from before its window, not the one after",
   reserve.ahead(reserve.own_window({})) == 1)
tickets.MINE["emus"] = ticket("20261220-000003-avd-start-3", now[0], peer="lsktest").name
class Line:
    def place(self):
        return 99
ok("M-10: slot: ... in line too: its place counts only the start from before (2, where the line says 3)", reserve.place(Line()) == 2)
tickets.MINE.pop("emus")
for f in made[:]:
    if f.parent == emus_q:
        f.unlink(); made.remove(f)
as_("peer2", "lab-c")
make("1", "for=5", "in=30")
as_("lsktest", "lab-b")
ok("M-10: slot: a window still to open keeps nothing yet", reserve.kept({})[0] == 1)
settings.CONF["LSK_RESERVE"] = "note"
ok("M-10: note: a window keeps nothing", reserve.kept({})[0] == 0 and reserve.own_window({}) is None)
reserve.NOTED.clear()
note, again = reserve.start_note({}), reserve.start_note({})
ok(f"M-10: note: another label's start: one line, the soonest window, the rest counted, once a job: {note}",
   note == f"note: reserved {reserve.span(w)} by owner=lab-a (+1 more: reserve list)" and again == "")
as_("otherpeer", "x"); reserve.NOTED.clear()
ok("M-10: note: another CLIENT's start: by another CLIENT, never a label",
   reserve.start_note({}) == f"note: reserved {reserve.span(w)} by another CLIENT (+1 more: reserve list)")
settings.CONF["LSK_QUEUE_NAMES"] = "on"; reserve.NOTED.clear()
ok("M-10: note: LSK_QUEUE_NAMES=on: by CLIENT <name>, never a label",
   reserve.start_note({}) == f"note: reserved {reserve.span(w)} by CLIENT lsktest (+1 more: reserve list)")
settings.CONF["LSK_QUEUE_NAMES"] = "off"
as_("lsktest", "lab-d")
try:
    make("1", "for=10", "in=32"); ok("M-10: a window over a full one for part of it: refused", False)
except jobio.Refuse as e:
    ok("M-10: a window over a full one for part of it: refused", "AVD slot(s) are reserved for part of it already" in str(e))
ok("M-10: ... one after it is taken", make("1", "for=10", "in=36").startswith("RESERVED "))
clear()
settings.CONF.update(LSK_MAX_EMUS="10", LSK_RESERVE="slot")
(rv / "last").write_text("999999990\n")
as_("lsktest", "x" * 32)
widest = make("10", "for=30", "in=120", "note=" + "n" * 24)
ww = reserve.live(now[0])[0]
named = [reserve.kept_refusal(1, ww, reserve.AVD_HINT)]
host, settings.HOST = settings.HOST, "h" * 64
lines = [widest]
for peer, names, kw in (("d" * 32, "on", {**ww, "peer": "c" * 32}), ("lsktest", "off", ww)):
    as_(peer, "y" * 32); settings.CONF["LSK_QUEUE_NAMES"] = names
    lines += ["REFUSE " + reserve.kept_refusal(10, kw, reserve.AVD_HINT) + reserve.AVD_HINT,
              "REFUSE " + emu.test_refusal(reserve.kept_refusal(10, kw, reserve.TEST_HINT), "a" * 64)]
ok(f"M-10: at their widest (a 64-character host, 32-character labels and names): RESERVED {len(widest.encode())} bytes, "
   f"the kept refusals {max(len(x.encode()) for x in lines[1:])}: one line each within 240, the end time first, the hint whole",
   all(len(x.encode()) <= 240 and "\n" not in x for x in lines)
   and all(x.startswith(f"REFUSE busy: {'h' * 64} keeps 10 AVD slots until {reserve.hhmm(ww['start'] + 300)} for a window reserved ")
           and x.endswith((reserve.AVD_HINT, reserve.TEST_HINT)) for x in lines[1:])
   and named[0].endswith(f" by owner={'x' * 32} (LSK_RESERVE=slot), or until it is released"))
settings.HOST = host; settings.CONF["LSK_QUEUE_NAMES"] = "off"
as_("local")
(rv / f"{ww['id']}.json").rename(rv / "r999999998.json.aside")
(rv / "r999999998.json").write_text(json.dumps({**ww, "id": "r999999998", "peer": "c" * 32}))
fl = reserve.fields(reserve.FIELD_MAX, {})
ok(f"M-10: this host's user: another CLIENT's widest window (32-character name) shown without its note, never only "
   f"a count: {fl}", fl == f"reserved {reserve.span(ww)} emus=10 r999999998 CLIENT {'c' * 32} owner={'x' * 32}"
   and len(fl.encode()) <= reserve.FIELD_MAX)
(rv / "r999999998.json").unlink()
(rv / "r999999998.json.aside").rename(rv / f"{ww['id']}.json")
for i in range(9):
    as_(f"peer{i}", f"own{i}")
    make("1", "for=30", f"in={i}")
as_("lsktest")
fl = reserve.fields(reserve.FIELD_MAX, {})
ok(f"M-10: ten windows: the field within its {reserve.FIELD_MAX} bytes, the rest counted: {fl}",
   len(fl.encode()) <= reserve.FIELD_MAX and fl.endswith(" more"))
clear()
# the end times: a window shorter than 5 min ends at its end (RESERVED says so, no "unless"); a kept slot is named until
# 5 min after its start, or the window's end if sooner
settings.CONF.update(LSK_MAX_EMUS="2", LSK_RESERVE="slot")
as_("lsktest", "lab-a")
short = make("1", "for=3")
ws = reserve.live(now[0], {})
ok(f"M-10: for=3: RESERVED says it ends at its end: {short}",
   short.endswith(f"(its slots kept for you while it is open, LSK_RESERVE=slot; it ends at {reserve.hhmm(ws[0]['end'])})")
   and f"until {reserve.hhmm(ws[0]['end'])} for a window" in reserve.kept_refusal(1, ws[0], reserve.AVD_HINT))
as_("lsktest", "lab-b")
long_ = make("1", "for=20")
wl = [w for w in reserve.live(now[0], {}) if w["owner"] == "lab-b"][0]
ok("M-10: for=20: the kept slot named until 5 min after its start",
   f"until {reserve.hhmm(wl['start'] + 300)} for a window" in reserve.kept_refusal(1, wl, reserve.AVD_HINT)
   and long_.endswith(f"it ends at {reserve.hhmm(wl['start'] + 300)} unless an AVD of yours starts in it)"))
# state: this CLIENT's windows short (no label, no note), within STATE_MAX: two, or one and a count; none of another's
as_("peer3", "z"); make("1", "for=20", "in=60")
as_("lsktest")
sf = reserve.state_field({})
ok(f"M-10: state's field: this CLIENT's two windows short, another CLIENT's none: {sf}",
   sf == f"reserved {reserve.span(ws[0])} {ws[0]['id']} yours, reserved {reserve.span(wl)} {wl['id']} yours"
   and len(sf.encode()) <= reserve.STATE_MAX)
(rv / "r999999999.json").write_text(json.dumps({**wl, "id": "r999999999", "count": 2, "owner": "lab-x"}))
sf = reserve.state_field({})
ok(f"M-10: ... three (one placed by hand, widest number, 2 slots): one named, the rest counted: {sf}",
   sf == f"reserved {reserve.span(ws[0])} {ws[0]['id']} yours, +2 more" and len(sf.encode()) <= reserve.STATE_MAX)
clear()
# 2 windows a CLIENT; a label whose window ended unused reserves again 30 min after that end, and only it
def attempt(*words):
    try:
        return make(*words)
    except jobio.Refuse as e:
        return f"REFUSE {e}"
settings.CONF.update(LSK_MAX_EMUS="4", LSK_RESERVE="note")
t0 = now[0]
as_("lsktest", "lab-a"); first = make("1", "for=20")
wa = reserve.live(now[0], {})[0]
as_("lsktest", "lab-b"); make("1", "for=20", "in=30")
as_("lsktest", "lab-c")
ok("M-10: a third window of a CLIENT: refused, when one frees (5 min after the first's start, unused)",
   attempt("1", "for=5", "in=60") == f"REFUSE this CLIENT has 2 AVD windows already ({wa['id']} {reserve.span(wa)}, "
   f"{reserve.live(now[0], {})[1]['id']} {reserve.span(reserve.live(now[0], {})[1])}): at most 2 a CLIENT, whatever its "
   f"labels; one frees at {reserve.hhmm(wa['start'] + 300)} (or reserve release r<n>)")
now[0] = t0 + 301
as_("lsktest", "lab-a")
cool = attempt("1", "for=5", "in=60")
ok(f"M-10: its window ended unused: the label waits 30 min: {cool}",
   cool == f"REFUSE window {wa['id']} ({reserve.span(wa)}) of owner=lab-a ended unused at {reserve.hhmm(wa['start'] + 300)}: "
   f"owner=lab-a may reserve again at {reserve.hhmm(wa['start'] + 2100)} (30 min after a window ends unused)")
as_("_system"); reserve.sweep()
ok("M-10: ... the reaper keeps its file till then", (rv / f"{wa['id']}.json").exists())
as_("lsktest", "lab-c")
ok("M-10: ... another label of that CLIENT reserves (the ended window counts no more)", attempt("1", "for=5", "in=60").startswith("RESERVED "))
for w in reserve.live(now[0], {}):
    (rv / f"{w['id']}.json").unlink()
now[0] = t0 + 2101
as_("lsktest", "lab-a")
ok("M-10: ... and the label 30 min after that end", attempt("1", "for=5", "in=60").startswith("RESERVED "))
as_("_system"); reserve.sweep()
ok("M-10: ... then the reaper removes that file", not (rv / f"{wa['id']}.json").exists())
clear()
as_("lsktest", "lab-a"); wr = make("1", "for=20").split()[1]; reserve.release([wr])
avd_state("w2", "lsktest", "lab-a"); rid = make("1", "for=20").split()[1]; reserve.launched("m10w2", {})
made[-1].unlink()
now[0] += 301
ok("M-10: no wait after a window released, nor after one whose AVD stopped", attempt("1", "for=5", "in=60").startswith("RESERVED "))
clear()
now[0] = t0
# reserve list at its widest (this host's user: 20 windows of 10 CLIENTs, 64-character host, names, labels, notes, each
# window open with two 64-character AVDs in it): its lines within LIST_BYTES with the count of the rest, then the mode
# line: within the reserve-list cap (client/tests/answer-caps.tsv: 12 lines, 1700 bytes)
settings.CONF.update(LSK_MAX_EMUS="99", LSK_RESERVE="slot", LSK_QUEUE_NAMES="on")
(rv / "last").write_text("999999900\n")
for i in range(10):
    for j in range(2):
        peer, label = "c" * 31 + str(i), "x" * 31 + str(j)
        as_(peer, label); make("4", "for=30", "note=" + "n" * 24)
        for k in range(2):
            avd = "a" * 58 + f"{i}{j}{k}"
            avd_state(avd, peer, label)
            reserve.launched(f"m10{avd}", reserve.up_now())
host, settings.HOST = settings.HOST, "h" * 64
as_("local")
n = len(said); reserve.show_list(); shown = said[n:]
text = "".join(x + "\n" for x in shown)
settings.HOST = host
ok(f"M-10: reserve list at its widest: {len(shown)} lines, {len(text.encode())} bytes (<= 12, 1700), the rest a count",
   len(shown) <= 12 and len(text.encode()) <= 1700 and shown[-1].startswith("reserve: LSK_RESERVE=slot on ")
   and shown[-2].startswith("reserved: +") and ", in it: avd " in shown[0]
   and len("".join(x + "\n" for x in shown[:-1]).encode()) <= reserve.LIST_BYTES)
settings.CONF["LSK_QUEUE_NAMES"] = "off"
clear()
(rv / "last").unlink()
sys.exit(1 if bad else 0)
PY

R="$(dirname "$(dirname "$JOB")")"
# M-13: jobs kind= takes the kinds jobio.JOB_KINDS lists: each record this smoke's jobs wrote is of one of them (a new
# kind of job goes into that list too)
out="$(python3 -I - "$T/home/lsk/jobs" "$R/server/lsk_job/jobio.py" <<'EOF'
import ast, pathlib, re, sys
tree = ast.parse(pathlib.Path(sys.argv[2]).read_text())
kinds = next(ast.literal_eval(n.value) for n in tree.body
             if isinstance(n, ast.Assign) and getattr(n.targets[0], "id", "") == "JOB_KINDS")
seen = {m.group(1) for f in pathlib.Path(sys.argv[1]).glob("*.json")
        if (m := re.match(r"^[0-9]{8}-[0-9]{6}-([a-z-]{1,24})-[0-9]{1,10}\.json$", f.name))}
print(len(seen), " ".join(sorted(seen - set(kinds))))
EOF
)"
# and each gradle or test record the real jobs wrote names its project second (what jobs kind= ends a row with,
# project=), never an owner= word: a build of this run is one of them
pj="$(python3 -I - "$T/home/lsk/jobs" <<'EOF'
import json, pathlib, re, sys
recs = [json.loads(f.read_text()) for f in pathlib.Path(sys.argv[1]).glob("*-gradle-*.json")] \
     + [json.loads(f.read_text()) for f in pathlib.Path(sys.argv[1]).glob("*-test-*.json")]
recs = [d for d in recs if "cmd" in d]      # a record with words (one made by hand to test records alone has none)
bad = [d.get("id") for d in recs if not (isinstance(d.get("cmd"), list) and len(d["cmd"]) > 1
       and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", str(d["cmd"][1])) and not any(str(w).startswith("owner=") for w in d["cmd"]))]
print(len(recs), " ".join(map(str, bad[:3])))
EOF
)"
[[ "${pj%% *}" -ge 5 && -z "${pj#* }" ]] && echo "PASS M-13: every gradle and test record of this run names its project second, no owner= word (${pj%% *} records)" \
  || { echo "FAIL M-13: gradle or test records without their project second: $pj"; fails=$((fails + 1)); }
[[ "${out%% *}" -ge 4 && -z "${out#* }" ]] && echo "PASS M-13: every job record of this run is of a kind jobs kind= takes (${out%% *} kinds)" \
  || { echo "FAIL M-13: kinds of records that jobio.JOB_KINDS lacks: $out"; fails=$((fails + 1)); }

# SETTINGS.md names every key Lanstoke reads from lsk.local.conf: lsk-job's, lsk-server.sh's, the gate's, the client's, the installers'
keys="$( { grep -oE '"(LSK|ANDROID)_[A-Z_]+": ' "$R/server/lsk_job/settings.py" | tr -d '": '
           grep -oE '\^\([A-Z_|]+\)\$' "$R/server/lsk-server.sh" | tr -d '^()$' | tr '|' '\n'
           grep -oE 'conf\("LSK_[A-Z_]+' "$R/server/lsk-ssh-gate" | cut -d'"' -f2
           grep -oE 'conf_get LSK_[A-Z_]+' "$R/client/lsk-client.sh" | cut -d' ' -f2
           grep -oE 'conf\.get\("(LSK|ANDROID)_[A-Z_]+' "$R/lib/lsk_setup.py" | cut -d'"' -f2; } | sort -u)"
missing="$(for k in $keys; do grep -q "\`$k\`" "$R/SETTINGS.md" || echo "$k"; done)"
if [[ $(wc -w <<<"$keys") -ge 35 && -z "$missing" ]]; then echo "PASS SETTINGS.md: all $(wc -w <<<"$keys") keys Lanstoke reads are there"
else echo "FAIL SETTINGS.md: $(wc -w <<<"$keys") keys found; missing: $(echo $missing)"; fails=$((fails + 1)); fi

# The CLIENT skill names everything a CLIENT can ask for: every job, job word, device action, shell command, logcat
# buffer, Gradle word, avd create setting, GPU mode, sdk install package and lsk-client.sh command, read from the code
out="$(python3 -I "$R/server/tests/skill-coverage.py" "$R" 2>&1)"; rc=$?
if [[ $rc == 0 ]]; then echo "PASS skill: $(tail -1 <<<"$out"), each named in the CLIENT skill"
else echo "FAIL skill: the CLIENT skill lacks what the code takes (exit $rc):"; echo "$out"; fails=$((fails + 1)); fi
# The protocol (ROADMAP Step 2d): what each side reads and sends, read from the code, is what PROTOCOL holds for its
# number; a job word, a verdict line or an exit code that changed under the same number fails (CONTRIBUTING.md)
out="$(python3 -I "$R/server/tests/protocol-surface.py" "$R" 2>&1)"; rc=$?
if [[ $rc == 0 ]]; then echo "PASS protocol: $(tail -1 <<<"$out"), each side's as PROTOCOL holds it for its number"
else echo "FAIL protocol: the code's protocol is not the one PROTOCOL holds for its number (exit $rc):"; echo "$out"; fails=$((fails + 1)); fi
# ... and it catches what it must: a changed exit code at one call site, a removed announcement, a word cut from
# NEVER_REFUSED, a changed verdict word (in the call or where it is set), the gate's stream word renamed (each made
# alone in a copy of the code)
out="$(python3 -I "$R/server/tests/protocol-surface.py" "$R" --selftest 2>&1)"; rc=$?
if [[ $rc == 0 ]]; then echo "PASS protocol self-test: $(tail -1 <<<"$out")"
else echo "FAIL protocol self-test: a change the protocol check must catch passes it (exit $rc):"; echo "$out"; fails=$((fails + 1)); fi
# A brief answer (lsk-client.sh, M-2) keeps only the lines client/answer-lines.tsv names: each line lsk-job, lsk-server
# and the gate can send is kept or dropped there by name, or a new one would vanish from brief answers unseen
out="$(python3 -I "$R/client/tests/answer-lines.py" "$R" 2>&1)"; rc=$?
if [[ $rc == 0 ]]; then echo "PASS answer lines: $(tail -1 <<<"$out")"
else echo "FAIL answer lines: client/answer-lines.tsv does not decide every line the SERVER sends (exit $rc):"; echo "$out"; fails=$((fails + 1)); fi

echo "### $fails failed"
exit $((fails > 0))

# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""Release signing on this CLIENT (Step 1.8): lsk-client.sh sign and the signing half of lsk-client.sh release.

A release bundle or APK is built on the SERVER without a key (signing material never goes there, L-23) and signed
here with the upload key. Nothing is sent anywhere. The passwords live in this process only: read from the
project's properties file, else LSK_STORE_PASS / LSK_KEY_PASS, else at a terminal with no echo; they reach keytool,
jarsigner and apksigner only as environment variables of that one child (-storepass:env, --ks-pass env:), never in
argv, a file or any output. Bash never holds them (a `bash -x` would print them).

sign: <name>-signed.<ext> next to the input (out=<dir>: there); the input stays. A file already signed, or an
output that exists, is refused (exit 2) unless `again` (the old signatures are removed first). One line a file:
  signed: <path> (<size>) sha256=<64 hex> cert sha256=<the certificate's SHA-256, as keytool and Play show it>
release: every unsigned .aab/.apk of a release variant under <results-dir> (a pulled _out/<job-id>/) is signed into
<results-dir>/signed/; one the build signed must carry the upload key; the pulled mapping.txt and native debug
symbols are named. Exit 0 all signed, 1 a failure (a line says why, never with a password), 2 a refusal."""
import getpass
import hashlib
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import warnings
import zipfile

USAGE = """\
  lsk-sign.py sign <file.aab|file.apk>... [ks=<keystore>] [alias=<alias>] [props=<file>] [again]
                   [out=<dir>] [project=<dir>]
  lsk-sign.py release <results-dir> <project-dir> [ks=<keystore>] [alias=<alias>] [props=<file>] [again]"""
PASS_VARS = ("LSK_STORE_PASS", "LSK_KEY_PASS")
PROPS_NAMES = ("signing.properties", "keystore.properties")
SIG_FILE = re.compile(r"^META-INF/[^/]+\.(SF|RSA|DSA|EC)$", re.I)
JAVA_EN = ["-J-Duser.language=en", "-J-Duser.country=US"]    # the JDK words its messages in the user's language
# jarsigner -verify -strict exits 4 for a self-signed certificate, as every upload key is; but also for an expired
# or not yet valid one, or a disabled algorithm: only these two lines of its Error: block are an upload key's
SELF_SIGNED_ERRORS = ("certificate chain is invalid", "certificate chain is not validated",
                      "signer certificate is self-signed")


class Fail(Exception):
    """exit 1 (a signing failure) or 2 (a refusal) with one line"""
    def __init__(self, line, code=1):
        super().__init__(line)
        self.code = code


SECRETS = []


def mask(text):
    """a tool's message with every password in it replaced, however short (an old keystore's may be): what a tool says
    is shown only through this; Lanstoke's own lines never hold a password"""
    for s in sorted(SECRETS, key=len, reverse=True):
        text = text.replace(s, "***")
    return text


def say(line):
    print(line, flush=True)


def mb(n):
    return f"{n / 1e6:.1f} MB"


def fp_colon(hexd):
    """AB:CD:... (keytool's and Play Console's form) of a hex digest in any form"""
    h = re.sub(r"[^0-9A-Fa-f]", "", hexd).upper()
    return ":".join(h[i:i + 2] for i in range(0, len(h), 2))


# ---------------------------------------------------------------- the properties file (as java.util.Properties)
def read_properties(path):
    """java.util.Properties' format: # and ! comments, = : or blanks between key and value, a line continued by an odd
    number of trailing backslashes, \\t \\n \\r \\f \\uXXXX escapes; CR, LF or CRLF line ends"""
    with open(path, "rb") as f:
        text = f.read().decode("latin-1")
    props, logical, cont = {}, [], False
    for raw in re.split(r"\r\n|\r|\n", text):
        line = raw.lstrip(" \t\f")
        if not cont and (not line or line[0] in "#!"):
            continue
        trail = len(line) - len(line.rstrip("\\"))
        if trail % 2:
            logical.append(line[:-1])
            cont = True
            continue
        logical.append(line)
        cont = False
        k, v = split_property("".join(logical))
        props[k] = v
        logical = []
    if logical:
        k, v = split_property("".join(logical))
        props[k] = v
    return props


def unescape(s):
    out, i = [], 0
    while i < len(s):
        c = s[i]
        if c == "\\" and i + 1 < len(s):
            n = s[i + 1]
            if n == "u" and re.match(r"[0-9A-Fa-f]{4}", s[i + 2:i + 6]):
                out.append(chr(int(s[i + 2:i + 6], 16)))
                i += 6
                continue
            out.append({"t": "\t", "n": "\n", "r": "\r", "f": "\f"}.get(n, n))
            i += 2
            continue
        out.append(c)
        i += 1
    return "".join(out)


def split_property(line):
    i = 0
    while i < len(line):
        c = line[i]
        if c == "\\":
            i += 2
            continue
        if c in "=: \t\f":
            break
        i += 1
    key = line[:i]
    rest = line[i:].lstrip(" \t\f")
    if rest[:1] in ("=", ":"):                            # one = or : after the key (and its blanks) is the separator
        rest = rest[1:].lstrip(" \t\f")
    return unescape(key), unescape(rest)


ROOT_FILES = ("gradlew", "settings.gradle", "settings.gradle.kts")
JOB_ID = re.compile(r"^[0-9]{8}-[0-9]{6}-[a-z-]+-[0-9]+$")    # lsk-client.sh's JOB_ID_RE: a pulled _out/<job-id>/
PULLED_MARK = ".lsk-pulled"    # lsk-client.sh pull of a path through _out leaves it in the folder the results filled


def results_mark(d):
    """d is a pulled results folder: it holds .lsk-pulled (pull _out/<id> <dir>), or it is a .lsk folder or one
    named as a job id (.lsk/out/<id>/, $LSK_OUT/<project>/<id>/)"""
    name = os.path.basename(d)
    return os.path.lexists(os.path.join(d, PULLED_MARK)) or name == ".lsk" or bool(JOB_ID.match(name))


def up_to_home(d):
    """d and the folders above it, below the home folder or /"""
    homes = {os.path.abspath(os.path.expanduser("~")), os.path.realpath(os.path.expanduser("~"))}
    chain = []
    while d not in homes and d != os.path.dirname(d):
        chain.append(d)
        d = os.path.dirname(d)
    return chain


def in_results(path):
    """the outermost pulled results folder path lies in (as written, or through its links), else None"""
    for p in dict.fromkeys((os.path.abspath(path), os.path.realpath(path))):
        marks = [d for d in up_to_home(os.path.dirname(p)) if results_mark(d)]
        if marks:
            return marks[-1]
    return None


def project_root(start):
    """(start's project root: the first folder from start up with gradlew or settings.gradle[.kts], or None when
    there is none below the home folder or /; the outermost pulled results folder the walk started above, or None).
    A pulled results tree never counts, whatever it holds (the SERVER wrote it, a gradlew too): the walk starts above
    it. The path is taken as written, not through its links."""
    chain = up_to_home(os.path.abspath(start))
    marks = [i for i, x in enumerate(chain) if results_mark(x)]
    cut = chain[max(marks)] if marks else None
    if marks:
        chain = chain[max(marks) + 1:]
    for x in chain:
        if any(os.path.isfile(os.path.join(x, r)) for r in ROOT_FILES):
            return x, cut
    return None, cut


def find_props(starts):
    """(a start's project's signing.properties or keystore.properties, or None; the project roots found; the pulled
    results folders the walks started above). Only in the root's app/ folder, then in the root: never in the folder
    of a file to sign or one between it and the root, which a build or a pull of results may have filled"""
    roots, cuts = [], []
    for start in starts:
        root, cut = project_root(start)
        if cut:
            cuts.append(cut)
        if not root:
            continue
        roots.append(root)
        for d in (os.path.join(root, "app"), root):
            for n in PROPS_NAMES:
                p = os.path.join(d, n)
                if os.path.isfile(p):
                    return p, roots, cuts
    return None, roots, cuts


def refuse_pulled(path, shown):
    """refused (exit 2): a keystore or properties file in pulled results, however it was named"""
    r = in_results(path)
    if r:
        raise Fail(f"no key taken from pulled results: {shown} is in {r}, which holds what a pull of the SERVER's "
                   "results brought (.lsk-pulled, .lsk/ or a job's folder), and what the SERVER sends never signs: keep "
                   "the key and its properties file in the project, outside the folders results are pulled into", 2)


# ---------------------------------------------------------------- the tools
def java_tool(name):
    """keytool or jarsigner: $JAVA_HOME/bin, else PATH, else Android Studio's bundled JDK"""
    cands = []
    if os.environ.get("JAVA_HOME"):
        cands.append(os.path.join(os.environ["JAVA_HOME"], "bin", name))
    w = shutil.which(name)
    if w:
        cands.append(w)
    for jbr in ("/opt/android-studio/jbr", os.path.expanduser("~/android-studio/jbr"),
                "/snap/android-studio/current/jbr", "/Applications/Android Studio.app/Contents/jbr/Contents/Home"):
        cands.append(os.path.join(jbr, "bin", name))
    for c in cands:
        if os.path.isfile(c) and os.access(c, os.X_OK):
            return c
    raise Fail(f"no {name} on this CLIENT: set JAVA_HOME to a JDK (Android Studio's jbr folder is one), or put {name} on PATH")


def version_key(name):
    m = re.match(r"^(\d+)\.(\d+)\.(\d+)(?:[-_ ]?rc(\d+))?$", name)
    if not m:
        return None
    major, minor, patch, rc = m.groups()
    return int(major), int(minor), int(patch), (int(rc) if rc else 10 ** 6)


def build_tools():
    """the newest complete build-tools folder holding apksigner and zipalign, of $ANDROID_HOME, else ~/Android/Sdk
    (~/Library/Android/sdk on macOS); complete: its package.xml or source.properties is there"""
    sdks = [os.environ.get("ANDROID_HOME") or os.path.expanduser("~/Android/Sdk"), os.path.expanduser("~/Library/Android/sdk")]
    for sdk in sdks:
        bt = os.path.join(sdk, "build-tools")
        if not os.path.isdir(bt):
            continue
        best = None
        for v in os.listdir(bt):
            d, k = os.path.join(bt, v), version_key(v)
            if k is None or not any(os.path.isfile(os.path.join(d, f)) for f in ("package.xml", "source.properties")):
                continue
            if all(os.access(os.path.join(d, t), os.X_OK) for t in ("apksigner", "zipalign")) and (best is None or k > best[0]):
                best = (k, d)
        if best:
            return best[1]
    raise Fail(f"no apksigner and zipalign on this CLIENT: no complete build-tools in {sdks[0]}/build-tools "
               "(ANDROID_HOME names the SDK; Android Studio's SDK Manager installs build-tools)")


def clean_env(**extra):
    env = {k: v for k, v in os.environ.items() if k not in PASS_VARS}
    env.update(extra)
    return env


def run(argv, secrets=False, path_first=None):
    """a tool's run: its output (stdout and stderr) and exit code. With secrets, the two passwords are in its
    environment as LSK_STORE_PASS and LSK_KEY_PASS, for this one child; never in its argv."""
    extra = {}
    if secrets:
        extra = {"LSK_STORE_PASS": KEY["store_pass"], "LSK_KEY_PASS": KEY["key_pass"]}
    env = clean_env(**extra)
    if path_first:
        env["PATH"] = path_first + os.pathsep + env.get("PATH", "")
    try:
        r = subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
    except OSError as e:
        raise Fail(f"{os.path.basename(argv[0])} did not run: {e}")
    return r.returncode, r.stdout.decode("utf-8", "replace")


def first_error(text, default):
    for line in text.splitlines():
        s = line.strip()
        if s and not s.startswith(("at ", "Warning:", "...")):
            return mask(s)[:300]
    return default


# ---------------------------------------------------------------- the key
KEY = {}


def ask(prompt):
    """a password typed at a terminal with no echo; None without one: stdin not a terminal, no /dev/tty to open, or
    no way to turn its echo off (getpass would then read it with echo, after a GetPassWarning: an error here)"""
    if not sys.stdin.isatty():
        return None
    try:
        os.close(os.open("/dev/tty", os.O_RDWR | os.O_NOCTTY))
    except OSError:
        return None
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("error", getpass.GetPassWarning)
            return getpass.getpass(prompt, stream=sys.stderr)
    except (EOFError, OSError, getpass.GetPassWarning):
        return None


def find_key(words, inputs, project):
    """sets KEY: ks, alias (may be None: the keystore's one key), store_pass, key_pass, where (what it came from).
    Without ks= or props=, the properties file is the project's own, in its root's app/ or its root: the root above
    <project> (release: the CLIENT's project folder; sign: project=), else above each input's folder; never in or
    above a folder that is no project's, never in a pulled results tree"""
    props_path = words.get("props")
    if props_path:
        refuse_pulled(props_path, f"props={props_path}")
        if not os.path.isfile(props_path):
            raise Fail(f"no key found: props={props_path} is no file")
    elif not words.get("ks"):
        starts = [project] if project else list(dict.fromkeys(os.path.dirname(os.path.abspath(f)) for f in inputs))
        props_path, roots, cuts = find_props(starts)
        if not roots:
            pulled = f"; pulled results: {', '.join(dict.fromkeys(cuts))}" if cuts else ""
            raise Fail(f"no key found: {' or '.join(starts)} is in no project (no gradlew or settings.gradle there or "
                       f"above it, outside a pulled results folder{pulled}): give ks=<keystore> (and alias=<alias>), or "
                       "props=<file>")
        if not props_path:
            raise Fail("no key found: no signing.properties or keystore.properties in " + " or ".join(roots)
                       + " (its root) or its app/: give ks=<keystore> (and alias=<alias>), or props=<file>")
        refuse_pulled(props_path, props_path)                           # through a link, say
    props = read_properties(props_path) if props_path else {}
    ks = words.get("ks")
    if not ks:
        sf = props.get("storeFile", "").strip()
        if not sf:
            raise Fail(f"no key found: {props_path} has no storeFile; give ks=<keystore> alias=<alias>")
        ks = sf if os.path.isabs(sf) else os.path.join(os.path.dirname(os.path.abspath(props_path)), sf)
        refuse_pulled(ks, f"{ks} (storeFile in {props_path})")
        if not os.path.isfile(ks):
            raise Fail(f"no key found: no keystore at {ks} (storeFile={sf} in {props_path}, taken against its folder); "
                       "ks=<keystore> names it")
    else:
        refuse_pulled(ks, f"ks={ks}")
        if not os.path.isfile(ks):
            raise Fail(f"no key found: ks={ks} is no file")
    alias = words.get("alias") or props.get("keyAlias", "").strip() or None
    where = props_path or "LSK_STORE_PASS"
    sp = props.get("storePassword")
    if not sp:
        sp, where = os.environ.get("LSK_STORE_PASS"), "LSK_STORE_PASS"
    if not sp:
        sp, where = ask(f"store password of {ks}: "), "the terminal"
    if not sp:
        raise Fail(f"no store password for {ks}: storePassword in {props_path or 'the properties file'}, LSK_STORE_PASS, "
                   "or run it at a terminal")
    kp = props.get("keyPassword") or os.environ.get("LSK_KEY_PASS") or None
    kp_given = kp is not None
    if kp is None:
        kp = ask("key password (Enter: the store password): ") or None
        kp_given = kp is not None
    if kp is None:
        kp = sp                       # a PKCS12 keystore (keytool's default) has one password for both
    SECRETS[:] = [s for s in (sp, kp) if s]
    KEY.update(ks=ks, alias=alias, store_pass=sp, key_pass=kp, key_pass_given=kp_given, where=where, props=props_path)


def keytool_list(keytool, alias=None):
    argv = [keytool, *JAVA_EN, "-list", "-v", "-keystore", KEY["ks"], "-storepass:env", "LSK_STORE_PASS"]
    if alias:
        argv += ["-alias", alias]
    rc, out = run(argv, secrets=True)
    if rc != 0:
        if re.search(r"password was incorrect|Integrity check failed|tampered with|BadPaddingException", out):
            raise Fail(f"wrong store password for {KEY['ks']} (from {KEY['where']})")
        if alias and re.search(r"Alias <[^>]*> does not exist", out):
            raise Fail(f"no key {alias} in {KEY['ks']}; its keys: {', '.join(private_aliases(keytool)) or 'none'}")
        raise Fail(f"keytool could not read {KEY['ks']}: {first_error(out, 'exit ' + str(rc))}")
    return out


def private_aliases(keytool):
    """the keystore's private keys (its store password already passed keytool_list)"""
    _, out = run([keytool, *JAVA_EN, "-list", "-v", "-keystore", KEY["ks"], "-storepass:env", "LSK_STORE_PASS"], secrets=True)
    names, cur = [], None
    for line in out.splitlines():
        m = re.match(r"^Alias name: (.*)$", line)
        if m:
            cur = m.group(1).strip()
        elif cur and re.match(r"^Entry type: PrivateKeyEntry", line):
            names.append(cur)
    return names


def key_fingerprint(keytool):
    """the key's alias (the keystore's only key when none was named) and its certificate's SHA-256 (hex)"""
    if not KEY["alias"]:
        keytool_list(keytool)          # the store password first
        names = private_aliases(keytool)
        if len(names) != 1:
            raise Fail(f"which key of {KEY['ks']}? alias=<{' | '.join(names) or 'none: it holds no private key'}>")
        KEY["alias"] = names[0]
    out = keytool_list(keytool, KEY["alias"])
    if not re.search(r"^Entry type: PrivateKeyEntry", out, re.M):
        raise Fail(f"{KEY['alias']} in {KEY['ks']} holds no private key")
    m = re.search(r"^\s*SHA-?256:\s*([0-9A-Fa-f:]{64,})", out, re.M)
    if not m:
        raise Fail(f"keytool named no SHA-256 for {KEY['alias']} in {KEY['ks']}")
    return re.sub(r"[^0-9a-f]", "", m.group(1).lower())


def key_pass_fail():
    return Fail(f"wrong key password for {KEY['alias']} in {KEY['ks']} ("
                + ("keyPassword or LSK_KEY_PASS" if KEY["key_pass_given"] else "none given, so the store password was tried: "
                   "keyPassword in the properties file or LSK_KEY_PASS") + ")")


# ---------------------------------------------------------------- the files
def signed_how(path):
    """why a file counts as signed (a JAR signature, an APK Signing Block), or None"""
    with zipfile.ZipFile(path) as z:
        sigs = [n for n in z.namelist() if SIG_FILE.match(n)]
    if sigs:
        return "a JAR signature: " + ", ".join(sigs[:3])
    if path.lower().endswith(".apk"):
        with open(path, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - 65557))
            tail = f.read()
            i = tail.rfind(b"PK\x05\x06")
            if i >= 0 and len(tail) >= i + 20:
                cd = int.from_bytes(tail[i + 16:i + 20], "little")
                if 16 <= cd < size:
                    f.seek(cd - 16)
                    if f.read(16) == b"APK Sig Block 42":
                        return "an APK Signing Block"
    return None


def strip_signatures(src, dst):
    """src without its JAR signature files and manifest (an APK Signing Block is not copied either)"""
    with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, "w") as zout:
        for info in zin.infolist():
            if SIG_FILE.match(info.filename) or info.filename.upper() == "META-INF/MANIFEST.MF":
                continue
            zout.writestr(info, zin.read(info.filename), compress_type=info.compress_type)


def out_name(path, out_dir):
    base = os.path.basename(path)
    stem, ext = os.path.splitext(base)
    if stem.endswith("-unsigned"):           # AGP's app-release-unsigned.apk: app-release-signed.apk
        stem = stem[:-len("-unsigned")]
    return os.path.join(out_dir if out_dir else os.path.dirname(path), f"{stem}-signed{ext.lower()}")


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def jar_signers(printcert):
    """each signer's own certificate's SHA-256 (hex) from keytool -printcert -jarfile: the first under each
    "Signer #n:" (JDK 8 to 21 alike); the certificates after it in its chain are its issuers (a CA-issued key)"""
    signers, take = [], False
    for line in printcert.splitlines():
        if re.match(r"^Signer #\d+:", line):
            take = True
            continue
        m = re.match(r"^\s*SHA-?256:\s*([0-9A-Fa-f:]{64,})", line) if take else None
        if m:
            signers.append(re.sub(r"[^0-9a-f]", "", m.group(1).lower()))
            take = False
    return signers


def jar_verify(jarsigner, keytool, part, want):
    rc, out = run([jarsigner, *JAVA_EN, "-verify", "-strict", part])
    if "jar is unsigned" in out:
        raise Fail("verify failed: jarsigner -verify says the result is unsigned")
    if rc not in (0, 4) or not re.search(r"^jar verified", out, re.M):
        raise Fail(f"verify failed: jarsigner -verify -strict exit {rc}: {first_error(out, 'no verdict')}")
    errors, block = [], False
    for line in out.splitlines():
        if line.strip() == "Error:":
            block = True
        elif line.strip() in ("Warning:", "") and block and errors:
            block = False
        elif block and line.strip():
            errors.append(line.strip())
    bad = [e for e in errors if not any(k in e for k in SELF_SIGNED_ERRORS)]
    if bad or (rc == 4 and not errors):
        raise Fail(f"verify failed: jarsigner -verify -strict exit {rc}: {mask(bad[0] if bad else 'no reason given')[:300]}")
    rc, out = run([keytool, *JAVA_EN, "-printcert", "-jarfile", part])
    if rc != 0:
        raise Fail(f"verify failed: keytool -printcert -jarfile exit {rc}: {first_error(out, 'no reason given')}")
    signers = jar_signers(out)
    if signers != [want]:
        raise Fail(f"verify failed: the bundle's signer{'s' if len(signers) != 1 else ''} "
                   f"({', '.join(fp_colon(s) for s in signers) or 'none'}) {'is not' if len(signers) == 1 else 'are not just'} "
                   f"{KEY['alias']} ({fp_colon(want)})")


def apk_verify(bt, part, want, java_dir):
    rc, out = run([os.path.join(bt, "apksigner"), "-JDuser.language=en", "verify", "--print-certs", part], path_first=java_dir)
    if rc != 0:
        raise Fail(f"verify failed: apksigner verify exit {rc}: {first_error(out, 'no reason given')}")
    # "Signer #1 certificate SHA-256 digest: <hex>", or per scheme ("V3.0 Signer: certificate ..."): one key, one digest
    digests = sorted({d.lower() for d in re.findall(r"certificate SHA-256 digest: ([0-9a-fA-F]{64})", out)})
    if digests != [want]:
        raise Fail(f"verify failed: the APK's signers ({', '.join(fp_colon(d) for d in digests) or 'none'}) are not just "
                   f"{KEY['alias']} ({fp_colon(want)})")


def zipalign_page_flags(zipalign):
    """-P 16 (16 KB pages, build-tools 35+), else -p (4 KB) where zipalign does not know -P"""
    _, out = run([zipalign])                         # its usage (it exits non-zero with no words)
    return ["-P", "16"] if "-P <pagesize_kb>" in out else ["-p"]


def place(src, dst, again):
    """src's bytes as the new file dst, created never through a link (O_NOFOLLOW) nor over a file (O_EXCL); again
    removes an old dst first: the name itself, not what a link there names"""
    if again and os.path.lexists(dst):
        os.unlink(dst)
    fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
    try:
        with os.fdopen(fd, "wb") as f, open(src, "rb") as s:
            shutil.copyfileobj(s, f, 1 << 20)
    except BaseException:
        os.unlink(dst)
        raise


def sign_one(path, out, again, tools):
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    if os.path.lexists(out) and not again:
        raise Fail(f"{out} exists: again replaces it", 2)
    work = tempfile.mkdtemp(prefix=".lsk-sign-", dir=os.path.dirname(out) or ".")   # 0700, new: the tools write there
    try:
        src = path
        if signed_how(path):                         # refused before, unless again
            src = os.path.join(work, "stripped.zip")
            strip_signatures(path, src)
        part = os.path.join(work, "part" + os.path.splitext(out)[1])
        if path.lower().endswith(".aab"):
            rc, text = run([tools["jarsigner"], *JAVA_EN, "-keystore", KEY["ks"], "-storepass:env", "LSK_STORE_PASS",
                            "-keypass:env", "LSK_KEY_PASS", "-signedjar", part, src, KEY["alias"]], secrets=True)
            if rc != 0:
                if re.search(r"password was incorrect|tampered with", text):
                    raise Fail(f"wrong store password for {KEY['ks']} (from {KEY['where']})")
                if re.search(r"not a private key|Cannot recover key|UnrecoverableKey|Given final block", text):
                    raise key_pass_fail()
                raise Fail(f"jarsigner failed (exit {rc}): {first_error(text, 'no reason given')}")
            jar_verify(tools["jarsigner"], tools["keytool"], part, tools["fp"])
        else:
            bt = tools["bt"]
            za = os.path.join(bt, "zipalign")
            page = zipalign_page_flags(za)
            rc, _ = run([za, "-c", *page, "4", src])
            if rc != 0:                                  # aligned into a temporary file; the input stays
                aligned = os.path.join(work, "aligned.apk")
                rc, text = run([za, *page, "-f", "4", src, aligned])
                if rc != 0:
                    raise Fail(f"zipalign failed (exit {rc}): {first_error(text, 'no reason given')}")
                src = aligned
            rc, text = run([os.path.join(bt, "apksigner"), "-JDuser.language=en", "sign", "--ks", KEY["ks"],
                            "--ks-key-alias", KEY["alias"], "--ks-pass", "env:LSK_STORE_PASS", "--key-pass", "env:LSK_KEY_PASS",
                            "--out", part, src], secrets=True, path_first=tools["java_dir"])
            if rc != 0:
                if re.search(r"password was incorrect|tampered with", text):
                    raise Fail(f"wrong store password for {KEY['ks']} (from {KEY['where']})")
                if re.search(r"Wrong password\?|Cannot recover key|UnrecoverableKey", text):
                    raise key_pass_fail()
                raise Fail(f"apksigner failed (exit {rc}): {first_error(text, 'no reason given')}")
            apk_verify(bt, part, tools["fp"], tools["java_dir"])
        place(part, out, again)
        if os.path.exists(part + ".idsig"):          # apksigner's v4 signature, for incremental installs
            place(part + ".idsig", out + ".idsig", True)
        say(f"signed: {out} ({mb(os.path.getsize(out))}) sha256={sha256_of(out)} cert sha256={fp_colon(tools['fp'])}")
        return out
    finally:
        shutil.rmtree(work, ignore_errors=True)


def prepare_tools(paths):
    tools = {"keytool": java_tool("keytool")}
    tools["java_dir"] = os.path.dirname(tools["keytool"])
    if any(p.lower().endswith(".aab") for p in paths):
        tools["jarsigner"] = java_tool("jarsigner")
    if any(p.lower().endswith(".apk") for p in paths):
        tools["bt"] = build_tools()
    tools["fp"] = key_fingerprint(tools["keytool"])
    return tools


def check_input(p, again):
    if not os.path.isfile(p):
        raise Fail(f"no such file: {p}", 2)
    if not p.lower().endswith((".aab", ".apk")):
        raise Fail(f"not an .aab or .apk: {p}", 2)
    if not zipfile.is_zipfile(p):
        raise Fail(f"not a zip file: {p}", 2)
    how = signed_how(p)
    if how and not again:
        raise Fail(f"{p} is signed already ({how}): again signs it anew, its old signatures removed", 2)


WORDS = ("ks", "alias", "props", "out", "project")


def parse(args):
    files, words, again = [], {}, False
    for a in args:
        k, eq, v = a.partition("=")
        if eq and k in WORDS:
            if not v:
                raise Fail(f"bad word: {a} ({k}=<value>)", 2)
            words[k] = v
        elif a == "again":
            again = True
        elif eq or a.startswith("-"):
            raise Fail(f"bad word: {a} (ks=<keystore> alias=<alias> props=<file> again)", 2)
        else:
            files.append(a)
    return files, words, again


def sign_cmd(args):
    files, words, again = parse(args)
    if not files:
        raise Fail("usage: lsk-client.sh sign <file.aab|file.apk>... [ks=<keystore>] [alias=<alias>] [props=<file>] [again] "
                   "[out=<dir>] [project=<dir>]", 2)
    ins, outs = {os.path.realpath(p) for p in files}, set()
    for p in files:
        check_input(p, again)
        o = out_name(p, words.get("out"))
        if os.path.lexists(o) and not again:
            raise Fail(f"{o} exists: again replaces it", 2)
        if os.path.realpath(o) in ins:                   # sign a.aab a-signed.aab again: a later input overwritten
            raise Fail(f"{o} would be written over an input of this command: sign them one at a time", 2)
        if os.path.realpath(o) in outs:                  # a-unsigned.aab and a.aab, or one name in two folders under out=
            raise Fail(f"two inputs would both be signed into {o}: sign them one at a time, or into out= folders of their own", 2)
        outs.add(os.path.realpath(o))
    find_key(words, files, words.get("project"))
    tools = prepare_tools(files)
    for p in files:
        sign_one(p, out_name(p, words.get("out")), again, tools)
    return 0


def is_release_dir(name):
    return name.lower().endswith("release")


def signed_dir(res):
    """<res>/signed, made here: neither it nor <res> may be a link (the results came from the SERVER; a pull of _out
    takes no link, but <res> may be any folder), so no output lands outside them"""
    for p, what in ((res, "the results folder"), (os.path.join(res, "signed"), "its signed/ folder")):
        try:
            st = os.lstat(p)
        except FileNotFoundError:
            if p == res:
                raise Fail(f"release: no results folder {res}")
            os.mkdir(p, 0o755)
            continue
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
            raise Fail(f"release: {p} ({what}) is a link or no folder: nothing signed (the SERVER's results hold no "
                       "such thing; remove it, then sign the .aab with lsk-client.sh sign)")
    return os.path.join(res, "signed")


def release_cmd(args):
    """sign what a release job brought back: <results-dir> <project-dir> [ks= alias= props=]"""
    if len(args) < 2:
        raise Fail("usage: lsk-sign.py release <results-dir> <project-dir> [ks=<keystore>] [alias=<alias>] [props=<file>] [again]", 2)
    res, project = args[0], args[1]
    extra, words, again = parse(args[2:])
    if extra or "out" in words or "project" in words:
        raise Fail("release: " + ", ".join(extra + [f"{k}=" for k in ("out", "project") if k in words]) + " is not release's "
                   "(it signs into <results>/signed/ with the project's key: ks= alias= props= again)", 2)
    pkgs, mappings, symbols = [], [], []
    for root, dirs, names in os.walk(res):              # never follows a link
        dirs[:] = sorted(d for d in dirs if not (root == res and d == "signed"))
        parts = os.path.relpath(root, res).split(os.sep)
        variant = os.path.basename(root)
        for n in sorted(names):
            p = os.path.join(root, n)
            if os.path.islink(p) or not is_release_dir(variant):
                continue
            if n.lower().endswith((".aab", ".apk")) and "outputs" in parts and ({"bundle", "apk"} & set(parts)):
                pkgs.append(p)
            elif n == "mapping.txt" and "mapping" in parts:
                mappings.append(p)
            elif n == "native-debug-symbols.zip":
                symbols.append(p)
    unsigned, signed = [], []
    for p in pkgs:
        (signed if zipfile.is_zipfile(p) and signed_how(p) else unsigned).append(p)
    if not unsigned and not signed:
        raise Fail("release: the build passed but brought back no release .aab or .apk: Gradle wrote none in this job "
                   "(nothing changed since a release built earlier: lsk-client.sh sign <that job's .aab> signs it, "
                   "--rerun-tasks builds it anew), or its task makes none (bundleRelease makes the bundle)")
    out_dir = signed_dir(res) if unsigned else None
    find_key(words, unsigned + signed, project)
    tools = prepare_tools(unsigned + signed)
    for p in signed:                                    # the build had a key: it must have been the upload key
        try:
            if p.lower().endswith(".aab"):
                jar_verify(tools["jarsigner"], tools["keytool"], p, tools["fp"])
            else:
                apk_verify(tools["bt"], p, tools["fp"], tools["java_dir"])
        except Fail as e:
            raise Fail(f"release: {p} came back signed, but not with the upload key: {e}; lsk-client.sh sign {p} again "
                       "signs it with the upload key")
        say(f"release: signed by the build already, with the upload key {KEY['alias']} (not signed again): {p} "
            f"cert sha256={fp_colon(tools['fp'])}")
    if unsigned:
        used = set()
        for p in unsigned:
            o = out_name(p, out_dir)
            if o in used:                                # two modules with one output name: the module's name first
                o = out_name(os.path.join(os.path.dirname(p), f"{module_of(p)}-{os.path.basename(p)}"), out_dir)
            if o in used:
                raise Fail(f"release: two packages would both be signed into {o}: sign them with lsk-client.sh sign out=<dir>")
            used.add(o)
            sign_one(p, o, again, tools)
    for p in mappings:
        say(f"mapping: {p} (R8's deobfuscation file, for the Play upload)")
    if not mappings and any(p.lower().endswith(".aab") for p in pkgs):
        say("warning: no mapping.txt came back with this release (R8 off for it, or not written in this job): Play gets no "
            "deobfuscation file for its crash reports")
    for p in symbols:
        say(f"native symbols: {p} (native debug symbols, for the Play upload)")
    return 0


def module_of(path):
    """the module a build output belongs to: the folder above its build/outputs/"""
    parts = os.path.normpath(path).split(os.sep)
    for i in range(len(parts) - 2, 0, -1):
        if parts[i] == "build" and parts[i + 1] == "outputs":
            return parts[i - 1]
    return "module"


def main(argv):
    if not argv or argv[0] not in ("sign", "release"):
        print(USAGE, file=sys.stderr)
        return 2
    try:
        return sign_cmd(argv[1:]) if argv[0] == "sign" else release_cmd(argv[1:])
    except Fail as e:
        print(str(e), flush=True)
        return e.code
    except KeyboardInterrupt:
        return 130
    except BrokenPipeError:                         # the reader left: said at the top, not as a failure here
        raise
    except (OSError, zipfile.BadZipFile) as e:
        print(mask(f"sign failed: {e}"), flush=True)
        return 1


if __name__ == "__main__":
    try:
        code = main(sys.argv[1:])
        sys.stdout.flush()
    except BrokenPipeError:
        # the reader of the output left (| head): no traceback, exit as a program SIGPIPE ends. What was signed is
        # whole (a line is said after its file is placed); the rest is not signed; the work folder went in finally
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())   # the flush at exit cannot fail again
        code = 141
    sys.exit(code)

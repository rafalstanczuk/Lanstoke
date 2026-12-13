# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""update: a CLIENT brings this SERVER's lna code up to what is pushed: git fetch, then git merge --ff-only of
the branch this clone tracks. Only where this host's user turned it on (LNA_REMOTE_UPDATE=on). No word from
the CLIENT reaches git; a clone with local changes or commits of its own is left as it is; the installer
never runs from here (what needs it is named for this host's user)."""
import ast
import os
import subprocess
import time

from . import settings, jobio, jobs, locks

REPO = settings.HERE.parent
RESTART_FILES = ("server/lna-server.py", "server/lna-server.sh")     # code lna-server holds while it runs
INSTALLER = ("lib/", "server/install.sh", "client/install.sh", "server/tools/")
RESTART_DELAY_S = 2       # after this answer has ended
GIT_ENV = {"GIT_TERMINAL_PROMPT": "0", "GIT_SSH_COMMAND": "ssh -o BatchMode=yes -o ConnectTimeout=20", "LC_ALL": "C"}
REQUEST_ENV = ("LNA_WHO", "LNA_PEER")           # set by lna-server for each request: never the restarted server's
# the restart, in its own session: stop the old lna-server, start the new one; one that does not start sends
# this clone back to the commit before the update and starts that one
# its lines go to updates.log (its output) and to server.log, which lna-server.sh logs follows: a viewer opened
# before the update shows the restart and why
RESTART_SH = r'''sleep "$1"; L="$6"
say() { printf '%s,000 %s UPDATE %s\n' "$(date '+%F %T')" "$1" "$2" | tee -a "$L"; }
if "$2" restart; then say INFO "lna-server restarted on $5 ($("$2" status | head -n 1))"; exit 0; fi
say ERROR "the new lna-server ($5) did not start: back to ${4:0:7}"
git -C "$3" reset --quiet --keep "$4" && "$2" start >/dev/null && say INFO "lna-server runs ${4:0:7} again ($("$2" status | head -n 1))"'''


class Off(jobio.Refuse):
    """update while LNA_REMOTE_UPDATE is off: refused, but not written to errors.log (the CLIENT skill's hook
    asks once a session; a setting this host's user chose is nothing to fix)."""
    quiet = True


def git(*args, timeout=60):
    return subprocess.run(["git", "-C", str(REPO), *args], capture_output=True, text=True, errors="replace", timeout=timeout,
                          stdin=subprocess.DEVNULL, env=dict(settings.env_base, **GIT_ENV))


def load_errors(rev):
    """The files of lna's code at commit rev that would not load: Python that does not parse, shell that bash -n
    refuses. Checked before anything changes: a SERVER whose lna-server cannot start locks every CLIENT out."""
    bad = []
    for f in git("ls-tree", "-r", "--name-only", rev, "--", "server", "lib", "client").stdout.split():
        show = git("show", f"{rev}:{f}")
        if show.returncode != 0 or "\0" in show.stdout[:4096]:
            continue
        first = show.stdout.split("\n", 1)[0]
        if f.endswith(".py") or (first.startswith("#!") and "python" in first):
            try:
                ast.parse(show.stdout, f)
            except SyntaxError as e:
                bad.append(f"{f} line {e.lineno}: {e.msg}")
        elif f.endswith(".sh") or (first.startswith("#!") and ("bash" in first or first.endswith("/sh"))):
            r = subprocess.run(["bash", "-n"], input=show.stdout, capture_output=True, text=True, timeout=30)
            if r.returncode != 0:
                bad.append(f"{f}: {r.stderr.strip().splitlines()[-1] if r.stderr.strip() else 'bash -n failed'}")
    return bad


def server_log(level, msg):
    """A line in server.log, in lna-server's own format: lna-server.sh logs shows it, a viewer already open too."""
    t = time.time()
    try:
        with open(settings.LOGS / "server.log", "a") as f:
            f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(t))},{int(t % 1 * 1000):03d} {level} UPDATE {msg}\n")
    except OSError:
        pass


def schedule_restart(old, new):
    env = {k: v for k, v in os.environ.items() if k not in REQUEST_ENV}
    with open(settings.LOGS / "updates.log", "a") as log:
        subprocess.Popen(["bash", "-c", RESTART_SH, "lna-update", str(RESTART_DELAY_S), str(settings.HERE / "lna-server.sh"),
                          str(REPO), old, new[:7], str(settings.LOGS / "server.log")], stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                         env=env, cwd=str(REPO), start_new_session=True, close_fds=True)


def update(a):
    if a:
        raise jobio.Refuse("usage: update   (no words: this SERVER takes what is pushed to the branch its clone tracks)")
    if settings.CONF["LNA_REMOTE_UPDATE"] != "on":
        raise Off(f"update from a CLIENT is off on {settings.HOST}: its user runs server/install.sh update there, "
                           f"or lets CLIENTs ask with LNA_REMOTE_UPDATE=on in {REPO}/lna.local.conf")
    with locks.Lock("update", wait_s=0):
        busy = jobs.running_ids()
        if busy:
            raise jobio.Refuse(f"busy: {len(busy)} lna job(s) run on {settings.HOST} ({' '.join(sorted(busy)[:5])}); an "
                               f"update may restart lna-server: ask again when they have ended")
        if git("rev-parse", "--is-inside-work-tree").returncode != 0:
            raise jobio.Refuse(f"{REPO} on {settings.HOST} is not a git clone: its user updates it")
        dirty = git("status", "--porcelain", "--untracked-files=no").stdout.split("\n")
        dirty = [l[3:] for l in dirty if l.strip()]
        if dirty:
            raise jobio.Refuse(f"{settings.HOST}'s clone {REPO} has local changes ({' '.join(dirty[:4])}"
                               f"{' ...' if len(dirty) > 4 else ''}): nothing changed; its user commits or discards them")
        up = git("rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}")
        if up.returncode != 0:
            raise jobio.Refuse(f"{settings.HOST}'s clone {REPO} tracks no remote branch: its user updates it")
        upstream = up.stdout.strip()
        f = git("fetch", "--quiet", timeout=180)
        if f.returncode != 0:
            raise jobio.Refuse(f"git fetch on {settings.HOST} failed: {(f.stderr.strip() or 'no message')[-300:]}")
        old, new = git("rev-parse", "HEAD").stdout.strip(), git("rev-parse", "@{u}").stdout.strip()
        if old == new:
            jobio.say(f"already at {old[:7]}, the newest commit of {upstream}: nothing to do")
            jobio.say(f"lna-server commit {old[:7]}")
            return 0
        if git("merge-base", "--is-ancestor", old, new).returncode != 0:
            raise jobio.Refuse(f"{settings.HOST}'s clone has commits {upstream} has not ({old[:7]}): nothing changed; "
                               f"its user settles that")
        bad = load_errors(new)
        if bad:
            raise jobio.Refuse(f"{new[:7]} of {upstream} would not load on {settings.HOST}: {'; '.join(bad[:3])}"
                               f"{' ...' if len(bad) > 3 else ''}: nothing changed")
        changed = git("diff", "--name-only", old, new).stdout.split()
        commits = git("log", "--oneline", "--no-decorate", f"{old}..{new}").stdout.splitlines()
        m = git("merge", "--ff-only", "--quiet", new)
        if m.returncode != 0:
            raise jobio.Refuse(f"git merge --ff-only on {settings.HOST} failed: {(m.stderr.strip() or 'no message')[-300:]}")
        # the new lna-job must answer before anything else runs on it: code that parses but fails when it
        # starts would end every request, update included
        ping = subprocess.run([str(settings.HERE / "lna-job"), "ping"], capture_output=True, text=True, errors="replace",
                              timeout=60, stdin=subprocess.DEVNULL, cwd=str(settings.HERE))
        if "PONG " not in ping.stdout:
            back = git("reset", "--quiet", "--keep", old)
            server_log("WARNING", f"by {settings.WHO}: {new[:7]} of {upstream} does not answer ping: "
                       + (f"back to {old[:7]}" if back.returncode == 0 else f"going back to {old[:7]} failed"))
            why = (ping.stdout + ping.stderr).strip().splitlines()
            raise jobio.Refuse(f"{new[:7]} of {upstream} does not answer ping on {settings.HOST} ({why[-1][-200:] if why else 'no output'}): "
                               + (f"back to {old[:7]}, nothing changed" if back.returncode == 0 else
                                  f"going back to {old[:7]} failed ({back.stderr.strip()[-200:]}): {settings.HOST}'s user fixes it"))
        with open(settings.LOGS / "updates.log", "a") as log:
            log.write(f"{time.strftime('%F %T')} {settings.WHO} {old[:7]}..{new[:7]} {len(commits)} commit(s)\n")
        jobio.say(f"updated {settings.HOST} from {old[:7]} to {new[:7]} ({len(commits)} commit(s) of {upstream}):")
        for line in commits[:15]:
            jobio.say(f"  {line}")
        if len(commits) > 15:
            jobio.say(f"  ... {len(commits) - 15} more")
        if "server/lna-boxd" in changed:
            jobio.say("running boxes keep the old lna-boxd until they stop: lna-client.sh box stop")
        inst = [f for f in changed if f.startswith(INSTALLER)]
        if inst:
            jobio.say(f"the installer changed ({' '.join(inst[:6])}{' ...' if len(inst) > 6 else ''}): {settings.HOST}'s "
                      f"user runs server/install.sh update there for its own steps (packages, sshd, the holders tool)")
        restart = [f for f in changed if f in RESTART_FILES]
        server_log("INFO", f"by {settings.WHO}: {old[:7]}..{new[:7]}, {len(commits)} commit(s) of {upstream}; "
                   + (f"lna-server restarts in {RESTART_DELAY_S} s ({' '.join(restart)} changed)" if restart else
                      "no restart (lna-server itself did not change)"))
        if restart:
            schedule_restart(old, new)
            jobio.say(f"lna-server restarts in {RESTART_DELAY_S} s with the new code ({' '.join(restart)} changed); a request "
                      f"in that moment gets DOWN: ask again. A new lna-server that does not start sends {settings.HOST} "
                      f"back to {old[:7]} ({settings.LOGS}/updates.log)")
        else:
            jobio.say("the next request runs the new code (lna-server itself did not change: no restart)")
        jobio.say(f"lna-server commit {new[:7]}")
    return 0

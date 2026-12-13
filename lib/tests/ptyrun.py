#!/usr/bin/python3 -I
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""Run a command with a pseudo-terminal as its controlling terminal, typing answers into it.

  ptyrun.py <answers-file> <tty-transcript> <stdin-file> <out-file> -- <command...>

The answers (one per line) are typed into the terminal before the command starts, followed by
end-of-file keys, so a question with no answer left gets end-of-file, as from Ctrl-D. stdout and
stderr go to <out-file>, what appears on the terminal (questions, echoed answers) to
<tty-transcript>, stdin comes from <stdin-file>. Exits with the command's exit code.
This is how lib/tests/install-test.sh answers the installers: the same way a person does.
"""
import os
import pty
import select
import sys
import time

answers_f, tty_f, stdin_f, out_f = sys.argv[1:5]
assert sys.argv[5] == "--"
cmd = sys.argv[6:]
answers = open(answers_f, "rb").read()

pid, fd = pty.fork()
if pid == 0:
    out = os.open(out_f, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.dup2(out, 1)
    os.dup2(out, 2)
    os.dup2(os.open(stdin_f, os.O_RDONLY), 0)
    os.execvp(cmd[0], cmd)
os.write(fd, answers + b"\x04" * 40)
seen = b""
status = None
while True:
    # read until the command exits: it opens /dev/tty only while it asks, and between questions
    # nobody holds the terminal open (a read then fails with EIO, which is not the end)
    ready, _, _ = select.select([fd], [], [], 0.05)
    data = b""
    if ready:
        try:
            data = os.read(fd, 4096)
        except OSError:
            time.sleep(0.02)
    seen += data
    if status is not None and not data:
        break
    if status is None:
        done, st = os.waitpid(pid, os.WNOHANG)
        if done:
            status = st          # one more pass drains what is left
with open(tty_f, "wb") as f:
    f.write(seen.replace(b"\r\n", b"\n"))
sys.exit(os.waitstatus_to_exitcode(status))

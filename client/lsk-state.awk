# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
# lsk-state.awk: reads the SERVER's answer to state (lsk-job's jobs.state_view: a line for each job, AVD and box of
# this CLIENT, then the cursor line) and says it in short. The one reader of state's lines on a CLIENT, for:
#   mode=brief       the line the skill's hook (update --hook, M-14 a) and brief (a SessionStart hook, M-14 b) tell a
#                    session when something of this CLIENT runs, waits or is reserved there; else nothing. With
#                    event=<hook event>: as the JSON note Claude Code reads (hookSpecificOutput.additionalContext)
#   mode=stop        brief --stop (a Stop hook, M-14 c): what the label owner leaves running there: a key (its AVDs and
#                    jobs) on the first line, then the JSON that shows the person one line; nothing when it leaves
#                    nothing
#   mode=statusline  statusline (M-15): one segment of at most 60 characters, from the answers lsk-client.sh keeps in
#                    ~/.cache/lsk/ (state, and queue: each file's first line "lsk-cache <kind> <epoch>"); exit 3 when
#                    they are due again (no state kept, or kept 30 s ago or more). lsk ? only when the last refresh
#                    failed (failed: its time, after the state kept); "lsk ..." while the first one runs; an old state,
#                    with no failed try since, is said as it is while its refresh runs
# Variables: mode, owner (this session's label, may be empty: then all of this CLIENT's count as its own), event,
# failed (statusline: the time of the last refresh's failed try, 0 for none).
# POSIX awk only (mawk, the BSD awk of macOS, gawk): no {n} intervals, no match() with an array, no sort.
# Each kind of line is read by one rule below; a field a later SERVER adds is read where its line is read (M-10's AVD
# windows: the cursor line's "; reserved ..." field).

function secs(s,   i, c, n, t) {           # "5m10s", "42s", "1h03m": seconds; -1 for anything else
    if (s == "") return -1
    n = 0; t = 0
    for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c ~ /[0-9]/) n = n * 10 + c
        else if (c == "h") { t += n * 3600; n = 0 }
        else if (c == "m") { t += n * 60; n = 0 }
        else if (c == "s") { t += n; n = 0 }
        else return -1
    }
    return t + n
}
function short(s) {                          # seconds as the status line says them: 42s, 7m, 1h05
    if (s < 60) return s "s"
    if (s < 6000) return int(s / 60) "m"
    return int(s / 3600) "h" sprintf("%02d", int((s % 3600) / 60))
}
function up_m(s) { return short(int((s + 59) / 60) * 60) }   # an ETA, in whole minutes up
function many(n, w) { return n " " w (n == 1 ? "" : "s") }
function label_of(head) {                    # " owner=<label>" at the end of head: the label, else ""
    return match(head, / owner=[A-Za-z0-9._-]+$/) ? substr(head, RSTART + 7) : ""
}
function mine(o) { return owner == "" || o == owner }
function json(s) {      # s as a JSON string. State's names hold neither \ nor "; a replacement never escapes (each awk
                        # reads \ in gsub's replacement its own way): \ becomes /, " becomes ', a control character a blank
    gsub(/\\/, "/", s); gsub(/"/, "'", s); gsub(/[[:cntrl:]]/, " ", s)
    return "\"" s "\""
}
function add(list, item, sep) { return list == "" ? item : list sep item }
function sorted(a, n,   i, j, t, out) {      # a[1..n] in order, joined by ","
    for (i = 2; i <= n; i++) { t = a[i]; for (j = i - 1; j >= 1 && a[j] > t; j--) a[j + 1] = a[j]; a[j + 1] = t }
    out = ""; for (i = 1; i <= n; i++) out = add(out, a[i], ",")
    return out
}

BEGIN { kind = "state"; nj = 0; na = 0; nw = 0; if (mode == "statusline") { srand(); now = srand() } }

# a kept answer's first line (statusline): which answer follows, and when it came
FNR == 1 && /^lsk-cache (state|queue) [0-9]+$/ { kind = $2; at[kind] = $3 + 0; next }

# a running job: job <id> running, <moving|quiet|starved|unknown|waiting>, started <span> ago[, about <span> left (...)
# | , <span> past its usual ...]: <its words>[ owner=<label>]; <what it does now>
kind == "state" && /^job [^ ]+ running, [a-z]+, started [^ ]+ ago/ {
    nj++; J_id[nj] = $2; t = $4; sub(/,$/, "", t); J_tok[nj] = t; J_el[nj] = secs($6)
    rest = substr($0, index($0, " ago") + 4)
    J_eta[nj] = ""; J_over[nj] = ""
    if (match(rest, /^, about [0-9hms]+ left/)) J_eta[nj] = substr(rest, 9, RLENGTH - 13)
    else if (match(rest, /^, [0-9hms]+ past its usual/)) J_over[nj] = substr(rest, 3, RLENGTH - 17)
    head = $0; if (index(head, ";")) head = substr(head, 1, index(head, ";") - 1)
    J_own[nj] = label_of(head)
    J_pos[nj] = match($0, / pos=[0-9]+\/[0-9]+ /) ? substr($0, RSTART + 5, RLENGTH - 6) : ""
    next
}
# an AVD that runs: avd <avd> running as <serial> for <CLIENT>[ owner=<label>]: [up <span>, ]used <span> ago,
# stops-in=<n>m|after-build[ kept=<span>]
kind == "state" && /^avd [^ ]+ running as [^ ]+ for [^ :]+( owner=[^ :]+)?: (up [^,]+, )?used [0-9hms]+ ago/ {
    na++; A_name[na] = $2; A_boot[na] = 0
    A_own[na] = label_of(substr($0, 1, index($0, ": ") - 1))
    match($0, /used [0-9hms]+ ago/); A_used[na] = substr($0, RSTART + 5, RLENGTH - 9)
    if (match($0, /stops-in=[0-9]+m/)) A_stop[na] = substr($0, RSTART + 9, RLENGTH - 10) + 0
    else A_stop[na] = index($0, "stops-in=after-build") ? "after-build" : ""
    next
}
# an AVD that boots (M-6): avd <avd> booting as <serial> for <CLIENT>[ owner=<label>]: stage=<stage> ...
kind == "state" && /^avd [^ ]+ booting as [^ ]+ for [^ :]+( owner=[^ :]+)?: stage=/ {
    na++; A_name[na] = $2; A_boot[na] = 1; A_used[na] = ""; A_stop[na] = ""
    A_own[na] = label_of(substr($0, 1, index($0, ": ") - 1))
    next
}
# the cursor line: cursor: <cursor>[; reserved <hh:mm-hh:mm>[ emus=<n>] r<id> yours, ..., +<n> more] (M-10: this
# CLIENT's AVD windows, soonest first: those named, then a count). Counted only when one is named
kind == "state" && /^cursor: / {
    i = index($0, "; ")
    if (i) {
        w = substr($0, i + 2); named_w = 0
        while (match(w, /reserved [0-9][0-9]:[0-9][0-9]-[0-9][0-9]:[0-9][0-9]( emus=[0-9]+)? r[0-9]+ yours/)) {
            named_w++; if (named_w == 1) W_first = substr(w, RSTART + 9, 11)
            w = substr(w, RSTART + RLENGTH)
        }
        nw = named_w
        if (named_w && match(w, /\+[0-9]+ more$/)) nw += substr(w, RSTART + 1, RLENGTH - 6)
    }
    next
}
# queue (M-9): queue gradle <taken>/<slots>: ... and queue emus <taken>/<slots>: ...
kind == "queue" && /^queue (gradle|emus) [0-9]+\/[0-9]+: / { Q[$2] = substr($3, 1, length($3) - 1); next }

END {
    if (mode == "brief") brief()
    else if (mode == "stop") stop()
    else if (mode == "statusline") exit statusline()
}

# brief: every job and AVD of this CLIENT, how many are not this session's, the soonest ETA, the longest idle
function brief(   i, inner, parts, waiting, eta, booting, others, idle) {
    waiting = 0; eta = ""; booting = 0; others = 0; idle = ""
    for (i = 1; i <= nj; i++) {
        waiting += J_tok[i] == "waiting"
        if (J_eta[i] != "" && (eta == "" || secs(J_eta[i]) < secs(eta))) eta = J_eta[i]
    }
    for (i = 1; i <= na; i++) {
        booting += A_boot[i]; others += A_own[i] != owner
        if (!A_boot[i] && (idle == "" || secs(A_used[i]) > secs(idle))) idle = A_used[i]
    }
    parts = ""
    if (nj) {
        inner = (waiting ? waiting " waiting" : "")
        if (eta != "") inner = add(inner, "eta~" eta, ", ")
        parts = many(nj, "job") " running" (inner != "" ? " (" inner ")" : "")
    }
    if (na) {
        inner = (booting ? booting " booting" : "")
        if (others) inner = add(inner, others " not this session's", ", ")
        if (idle != "") inner = add(inner, "idle " idle, ", ")
        parts = add(parts, many(na, "AVD") " up (" inner ")", ", ")
    }
    if (nw) parts = add(parts, many(nw, "AVD window") " reserved (" W_first ")", ", ")
    if (parts == "") return
    parts = substr("Lanstoke: on the SERVER for this CLIENT: " parts "; lsk-client.sh state", 1, 200)
    if (event == "") print parts
    else print "{\"hookSpecificOutput\": {\"hookEventName\": " json(event) ", \"additionalContext\": " json(parts) "}}"
}

# stop: this label's AVDs (each with when it stops by itself) and running jobs, named while 200 characters last
function avd_said(i) {
    if (A_boot[i]) return A_name[i] ", booting"
    if (A_stop[i] == "after-build") return A_name[i] ", stops by itself after the build that holds it"
    if (A_stop[i] != "") return A_name[i] ", stops by itself in " A_stop[i] "m"
    return A_name[i]
}
function named(list, n, shown, sep,   i, out) {     # the first shown of list[1..n], then +<rest> more
    out = ""; for (i = 1; i <= shown && i <= n; i++) out = add(out, list[i], sep)
    return n > shown ? add(out, "+" (n - shown) " more", sep) : out
}
function stop_line(sa, sj,   text) {
    text = ""
    if (ma) text = many(ma, "AVD") " up (" named(AV, ma, sa, "; ") ")"
    if (mj) text = add(text, many(mj, "job") " running (" named(JB, mj, sj, ", ") ")", " and ")
    return "Lanstoke: this session leaves " text ": " (mj ? "wait, " : "") (ma ? "avd stop, " : "") "or leave them"
}
function stop(   i, keys, k, sa, sj, line) {
    if (owner == "") exit
    ma = 0; mj = 0; k = 0
    for (i = 1; i <= na; i++) if (A_own[i] == owner) { AV[++ma] = avd_said(i); keys[++k] = "avd:" A_name[i] }
    for (i = 1; i <= nj; i++) if (J_own[i] == owner) { JB[++mj] = J_id[i]; keys[++k] = "job:" J_id[i] }
    print sorted(keys, k)
    if (!k) exit
    sa = ma; sj = mj; line = stop_line(sa, sj)
    while (length(line) > 200 && (sa > 1 || sj > 1)) { if (sa >= sj) sa--; else sj--; line = stop_line(sa, sj) }
    # shown to the person, never to Claude, and the session stops all the same: systemMessage alone (no decision,
    # no additionalContext: either would keep the session going)
    print "{\"systemMessage\": " json(substr(line, 1, 200)) "}"
}

# statusline: lsk g<taken>/<slots> e<taken>/<slots> | job <elapsed>~<left> | avd <n> (stops <m>m) | +<n> others
function joined(line, part) { return line == "lsk" ? line " " part : line " | " part }   # no slots known: lsk job ...
function fits(line, part) { return length(joined(line, part)) <= 60 }
function statusline(   i, line, part, nm, el, eta, over, w, pos, run, ma, boot, stopm, after, others) {
    # lsk ?: the SERVER did not answer the last try, made after the state kept (or with none kept); never for an
    # answer only old: no one asked since (a status line not run for a while), and its refresh is started now
    if (failed + 0 > 0 && (!("state" in at) || failed + 0 >= at["state"])) { print "lsk ?"; return 3 }
    if (!("state" in at)) { print "lsk ..."; return 3 }
    if (nj + na == 0) { print "lsk free"; return (now - at["state"] >= 30) ? 3 : 0 }
    line = "lsk"
    if (("queue" in at) && now - at["queue"] <= 300 && ("gradle" in Q) && ("emus" in Q))
        line = line " g" Q["gradle"] " e" Q["emus"]
    nm = 0; run = 0; w = 0; el = -1; eta = ""; over = ""; pos = ""; others = 0
    for (i = 1; i <= nj; i++) {
        if (!mine(J_own[i])) { others++; continue }
        nm++
        if (J_tok[i] == "waiting") { w++; if (pos == "") pos = J_pos[i]; continue }
        run++
        if (J_el[i] > el) el = J_el[i]
        if (J_eta[i] != "" && (eta == "" || secs(J_eta[i]) < secs(eta))) eta = J_eta[i]
        if (J_over[i] != "" && over == "") over = J_over[i]
    }
    if (nm) {
        part = run == 1 ? "job " short(el) : (run > 1 ? run " jobs" : "job")
        if (eta != "") part = part (run > 1 ? " " : "") "~" up_m(secs(eta))
        else if (over != "" && run == 1) part = part "+" up_m(secs(over))
        if (w) part = part " q" (w == 1 && pos != "" ? pos : w)
        if (fits(line, part)) line = joined(line, part)
    }
    ma = 0; boot = 0; stopm = -1; after = 0
    for (i = 1; i <= na; i++) {
        if (!mine(A_own[i])) { others++; continue }
        ma++
        if (A_boot[i]) boot++
        else if (A_stop[i] == "after-build") after++
        else if (A_stop[i] != "" && (stopm < 0 || A_stop[i] < stopm)) stopm = A_stop[i]
    }
    if (ma) {
        part = "avd " ma
        if (stopm >= 0) part = part " (stops " short(stopm * 60) ")"
        else if (after) part = part " (stops after build)"
        else if (boot) part = part " (booting)"
        if (fits(line, part)) line = joined(line, part)
        else if (fits(line, "avd " ma)) line = joined(line, "avd " ma)
    }
    part = "+" others " other" (others == 1 ? "" : "s")
    if (others && fits(line, part)) line = joined(line, part)
    print substr(line, 1, 60)
    return (now - at["state"] >= 30) ? 3 : 0
}

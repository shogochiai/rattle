# SPDX-License-Identifier: Apache-2.0
#
# awk -v record=RECORD [-v lacks=OBJECT] -f agrees.awk DUMP... RECORD
#
# Fails unless a record of a run is whole and in the numbers of the dumps:
#
# - Its `incomplete` says that it lacks nothing. A record without that, or without one of its keys, is refused as one
#   that lacks something is. OBJECT is what a record has there that is meant to lack something.
# - The hash in its head is the one that the dump of its crate has there.
# - It ends with its totals, and has as many functions and calls as they say. So one that was cut off is refused.
# - Each function that the record has is one that the dumps have, with the same name, the same hash of
#   its MIR and as many arms in each decision.
# - Where the dumps list its paths, each path that the run took to its end is one of them, and each one
#   that was cut short starts as one of them does.
# - Where the record lists each path that a function took, its counts add up. Each call is on one path
#   from the entry or a label, but for a coroutine's call that aborts before a label. And each time that
#   it took an arm, it was on a path that takes that arm.

BEGIN { whole = "{\"capacity\":0,\"uninstrumented\":[],\"threads\":[],\"forks\":0,\"skipped\":[]" }
function fail(why) { print FILENAME ":" FNR ": " why; failed = 1; exit 1 }
function settle(  key) {
    if (current == "" || unlisted > 0) return
    if (starts > calls || (starts < calls && !(current in resumes)))
        fail(current " has " calls " calls and " starts " paths from its entry or a label")
    for (key in took) if (took[key] != tally[key] + 0) fail(current " took an arm as no path did")
    for (key in tally) if (!(key in took)) fail(current " has a path through an arm that it has not")
}
FNR == 1 {
    match($0, /"crate":"[^"]+"/)
    crate = substr($0, RSTART, RLENGTH)
    head = match($0, /"mir_hash":"[^"]+"/) ? substr($0, RSTART, RLENGTH) : "none"
    if (FILENAME != record) heads[crate] = head
    else if (head == "none" || head != heads[crate]) fail("a run of a crate whose MIR is not the dump's")
}
FILENAME != record && /^\{"name":/ {
    match($0, /"id":"[0-9a-f]+"/)
    id = substr($0, RSTART, RLENGTH)
    match($0, /^\{"name":"[^"]+"/)
    named[id] = substr($0, 10, RLENGTH - 10)
    match($0, /"mir_hash":"[0-9a-f]+"/)
    hashes[id] = substr($0, RSTART, RLENGTH)
    # The arms of each decision, as the dump lists the decisions.
    match($0, /"decisions":\[.*\],"loops":/)
    decisions = substr($0, RSTART, RLENGTH)
    arms[id] = ""
    while (match(decisions, /\{"kind":"[a-z]+","arms":[0-9]+/)) {
        decision = substr(decisions, RSTART, RLENGTH)
        sub(/.*"arms":/, "", decision)
        arms[id] = arms[id] decision ","
        decisions = substr(decisions, RSTART + RLENGTH)
    }
    if ($0 ~ /"listed":null/) counted[id] = 1
    if ($0 ~ /"entry":"resume"/) resumes[id] = 1
    listed[id] = "\n"
    next
}
FILENAME != record && /^ \{"start":/ {
    match($0, /\{"start":.*"end":\[[^]]*\]/)
    listed[id] = listed[id] substr($0, RSTART, RLENGTH) "\n"
    next
}
FILENAME != record { next }
/^"incomplete":/ {
    says = substr($0, 14)
    sub(/,$/, "", says)
    has_said += 1
    # A module's record has one key more.
    if (lacks == "" ? says != whole "}" && says != whole ",\"messages\":0}" : says != lacks)
        fail("a record that lacks something: " says)
    next
}
/^\],"totals":/ {
    settle()
    has_ended += 1
    match($0, /"functions":[0-9]+/)
    if (substr($0, RSTART + 12, RLENGTH - 12) + 0 != functions + 0) fail("totals of another number of functions")
    match($0, /"calls":[0-9]+/)
    if (substr($0, RSTART + 8, RLENGTH - 8) + 0 != all_calls + 0) fail("totals of another number of calls")
    next
}
/^\{"name":/ {
    settle()
    match($0, /"id":"[0-9a-f]+"/)
    id = substr($0, RSTART, RLENGTH)
    current = id
    match($0, /"calls":[0-9]+/)
    calls = substr($0, RSTART + 8, RLENGTH - 8) + 0
    functions += 1
    all_calls += calls
    starts = 0
    unlisted = 0
    split("", took)
    split("", tally)
    if (!(id in named)) fail("a function that no dump has")
    match($0, /^\{"name":"[^"]+"/)
    if (substr($0, 10, RLENGTH - 10) != named[id]) fail("a function that the dump names otherwise")
    match($0, /"mir_hash":"[0-9a-f]+"/)
    if (substr($0, RSTART, RLENGTH) != hashes[id]) fail("a function whose MIR is not the dump's")
    # How many arms each decision has, as the record counts the times that it took each one.
    match($0, /"arms":\[.*\],"taken":/)
    times = substr($0, RSTART + 8, RLENGTH - 18)
    shape = ""
    decision = 0
    while (match(times, /\[[0-9,]*\]/)) {
        count = split(substr(times, RSTART + 1, RLENGTH - 2), each, ",")
        shape = shape count ","
        for (arm = 1; arm <= count; arm++) if (each[arm] + 0 > 0) took[decision "," arm - 1] = each[arm] + 0
        decision += 1
        times = substr(times, RSTART + RLENGTH)
    }
    if (shape != arms[id]) fail("decisions that are not the dump's")
}
/"unlisted":[0-9]+\},?$/ {
    match($0, /"unlisted":[0-9]+/)
    unlisted = substr($0, RSTART + 11, RLENGTH - 11) + 0
}
!/^ \{"start":/ { next }
{
    match($0, /"count":[0-9]+/)
    count = substr($0, RSTART + 8, RLENGTH - 8) + 0
    if ($0 ~ /^ \{"start":\[("entry"|"label",[0-9]+)\]/) starts += count
    match($0, /"choices":\[[][0-9,]*\],/)
    choices = substr($0, RSTART + 11, RLENGTH - 13)
    while (match(choices, /[0-9]+,[0-9]+/)) {
        tally[substr(choices, RSTART, RLENGTH)] += count
        choices = substr(choices, RSTART + RLENGTH)
    }
}
id in counted { next }
/^ \{"start":.*"end":/ {
    match($0, /\{"start":.*"end":\[[^]]*\]/)
    if (!index(listed[id], "\n" substr($0, RSTART, RLENGTH) "\n")) fail("a path that the dump does not list")
    next
}
{
    # Its start and its choices, but for the bracket that closes them: a path that goes on from there starts so.
    match($0, /\{"start":.*\],"count":/)
    if (!index(listed[id], "\n" substr($0, RSTART, RLENGTH - 10))) fail("a cut path that no path of the dump starts as")
}
END {
    if (!failed) settle()
    if (!failed && has_said != 1) fail("a record that does not say what it lacks")
    if (!failed && has_ended != 1) fail("a record without its totals")
    exit failed
}

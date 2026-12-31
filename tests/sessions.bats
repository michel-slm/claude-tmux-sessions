#!/usr/bin/env bats
# shellcheck disable=SC2030,SC2031,SC2154  # each test is a subshell; variables
# set in common.bash
# save, list, pause, unpause, idle, resume, rename and the usage

setup() {
    load common
    make_home
    fake_claude
    a=$HOME/src/a
    b=$HOME/src/b
    c=$HOME/src/c
    mkdir -p "$a" "$b" "$c" "$state"
}
teardown() { clean_up; }

# add <file> <name> <dir> <session id> [pid]: a row of a snapshot or paused list
add() {
    local pid=${5:+$'\t'$5}
    echo "$2" > "$HOME/names/$4"
    printf '%s\t%s\t%s\t\t%s\n' "$2" "$3" "$4" "$pid" >> "$state/$1"
}
names() { [ ! -e "$state/$1" ] || cut -f1 "$state/$1" | paste -sd ' '; }
# a transcript for session $2 in $1, with a message typed $3 days ago and one
# from another session now
typed() {
    local d
    d=$(dir_of "$1")
    mkdir -p "$d"
    printf '{"type":"user","cwd":"%s","origin":{"kind":"human"},"timestamp":"%s"}\n' \
        "$1" "$(date -ud "$3 days ago" +%FT%T.000Z)" > "$d/$2.jsonl"
    printf '{"type":"user","cwd":"%s","origin":{"kind":"peer"},"timestamp":"%s"}\n' \
        "$1" "$(date -u +%FT%T.000Z)" >> "$d/$2.jsonl"
}

# --- save

@test "save: records name, directory and id" {
    start one "$a" "$(sid 1)"
    run -0 cts save
    diff "$state/test.tsv" <(printf 'one\t%s\t%s\t\t\n' "$a" "$(sid 1)")
}

@test "save: only named, interactive sessions of this container" {
    start one "$a" "$(sid 1)"
    start auto "$a" "$(sid 2)" interactive auto
    start print "$a" "$(sid 3)" print
    CONTAINER_ID=other start elsewhere "$a" "$(sid 4)"
    run -0 cts save
    [ "$(names test.tsv)" = one ]
}

@test "save: a process id used by another program" {
    local pid
    start one "$a" "$(sid 1)"
    sleep 60 3>&- &
    pid=$!
    jq --argjson pid $pid '.pid = $pid | .name = "stale"' \
        "$HOME/.claude/sessions/$(pid_of "$(sid 1)").json" \
        > "$HOME/.claude/sessions/$pid.json"
    run -0 cts save
    kill $pid
    [ "$(names test.tsv)" = one ]
}

@test "save: with no sessions, keeps the snapshot" {
    add test.tsv one "$a" "$(sid 1)"
    run -0 cts save
    has 'no live sessions'
    [ "$(names test.tsv)" = one ]
}

@test "save: a session that ended drops out" {
    add test.tsv ended "$a" "$(sid 1)"
    start two "$b" "$(sid 2)"
    run -0 cts save
    [ "$(names test.tsv)" = two ]
}

# --- pause and unpause

@test "pause: a running session stays paused until started again" {
    start one "$a" "$(sid 1)"
    start two "$b" "$(sid 2)"
    run -0 cts pause one
    has '^paused one; it is still running'
    run -0 cts save
    [ "$(names test.tsv)" = two ]
    [ "$(names test.paused)" = one ]
    stop "$(sid 1)"
    start one "$a" "$(sid 1)"
    run -0 cts save
    [ "$(names test.tsv)" = 'one two' ]
    [ -z "$(names test.paused)" ]
}

@test "pause: by id, several at once" {
    add test.tsv one "$a" "$(sid 1)"
    add test.tsv two "$b" "$(sid 2)"
    add test.tsv three "$c" "$(sid 3)"
    run -0 cts pause "$(sid 1)" three
    [ "$(names test.tsv)" = two ]
    [ "$(names test.paused)" = 'one three' ]
}

@test "pause: unknown, already paused, or two of one name" {
    add test.tsv one "$a" "$(sid 1)"
    add test.tsv one "$b" "$(sid 2)"
    add test.paused two "$c" "$(sid 3)"
    run -1 cts pause none
    has 'no saved session none'
    run -0 cts pause two
    has 'already paused'
    run -1 cts pause one
    has 'names several sessions'
    [ "$(names test.tsv)" = 'one one' ]
    run -2 cts pause
}

@test "unpause: a running session goes back to the snapshot" {
    start one "$a" "$(sid 1)"
    cts pause one
    run -0 cts unpause one
    has 'which is running'
    [ "$(names test.tsv)" = one ]
    [ -z "$(names test.paused)" ]
}

@test "unpause: a missing directory, or an unknown name" {
    add test.paused one "$HOME/missing" "$(sid 1)"
    run -1 cts unpause one
    has 'is missing'
    run -1 cts unpause none
    has 'no paused session none'
    [ "$(names test.paused)" = one ]
}

@test "unpause: starts the session in a window" {
    real_tmux
    add test.paused one "$a" "$(sid 1)"
    run -0 cts unpause one
    wait_for 1
    [ "$(windows)" = one ]
    [ "$(jq -r .cwd "$HOME"/.claude/sessions/*.json)" = "$a" ]
    [ "$(names test.tsv)" = one ]
}

# --- idle

@test "idle: by the last message typed" {
    add test.tsv busy "$a" "$(sid 1)"
    add test.tsv quiet "$b" "$(sid 2)"
    add test.tsv quieter "$c" "$(sid 3)"
    typed "$a" "$(sid 1)" 2
    typed "$b" "$(sid 2)" 20
    typed "$c" "$(sid 3)" 30
    run -0 cts idle
    hasnt busy
    count 2 'quiet'
    has '^quieter  *30 days'
    run -0 cts idle 25
    count 1 'quiet'
    run -0 cts idle 40
    has 'no session in test inactive for 40 days'
    CLAUDE_PAUSE_AFTER=1 run -0 cts idle
    has '^busy  *2 days'
    run -2 cts idle soon
}

@test "idle: with nothing typed, by the transcript's time" {
    add test.tsv one "$a" "$(sid 1)"
    project "$a" "$(sid 1)"
    touch -d '20 days ago' "$(dir_of "$a")/$(sid 1).jsonl"
    run -0 cts idle
    has '^one  *20 days'
}

@test "idle -p: asks about each" {
    add test.tsv one "$a" "$(sid 1)"
    add test.tsv two "$b" "$(sid 2)"
    typed "$a" "$(sid 1)" 30
    typed "$b" "$(sid 2)" 20
    run -0 on_terminal ny idle -p
    has 'one: inactive for 30 days; pause it\?'
    [ "$(names test.tsv)" = one ]
    [ "$(names test.paused)" = two ]
}

@test "idle -p: without a terminal" {
    add test.tsv one "$a" "$(sid 1)"
    typed "$a" "$(sid 1)" 30
    run -2 cts_guard setsid -w "$script" idle -p
    [ "$(names test.tsv)" = one ]
}

# --- list

@test "list: active and paused sessions" {
    start one "$a" "$(sid 1)"
    cts save
    add test.tsv two "$b" "$(sid 2)"
    add test.paused three "$c" "$(sid 3)"
    typed "$b" "$(sid 2)" 5
    run -0 cts list
    has '^Active:$'
    has "^  one  *running  *-  *$a$"
    has "^  two  *saved  *5d  *$b$"
    has '^Paused:$'
    has "^  three  *paused  *-  *$c$"
}

# --- resume and rename

@test "resume: opens the windows in order, and save records them again" {
    real_tmux
    add test.tsv zebra "$a" "$(sid 1)"
    add test.tsv apple "$b" "$(sid 2)"
    add test.tsv mango "$c" "$(sid 3)"
    add test.paused paused "$c" "$(sid 4)"
    run -0 cts resume
    has '^attach with: '
    wait_for 3
    [ "$(windows | paste -sd ' ')" = 'zebra apple mango' ]
    run -0 cts save
    diff <(cut -f1-4 "$state/test.tsv") <(printf '%s\t%s\t%s\t%s\n' \
        zebra "$a" "$(sid 1)" "$socket" apple "$b" "$(sid 2)" "$socket" \
        mango "$c" "$(sid 3)" "$socket")
    run -0 cts resume
    count 3 'already running'
    [ "$(windows | wc -l)" = 3 ]
}

@test "save: follows windows that were reordered" {
    real_tmux
    add test.tsv one "$a" "$(sid 1)"
    add test.tsv two "$b" "$(sid 2)"
    cts resume
    wait_for 2
    "$CLAUDE_TMUX" -S "$socket" swap-window -d -s 0 -t 1
    run -0 cts save
    [ "$(names test.tsv)" = 'two one' ]
}

@test "resume: a missing directory stops it before anything starts" {
    real_tmux
    add test.tsv one "$a" "$(sid 1)"
    add test.tsv two "$HOME/missing" "$(sid 2)"
    run -1 cts resume
    has "^  two: $HOME/missing$"
    run ! windows
}

@test "resume -n: starts nothing" {
    add test.tsv one "$a" "$(sid 1)"
    run -0 cts resume -n
    has "would open window 'one' in $a .*claude --resume $(sid 1)$"
    [ "$(started)" = 0 ]
}

@test "resume: no snapshot" {
    run -1 cts resume
    has 'no snapshot'
}

@test "resume: lists the inactive sessions, or asks on a terminal" {
    real_tmux
    add test.tsv one "$a" "$(sid 1)"
    add test.tsv two "$b" "$(sid 2)"
    typed "$a" "$(sid 1)" 30
    run -0 cts resume -n < /dev/null
    has '^  one: 30 days$'
    run -0 on_terminal y resume
    wait_for 1
    [ "$(windows)" = two ]
    [ "$(names test.paused)" = one ]
}

@test "sync: names the windows after the sessions" {
    real_tmux
    add test.tsv one "$a" "$(sid 1)"
    cts resume
    wait_for 1
    "$CLAUDE_TMUX" -S "$socket" rename-window -t 0 other
    run -0 cts sync
    [ "$(windows)" = one ]
}

# --- usage

@test "usage: names every command, as does the README" {
    local cmd cmds
    run -2 cts
    cmds=$(sed -n '/^case "${1:-}" in$/,$s/^    \([a-z]*\)) .*/\1/p' "$script")
    [ "$(wc -w <<<"$cmds")" -ge 12 ]
    for cmd in $cmds; do
        has "^  claude-tmux-sessions $cmd( |$)"
        grep -qE "^\| \`${cmd}[\` ]" "$BATS_TEST_DIRNAME/../README.md"
    done
    # the whole first block of the header, and nothing after it
    [ "${lines[-1]}" = "$(awk '/^#$/ {n++} n == 1 && !/^#$/ {l = $0} END {
        sub(/^# /, "", l); print l}' "$script")" ]
}

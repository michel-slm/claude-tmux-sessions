# Shared by the tests. Each one gets a throwaway HOME, GnuPG home and state
# directory, so that no real session, transcript or snapshot is read or
# changed. The layout and the pinentry safeguard come from
# https://github.com/michel-slm/key-backup (tests/common.bash).
# shellcheck shell=bash disable=SC2016,SC2034,SC2154

bats_require_minimum_version 1.5.0
script=$BATS_TEST_DIRNAME/../claude-tmux-sessions

make_home() {
    tmp=$BATS_TEST_TMPDIR
    bin=$tmp/bin
    out=$tmp/out
    mkdir "$bin" "$out" "$tmp/home" "$tmp/work"
    mkdir -m 700 "$tmp/gnupg" "$tmp/run"
    unset "${!CLAUDE@}" "${!XDG_@}" DISPLAY GPG_TTY LANGUAGE TMUX WAYLAND_DISPLAY
    export LC_ALL=C.UTF-8 # some tests look for a message from gpg
    export HOME=$tmp/home GNUPGHOME=$tmp/gnupg TMPDIR=$tmp/work
    export XDG_RUNTIME_DIR=$tmp/run CONTAINER_ID=test
    export CLAUDE_BACKUP_GPG_OPTS="--batch --pinentry-mode loopback --passphrase right-pass"
    export PATH=$bin:$PATH
    state=$HOME/.local/state/claude-tmux-sessions
    projects=$HOME/.claude/projects

    # no test may reach a real tmux server, or ask the person running it for a
    # passphrase: both leave a note for clean_up to find
    printf '#!/bin/bash\necho "tmux $*" >> %q\nexit 1\n' "$tmp/asked" \
        > "$bin/no-tmux"
    printf '#!/bin/bash\necho pinentry >> %q\nexit 1\n' "$tmp/asked" \
        > "$bin/no-pinentry"
    chmod +x "$bin"/*
    export CLAUDE_TMUX=$bin/no-tmux
    echo "pinentry-program $bin/no-pinentry" > "$GNUPGHOME/gpg-agent.conf"
}

# run a command, only ever on the throwaway home
cts_guard() {
    [[ $HOME = "$BATS_TEST_TMPDIR"/* && $GNUPGHOME = "$BATS_TEST_TMPDIR"/* &&
        $CLAUDE_TMUX = "$BATS_TEST_TMPDIR"/* ]] || {
        echo "not the throwaway home: $HOME" >&2
        return 99
    }
    "$@"
}
cts() { cts_guard "$script" "$@"; }

# for teardown: the script removes its work directory, whatever happened
clean_up() {
    stop_sessions
    gpgconf --homedir "$GNUPGHOME" --kill all
    empty "$TMPDIR" || { echo "left in the work directory"; return 1; }
    [ ! -e "$tmp/asked" ] || { cat "$tmp/asked"; return 1; }
}

# answers <letters> <command>...: run it with the answers, one letter each
answers() {
    # shellcheck disable=SC2001
    sed 's/./&\n/g' <<<"$1" | "${@:2}"
}

# the output of the last run has, or hasn't, a line matching $1
has() { grep -qE -- "$1" <<<"$output" || { echo "no '$1' in:"; echo "$output"; return 1; }; }
hasnt() { ! grep -E -- "$1" <<<"$output"; }
# the output has $1 lines matching $2
count() {
    local n
    n=$(grep -cE -- "$2" <<<"$output") || true
    [ "$n" = "$1" ] || { echo "$n lines, not $1, match '$2' in:"; echo "$output"; return 1; }
}
empty() { [ -z "$(ls -A "$1")" ] || { ls -A "$1"; return 1; }; }

# project <dir> <session id> [text]: a transcript for a session started in dir
project() {
    local d
    d=$projects/${1//[^A-Za-z0-9]/-}
    mkdir -p "$d"
    printf '{"type":"user","cwd":"%s","message":"%s"}\n' "$1" "${3:-hello}" \
        > "$d/$2.jsonl"
}

# the project folder of directory $1
dir_of() { echo "$projects/${1//[^A-Za-z0-9]/-}"; }

# a session id made of the digit $1
sid() { echo "00000000-0000-0000-0000-000000000000" | tr 0 "$1"; }

# stand_in <program> <code>: put a stand-in first in PATH, which runs the code
# and then the real program, $real
stand_in() {
    {
        echo '#!/bin/bash'
        printf 'real=%q\n' "$(PATH=${PATH#"$bin":} command -v "$1")"
        echo "$2"
        echo 'exec "$real" "$@"'
    } > "$bin/$1"
    chmod +x "$bin/$1"
}

# --- running sessions

# Put a stand-in for claude in PATH. It records itself the way Claude Code does
# and then waits; its session's name is in $HOME/names/<session id>.
fake_claude() {
    mkdir -p "$HOME/names" "$HOME/.claude/sessions"
    mkfifo "$HOME/block"
    cat > "$bin/claude" <<'END'
#!/bin/bash
# claude --resume <session id> [kind] [name source]
jq -n --arg name "$(cat "$HOME/names/$2")" --arg cwd "$PWD" --arg id "$2" \
    --arg kind "${3:-interactive}" --arg source "${4:-user}" --argjson pid $$ \
    '{$name, $cwd, sessionId: $id, $kind, nameSource: $source, $pid}' \
    > "$HOME/.claude/sessions/$$.new"
mv "$HOME/.claude/sessions/$$.new" "$HOME/.claude/sessions/$$.json"
read -r _ <> "$HOME/block"
END
    chmod +x "$bin/claude"
}

# start <name> <dir> <session id> [kind] [name source]: a session outside tmux
start() {
    local n
    n=$(started)
    echo "$1" > "$HOME/names/$3"
    mkdir -p "$2"
    (cd "$2" && exec claude --resume "${@:3}") < /dev/null > /dev/null 2>&1 3>&- &
    wait_for $((n + 1))
}
started() { find "$HOME/.claude/sessions" -name '*.json' | wc -l; }
# until $1 sessions have started
wait_for() {
    local i
    for ((i = 0; i < 100; i++)); do
        [ "$(started)" -lt "$1" ] || return 0
        sleep 0.1
    done
    echo "only $(started) of $1 sessions started"
    return 1
}
# the process id of session $1
pid_of() { jq -r --arg id "$1" 'select(.sessionId == $id) | .pid' "$HOME"/.claude/sessions/*.json; }
stop() {
    local pid
    pid=$(pid_of "$1")
    kill "$pid"
    while [ -e "/proc/$pid" ]; do sleep 0.05; done
    rm "$HOME/.claude/sessions/$pid.json"
}

# use a real tmux, on a server of the test's own
real_tmux() {
    local real
    real=$(command -v tmux || command -v opentmux)
    printf '#!/bin/bash\nexec %q -f /dev/null "$@"\n' "$real" > "$bin/own-tmux"
    chmod +x "$bin/own-tmux"
    export CLAUDE_TMUX=$bin/own-tmux TMUX_TMPDIR=$tmp/run SHELL=/bin/sh
    socket=$TMUX_TMPDIR/tmux-$(id -u)/claude
}
windows() { "$CLAUDE_TMUX" -S "$socket" list-windows -a -F "${1:-#{window_name\}}"; }

stop_sessions() {
    local f pid
    [ -z "${socket:-}" ] || "$CLAUDE_TMUX" -S "$socket" kill-server 2> /dev/null || true
    for f in "$HOME"/.claude/sessions/*.json; do
        [ -e "$f" ] || continue
        pid=$(jq .pid "$f")
        [ "$(cat "/proc/$pid/comm" 2> /dev/null)" != claude ] || kill "$pid"
    done
}

# on_terminal <letters> <command>...: run the script on a terminal, giving the
# answers there
on_terminal() {
    local cmd
    printf -v cmd '%q ' "$script" "${@:2}"
    # shellcheck disable=SC2001
    sed 's/./&\n/g' <<<"$1" | cts_guard script -qec "$cmd" /dev/null | tr -d '\r'
}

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

# run the script, only ever on the throwaway home
cts() {
    [[ $HOME = "$BATS_TEST_TMPDIR"/* && $GNUPGHOME = "$BATS_TEST_TMPDIR"/* &&
        $CLAUDE_TMUX = "$BATS_TEST_TMPDIR"/* ]] || {
        echo "not the throwaway home: $HOME" >&2
        return 99
    }
    "$script" "$@"
}

# for teardown: the script removes its work directory, whatever happened
clean_up() {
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

#!/usr/bin/env bats
# shellcheck disable=SC2030,SC2031,SC2154  # each test is a subshell; variables
# set in common.bash
# move

setup() {
    load common
    make_home
    fake_claude
    old=$HOME/src/old
    new=$HOME/src/new
    mkdir -p "$new" "$state"
}
teardown() { clean_up; }

one() { echo "$(dir_of "$1")/$(sid "$2").jsonl"; }
# everything under the home directory: names, times and contents
snapshot() {
    (cd "$HOME" && find . -printf '%p %y %T@\n' | sort
        find . -type f -exec sha256sum {} + | sort)
}
unchanged() { diff <(echo "$before") <(snapshot); }

@test "move: transcripts and memory go along" {
    project "$old" "$(sid 1)"
    mkdir "$(dir_of "$old")/memory"
    echo note > "$(dir_of "$old")/memory/note.md"
    run -0 cts move "$old" "$new"
    [ ! -e "$(dir_of "$old")" ]
    [ "$(jq -r .cwd "$(one "$new" 1)")" = "$new" ]
    [ "$(cat "$(dir_of "$new")/memory/note.md")" = note ]
}

@test "move: only the cwd of the directory and those under it is rewritten" {
    project "$old" "$(sid 1)" "look in $old"
    printf '{"cwd":"%s"}\n' "$old/sub" "$old-other" /elsewhere >> "$(one "$old" 1)"
    run -0 cts move "$old" "$new"
    diff <(jq -r .cwd "$(one "$new" 1)") \
        <(printf '%s\n' "$new" "$new/sub" "$old-other" /elsewhere)
    grep -qF "look in $old" "$(one "$new" 1)"
}

@test "move: transcripts keep their times" {
    project "$old" "$(sid 1)"
    touch -d 2026-01-02 "$(one "$old" 1)"
    run -0 cts move "$old" "$new"
    [ "$(date -r "$(one "$new" 1)" +%F)" = 2026-01-02 ]
}

@test "move: directories under it go along, one named alike stays" {
    project "$old/sub" "$(sid 1)"
    project "$old-other" "$(sid 2)"
    run -0 cts move "$old" "$new"
    [ -e "$(one "$new/sub" 1)" ]
    [ -e "$(one "$old-other" 2)" ]
}

@test "move: names with special characters" {
    old="$HOME/src/a.b [c]*^\$ d"
    new="$HOME/src/x&y|z e"
    mkdir "$new"
    project "$old" "$(sid 1)"
    printf 'odd\t%s\t%s\t\t\n' "$old" "$(sid 1)" > "$state/test.tsv"
    run -0 cts move "$old" "$new"
    [ "$(jq -r .cwd "$(one "$new" 1)")" = "$new" ]
    [ "$(cut -f2 "$state/test.tsv")" = "$new" ]
}

@test "move: to a directory reached through a symlink" {
    mkdir -p "$HOME/synced/new"
    ln -s "$HOME/synced/new" "$HOME/link"
    project "$old" "$(sid 1)"
    run -0 cts move "$old" "$HOME/link"
    [ "$(jq -r .cwd "$(one "$HOME/synced/new" 1)")" = "$HOME/synced/new" ]
}

@test "move: -n changes nothing" {
    project "$old" "$(sid 1)"
    project "$new" "$(sid 2)"
    printf 'one\t%s\t%s\t\t\n' "$old" "$(sid 1)" > "$state/test.tsv"
    before=$(snapshot)
    run -0 cts move -n "$old" "$new"
    has '^merge '
    has 'test: one$'
    unchanged
}

@test "move: merges into a folder that exists" {
    project "$old" "$(sid 1)"
    project "$new" "$(sid 2)"
    mkdir "$(dir_of "$old")/memory" "$(dir_of "$new")/memory"
    printf '%s\n' '- both' '- old' > "$(dir_of "$old")/memory/MEMORY.md"
    printf '%s\n' '- new' '- both' > "$(dir_of "$new")/memory/MEMORY.md"
    run -0 cts move "$old" "$new"
    [ ! -e "$(dir_of "$old")" ]
    [ -e "$(one "$new" 1)" ]
    [ -e "$(one "$new" 2)" ]
    diff "$(dir_of "$new")/memory/MEMORY.md" <(printf '%s\n' '- new' '- both' '- old')
}

@test "move: merges into a MEMORY.md without a newline at its end" {
    project "$old" "$(sid 1)"
    project "$new" "$(sid 2)"
    mkdir "$(dir_of "$old")/memory" "$(dir_of "$new")/memory"
    echo '- old' > "$(dir_of "$old")/memory/MEMORY.md"
    printf '%s' '- new' > "$(dir_of "$new")/memory/MEMORY.md"
    run -0 cts move "$old" "$new"
    diff "$(dir_of "$new")/memory/MEMORY.md" <(printf '%s\n' '- new' '- old')
}

@test "move: a file in both folders stops it" {
    project "$old" "$(sid 1)"
    project "$old/sub" "$(sid 3)"
    project "$new" "$(sid 1)" other
    before=$(snapshot)
    run -1 cts move "$old" "$new"
    has 'in both folders, nothing moved'
    unchanged
}

@test "move: a running session of either directory stops it" {
    local d
    project "$old" "$(sid 1)"
    for d in "$old" "$new"; do
        start one "$d" "$(sid 1)"
        before=$(snapshot)
        run -1 cts move "$old" "$new"
        has "^  one \(pid [0-9]+\) in $d$"
        unchanged
        stop "$(sid 1)"
    done
    run -0 cts move "$old" "$new"
}

@test "move: updates every container's snapshot and paused list" {
    project "$old" "$(sid 1)"
    printf 'one\t%s\t%s\ts\tb\n' "$old" "$(sid 1)" > "$state/test.tsv"
    printf 'two\t%s\t%s\ts\tb\n' "$old/sub" "$(sid 2)" > "$state/other.tsv"
    printf 'three\t%s\t%s\ts\tb\n' "$old-other" "$(sid 3)" >> "$state/other.tsv"
    printf 'four\t%s\t%s\ts\tb\t1\n' "$old" "$(sid 4)" > "$state/test.paused"
    run -0 cts move "$old" "$new"
    diff "$state/test.tsv" <(printf 'one\t%s\t%s\ts\tb\n' "$new" "$(sid 1)")
    diff "$state/other.tsv" <(printf 'two\t%s\t%s\ts\tb\n' "$new/sub" "$(sid 2)"
        printf 'three\t%s\t%s\ts\tb\n' "$old-other" "$(sid 3)")
    diff "$state/test.paused" <(printf 'four\t%s\t%s\ts\tb\t1\n' "$new" "$(sid 4)")
}

@test "move: repairs the links of git worktrees" {
    export GIT_CONFIG_GLOBAL=/dev/null
    git init -q "$old"
    git -C "$old" -c user.name=a -c user.email=a@example.org \
        commit -q --allow-empty -m a
    git -C "$old" worktree add -q "$HOME/src/tree"
    rmdir "$new"
    mv "$old" "$new"
    run ! git -C "$HOME/src/tree" status
    run -0 cts move "$old" "$new"
    git -C "$HOME/src/tree" status
}

@test "move: lists what still names the old directory" {
    project "$old" "$(sid 1)"
    mkdir "$(dir_of "$old")/memory"
    echo "in $old" > "$(dir_of "$old")/memory/note.md"
    jq -n --arg d "$old" '{projects: {($d): {}}}' > "$HOME/.claude.json"
    run -0 cts move "$old" "$new"
    has 'mentions the old path: .*/memory/note\.md$'
    has '\.claude\.json keeps the settings of'
}

@test "move: refuses what it can't do" {
    project "$old" "$(sid 1)"
    mkdir "$HOME/a\"b"
    before=$(snapshot)
    run -2 cts move "$old"
    run -2 cts move src/old "$new"
    run -1 cts move "$old" "$HOME/missing"
    has 'does not exist'
    run -1 cts move "$new" "$new"
    has 'are the same'
    run -1 cts move "$old" "$HOME/a\"b"
    has 'not supported'
    run -1 cts move "$HOME/src/none" "$new"
    has 'no sessions recorded'
    unchanged
}

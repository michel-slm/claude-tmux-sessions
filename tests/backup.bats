#!/usr/bin/env bats
# shellcheck disable=SC2016,SC2030,SC2031,SC2154  # code for stand-ins; each
# test is a subshell; variables set in common.bash
# backup, verify and restore

setup() {
    load common
    make_home
    alpha=$HOME/src/alpha
    beta=$HOME/src/beta
    mkdir -p "$alpha" "$beta" "$HOME/.claude/plans" "$state"

    # alpha is a saved session, beta a paused one
    project "$alpha" "$(sid 1)" 'see ~/.claude/plans/quiet-river.md'
    project "$beta" "$(sid 2)"
    mkdir -p "$(dir_of "$alpha")/memory" "$(dir_of "$alpha")/$(sid 1)/subagents"
    echo '- a memory' > "$(dir_of "$alpha")/memory/MEMORY.md"
    echo '{}' > "$(dir_of "$alpha")/$(sid 1)/subagents/agent-1.jsonl"
    echo 'by id' > "$HOME/.claude/plans/$(sid 1)-plan.md"
    echo 'by path' > "$HOME/.claude/plans/quiet-river.md"
    printf 'alpha\t%s\t%s\t\t\n' "$alpha" "$(sid 1)" > "$state/test.tsv"
    printf 'beta\t%s\t%s\t\t\t1\n' "$beta" "$(sid 2)" > "$state/test.paused"
}
teardown() { clean_up; }

dir_of() { echo "$projects/${1//[^A-Za-z0-9]/-}"; }

# make a backup, $file
back_up() {
    cts backup "$out"
    file=$(find "$out" -type f)
}
# the files in $file
listing() {
    # shellcheck disable=SC2086
    gpg --quiet --decrypt $CLAUDE_BACKUP_GPG_OPTS "$file" | zstd -q -d | tar -tf -
}
# as on another machine: keep what was there in $tmp/old
new_machine() {
    mkdir -p "$tmp/old"
    mv "$HOME/.claude" "$HOME/.local" "$tmp/old/"
}
# stand-ins for gpg, when it encrypts or decrypts
on_encrypt() { stand_in gpg "if [[ \" \$* \" = *' --symmetric '* ]]; then $1; fi"; }
wrong_pass() { CLAUDE_BACKUP_GPG_OPTS=${CLAUDE_BACKUP_GPG_OPTS/right/wrong}; }
# the first $1 times gpg decrypts, give it a wrong passphrase
wrong_times() {
    echo "$1" > "$tmp/wrong"
    stand_in gpg "if [[ \" \$* \" = *' --decrypt '* ]]; then
        n=\$(cat $tmp/wrong)
        if [ \"\$n\" -gt 0 ]; then
            echo \$((n - 1)) > $tmp/wrong
            set -- \"\${@/right-pass/wrong-pass}\"
        fi
    fi"
}

# --- backup

@test "backup: name, permissions and message" {
    run -0 cts backup "$out"
    has 'wrote and checked'
    file=$(find "$out" -type f)
    [[ $(basename "$file") =~ ^claude-backup-[A-Za-z0-9_-]+-[0-9]{8}T[0-9]{6}\.tar\.zst\.gpg$ ]]
    [ "$(stat -c %a "$file")" = 600 ]
}

@test "backup: holds transcripts, memory, plans and snapshots" {
    back_up
    run -0 listing
    count 2 '^\.claude/projects/[^/]*/[^/]*\.jsonl$'
    has '/subagents/agent-1\.jsonl$'
    has '/memory/MEMORY\.md$'
    has "^\.claude/plans/$(sid 1)-plan\.md$"
    has '^\.claude/plans/quiet-river\.md$'
    has '^\.local/state/claude-tmux-sessions/test\.tsv$'
    has '^\.local/state/claude-tmux-sessions/test\.paused$'
}

@test "backup: leaves excluded sessions and their plans out" {
    local d private=$HOME/src/private
    project "$private" "$(sid 3)"
    project "$private/sub" "$(sid 4)" 'see ~/.claude/plans/secret-lake.md'
    project "$HOME/src/other" "$(sid 5)"
    project "$HOME/src/privateer" "$(sid 6)"
    echo private > "$HOME/.claude/plans/$(sid 3)-plan.md"
    echo private > "$HOME/.claude/plans/secret-lake.md"
    export CLAUDE_BACKUP_EXCLUDE=$private:$HOME/src/other
    back_up
    run -0 listing
    for d in 3 4 5; do hasnt "$(sid $d)"; done
    hasnt 'secret-lake'
    hasnt 'src-private(/|-)'
    has "$(sid 1)"
    has "$(sid 6)"
}

@test "backup: a plan shared with an excluded session stays out" {
    project "$HOME/src/private" "$(sid 3)" 'see ~/.claude/plans/quiet-river.md'
    export CLAUDE_BACKUP_EXCLUDE=$HOME/src/private
    run -0 cts backup "$out"
    has '^leaving out plan quiet-river\.md$'
    file=$(find "$out" -type f)
    run -0 listing
    hasnt 'quiet-river'
}

@test "backup: an excluded directory reached through a symlink" {
    mkdir -p "$HOME/real/private"
    ln -s "$HOME/real/private" "$HOME/link"
    project "$HOME/real/private" "$(sid 3)"
    export CLAUDE_BACKUP_EXCLUDE=$HOME/link
    back_up
    run -0 listing
    hasnt "$(sid 3)"
}

@test "backup: leaves out a plan no session is found for" {
    echo orphan > "$HOME/.claude/plans/lost-cloud.md"
    run -0 cts backup "$out"
    has 'leaving out plan lost-cloud\.md: no session found'
    file=$(find "$out" -type f)
    run -0 listing
    hasnt 'lost-cloud'
}

@test "backup: nothing saved on this machine yet" {
    rm -r "$HOME/.local"
    run -0 cts backup "$out"
}

@test "backup: a file that changes meanwhile is only a warning" {
    stand_in tar 'if [ "$1" = -cf ]; then
        "$real" "$@"
        echo "tar: x: file changed as we read it" >&2
        exit 1
    fi'
    run -0 cts backup "$out"
    has '^Warning: '
    has 'wrote and checked'
}

@test "backup: tar fails" {
    stand_in tar 'if [ "$1" = -cf ]; then "$real" "$@"; exit 2; fi'
    run -1 cts backup "$out"
    has 'the backup failed'
    empty "$out"
}

@test "backup: encryption fails" {
    on_encrypt 'cat > /dev/null; exit 2'
    run -1 cts backup "$out"
    has 'the backup failed'
    empty "$out"
}

@test "backup: the encrypted file is damaged" {
    on_encrypt '"$real" "$@"; o=${!#}; truncate -s -100 "$o"; exit 0'
    run -1 answers n cts backup "$out"
    hasnt 'wrote and checked'
    empty "$out"
}

@test "backup: the encrypted file has other contents" {
    mkdir -p "$tmp/other/claude-backup"
    touch "$tmp/other/claude-backup/manifest.tsv"
    tar -C "$tmp/other" -cf - claude-backup/manifest.tsv | zstd -q > "$tmp/other.zst"
    on_encrypt "cat > /dev/null; exec \"\$real\" \"\$@\" < $tmp/other.zst"
    run -1 cts backup "$out"
    has "doesn't decrypt to what was put in it"
    empty "$out"
}

@test "backup: the copy is damaged" {
    stand_in cp 'if [[ ${!#} = *.part ]]; then head -c 100 "$1" > "$2"; exit 0; fi'
    run -1 cts backup "$out"
    empty "$out"
}

@test "backup: wrong passphrase at the check, then right" {
    wrong_times 1
    run -0 answers y cts backup "$out"
    count 1 'Bad session key'
    has 'wrote and checked'
}

@test "backup: wrong passphrase at the check, not retried" {
    wrong_times 1
    run -1 answers n cts backup "$out"
    empty "$out"
}

@test "backup: an existing file is not overwritten" {
    stand_in date 'if [ "$1" = +%Y%m%dT%H%M%S ]; then echo 20260101T000000; exit; fi'
    back_up
    sum=$(sha256sum "$file")
    run -1 cts backup "$out"
    has 'already exists'
    [ "$(sha256sum "$file")" = "$sum" ]
}

@test "backup: no directory, or a missing one" {
    run -2 cts backup
    run -1 cts backup "$tmp/missing"
    has 'is not a directory'
}

@test "backup: snapshots outside the home directory" {
    XDG_STATE_HOME=$tmp/state run -1 cts backup "$out"
    has 'not supported'
    empty "$out"
}

# --- verify

@test "verify: counts files and session transcripts" {
    back_up
    run -0 cts verify "$file"
    has 'is complete: 9 files, 2 of them session transcripts$'
}

@test "verify: changes nothing" {
    back_up
    new_machine
    run -0 cts verify "$file"
    [ ! -e "$HOME/.claude" ]
}

@test "verify: wrong passphrase, then right" {
    back_up
    wrong_times 1
    run -0 answers y cts verify "$file"
    has 'is complete'
}

@test "verify: wrong passphrase, retried twice" {
    back_up
    wrong_pass
    run -1 answers yyn cts verify "$file"
    count 3 'Bad session key'
    hasnt 'is complete'
}

@test "verify: truncated backup" {
    back_up
    truncate -s -100 "$file"
    run -1 answers n cts verify "$file"
    hasnt 'is complete'
}

@test "verify: only the last bytes are missing" {
    # all of it still unpacks, so only gpg's integrity check shows this
    back_up
    truncate -s -5 "$file"
    run -1 answers n cts verify "$file"
    has 'damaged or could not be decrypted'
}

@test "verify: changed bytes" {
    back_up
    printf '\xff\x00\xff' |
        dd of="$file" bs=1 seek=$(($(stat -c %s "$file") / 2)) conv=notrunc status=none
    run -1 answers n cts verify "$file"
    hasnt 'is complete'
}

@test "verify: an archive without the manifest" {
    file=$tmp/other.gpg
    # shellcheck disable=SC2086
    tar -C "$HOME" -cf - .claude | zstd -q |
        gpg --symmetric $CLAUDE_BACKUP_GPG_OPTS -o "$file"
    run -1 cts verify "$file"
    has 'its manifest is missing'
}

@test "verify: no file, or a missing one" {
    run -2 cts verify
    run -1 cts verify "$tmp/missing"
    has 'is not a file'
}

# --- restore

@test "restore: on an empty machine, brings everything back" {
    touch -d 2026-01-02 "$(dir_of "$alpha")/$(sid 1).jsonl"
    back_up
    new_machine
    run -0 cts restore "$file"
    has '^snapshots: test; this container: test$'
    diff -r "$tmp/old/.claude" "$HOME/.claude"
    diff -r "$tmp/old/.local" "$HOME/.local"
    [ "$(date -r "$(dir_of "$alpha")/$(sid 1).jsonl" +%F)" = 2026-01-02 ]
}

@test "restore: keeps a newer local file, replaces an older one" {
    local a b
    a=$(dir_of "$alpha")/$(sid 1).jsonl
    b=$(dir_of "$beta")/$(sid 2).jsonl
    back_up
    echo newer > "$a"
    touch -d 'now + 1 hour' "$a"
    echo older > "$b"
    touch -d 2026-01-02 "$b"
    run -0 cts restore "$file"
    [ "$(cat "$a")" = newer ]
    grep -q hello "$b"
}

@test "restore: a file only this machine has stays" {
    back_up
    project "$HOME/src/local" "$(sid 7)"
    run -0 cts restore "$file"
    [ -e "$(dir_of "$HOME/src/local")/$(sid 7).jsonl" ]
}

@test "restore: a saved session's directory is missing" {
    back_up
    rmdir "$alpha"
    run -3 cts restore "$file"
    has "^missing \(session\) test/alpha: $alpha$"
}

@test "restore: a paused session's missing directory is only listed" {
    back_up
    rmdir "$beta"
    run -0 cts restore "$file"
    has "^missing \(paused\) test/beta: $beta$"
}

@test "restore: wrong passphrase, then right" {
    back_up
    new_machine
    wrong_times 1
    run -0 answers y cts restore "$file"
    diff -r "$tmp/old/.claude" "$HOME/.claude"
}

@test "restore: wrong passphrase, not retried" {
    back_up
    new_machine
    wrong_pass
    run -1 answers n cts restore "$file"
    has 'nothing was restored'
    empty "$HOME/src/alpha"
    [ ! -e "$HOME/.claude" ]
}

@test "restore: a truncated backup restores nothing" {
    # big enough that most of it unpacks before the damage shows
    head -c 3000000 /dev/urandom | base64 > "$(dir_of "$alpha")/big.txt"
    back_up
    truncate -s -100 "$file"
    new_machine
    run -1 answers n cts restore "$file"
    has 'nothing was restored'
    [ ! -e "$HOME/.claude" ]
}

@test "restore: no file, or a missing one" {
    run -2 cts restore
    run -1 cts restore "$tmp/missing"
    has 'is not a file'
}

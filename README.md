# claude-tmux-sessions

[![AI-DECLARATION: copilot](https://img.shields.io/badge/䷼%20AI--DECLARATION-copilot-fee2e2?labelColor=fee2e2)](https://ai-declaration.md)

Keep long-running [Claude Code](https://code.claude.com/) sessions
across restarts and machines. Each named session runs in its own
tmux window; `claude-tmux-sessions` records them, starts them again
after a reboot or crash, backs up their transcripts and memory to
move them to another machine, and follows a session's directory when
it moves.

Only sessions with a name count (`/rename` in a session, or
`claude --name`); unnamed ones are left alone.

## Requirements

- Linux (it reads `/proc`)
- bash 4.4 or later, jq, tmux
- for `backup`, `verify` and `restore`: gpg, tar and zstd

It reads the files Claude Code keeps for each running session in
`~/.claude/sessions/`, which are not a documented interface, so a
Claude Code update can break it. It was written against Claude Code
in November 2026.

## Install

Put `claude-tmux-sessions` somewhere on your `PATH`, and have Claude
Code run it after every turn with a Stop hook in
`~/.claude/settings.json`, so the snapshot stays current and each
tmux window is named after its session:

```json
{
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "claude-tmux-sessions sync >/dev/null 2>&1 || true",
            "timeout": 10
          }
        ]
      }
    ]
  }
}
```

## Use

| Command | What it does |
|---|---|
| `save` | record the live named sessions and their window order |
| `sync` | `save`, then `rename` (what the Stop hook runs) |
| `list` | show the saved and paused sessions, and the days since a message was typed in each |
| `rename` | name the tmux windows after the sessions in them |
| `resume [-n]` | start each saved session that isn't running, with `claude --resume`, in a new window, in the saved order |
| `pause <name\|id>...` | keep a session, with its transcripts, but stop resuming it |
| `unpause <name\|id>...` | start a paused session again in a new window |
| `idle [-p] [days]` | list the sessions inactive for that many days (default 14); `-p` asks whether to pause each |
| `backup <dir>` | write the snapshots, transcripts, memory and plans to one file in `<dir>`, encrypted with a passphrase, and check it |
| `verify <file>` | check that a backup can be decrypted and is complete, without unpacking it |
| `restore <file>` | put a backup's files in place and list the directories missing on this machine |
| `move [-n] <old dir> <new dir>` | after moving a directory, move its sessions' transcripts and memory along |

`-n` (or `--dry-run`) shows what would happen.

### After a reboot or crash

Start tmux and run `claude-tmux-sessions resume`. A save that finds no
live sessions keeps the old snapshot, so the Stop hook firing early
doesn't wipe it. `resume` refuses to start anything while a saved
session's directory is missing.

### Pausing sessions you don't need running

A session you exit drops out of the snapshot at the next save, and
`resume` no longer starts it. To keep one you will come back to
without running it, pause it: `claude-tmux-sessions pause <name>`.
Paused sessions stay in `list` and in backups, `resume` skips them,
and `unpause <name>` starts one again in a new window. Pausing a
running session doesn't stop it: exit it with `/exit`. If you start a
paused session again yourself (`claude --resume`), it is no longer
paused.

A session counts as inactive when nothing has been typed in it for 14
days, or `CLAUDE_PAUSE_AFTER` days. Messages from other sessions,
background results and slash commands don't count; for a transcript
with no typed message, the time it last changed is used. `idle` lists those sessions,
and `idle -p` asks about each one whether to pause it. `resume` asks
the same about the inactive sessions it would start, when run in a
terminal; otherwise it lists them.

### Moving to another machine

```sh
claude-tmux-sessions backup ~/Sync/backups     # gpg asks for a passphrase, then again
# on the other machine:
claude-tmux-sessions restore ~/Sync/backups/claude-backup-<host>-<time>.tar.zst.gpg
claude-tmux-sessions resume -n
claude-tmux-sessions resume
```

The backup holds `~/.claude/projects` (every session's transcripts
and memory), the sessions' plans in `~/.claude/plans`, and the
snapshots. A plan goes with its session, found by the session id its
name starts with or by its path in the session's transcript; one no
session can be found for is left out and reported. `restore` keeps a
local file that is newer than the backup's, and exits 3 if a saved
session's directory doesn't exist yet: clone or create it, then
resume. A paused session's missing directory is only listed. Paths are kept as they are, so both machines need the same
home directory.

`backup` decrypts the file again and compares checksums before moving
it into place, so a mistyped passphrase or a damaged file shows up at
once. Sessions can keep running: tar names each transcript that changed
while it was read, and the backup holds it as it was then. The file is
prepared in `$TMPDIR` (default `/tmp`), and `restore` unpacks there,
which takes as much space as `~/.claude/projects`.

To keep some sessions out of backups (work under embargo, a client's
code), list their directories in `CLAUDE_BACKUP_EXCLUDE`, separated
by `:`. Sessions started in those directories or under them are left
out, with their plans, and so is any directory whose name begins
with one of them followed by `-` (`~/src/private-old` for
`~/src/private`), since Claude Code's folder names don't tell `/` and
`-` apart. A session in a git worktree there is left out as well, even
if Claude Code files its transcript under the main checkout. The names
and directories of all these are left out of the backup's snapshots and
manifest too.

What other sessions wrote about the excluded ones stays in. Transcripts
that an earlier backup brought to the other machine stay there, but its
snapshot is replaced by the backup's when that is newer, so `list` and
`resume` there no longer have those sessions.

To test a backup without touching your own files, restore it into a
throwaway home and compare:

```sh
t=$(mktemp -d)
HOME=$t GNUPGHOME=~/.gnupg XDG_STATE_HOME= claude-tmux-sessions restore <file>
diff -rq ~/.claude/projects "$t/.claude/projects"
```

### Moving a directory

Claude Code files a session's transcripts and memory under
`~/.claude/projects/` by the directory it started in, so after a
checkout moves, `claude --resume` no longer finds them. Exit the
sessions, move the directory, then run
`claude-tmux-sessions move <old dir> <new dir>`. It moves the
project folders of the directory and of the directories under it,
merges into folders that already exist, rewrites the working
directory recorded in the transcripts, updates the snapshots, and
runs `git worktree repair` for a checkout with linked worktrees.
It refuses while a session of either directory is running.

## Containers

Sessions running in different [distrobox](https://distrobox.it/)
containers are saved to separate snapshots, by `$CONTAINER_ID`
(`host` outside a container), because each needs its own `claude`
and tmux to start again. Run `resume` and `restore` inside each
container. Without containers there is a single snapshot.

## Configuration

| Variable | Meaning |
|---|---|
| `CLAUDE_BACKUP_EXCLUDE` | directories, separated by `:`, whose sessions `backup` leaves out |
| `CLAUDE_PAUSE_AFTER` | days without activity after which `idle` and `resume` suggest pausing a session; default 14 |
| `CLAUDE_TMUX` | the tmux program to use, overriding the one recorded for each session |
| `CLAUDE_TMUX_SOCKET` | the tmux server name (`tmux -L`) for sessions saved outside tmux; default `claude` |

Without `CLAUDE_TMUX`, a session goes back to the tmux program that
ran its server when it was saved; for older snapshots, `opentmux` is
used if installed, otherwise `tmux`.

Snapshots, and the lists of paused sessions, are kept in
`${XDG_STATE_HOME:-~/.local/state}/claude-tmux-sessions/`.

## Tests

With [BATS](https://bats-core.readthedocs.io/) 1.5 or later (the `bats`
package on Debian, Fedora and Ubuntu):

```sh
bats tests
bats -f 'wrong passphrase' tests      # only the tests matching this
```

They need git, script (util-linux) and what the script itself does. They
run in a throwaway home directory, with a stand-in for `claude` and a tmux
server of their own, and never reach your sessions. The real passphrase
prompt is replaced by a stand-in too, so it needs trying by hand. CI runs the
tests on Debian sid, Fedora and Ubuntu 26.04.

## License

MIT; see [LICENSE](LICENSE).

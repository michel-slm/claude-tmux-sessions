# claude-tmux-sessions

One bash script, `claude-tmux-sessions`, documented in its header
comment and in README.md. Keep the two in step, and the usage range
the script prints (`sed -n '2,35p'`) matching the header.

## Checks

- `shellcheck -x claude-tmux-sessions tests/*.bash tests/*.bats`
- `bats tests` (BATS 1.5 or later). CI runs both
- A fix comes with a test that fails without it
- Test only against a throwaway `HOME`, never the real `~/.claude`:
  `tests/common.bash` sets one up, with its own GnuPG home and
  stand-ins for tmux and the passphrase prompt. In a test, run the
  script with `cts`, which refuses any other home
- The tests cover `backup`, `verify` and `restore` so far; try a change
  to another command by hand, the same way
- Commands that would touch real sessions (`resume`, `move`) get
  `-n` first

## Issues

Trimmed from sandogasa's "Issues and labels"
(https://github.com/michel-slm/sandogasa/blob/main/CONTRIBUTING.md#issues-and-labels):

- Label every issue when filing it with one kind: `bug` or
  `enhancement`, or `documentation` when that is all it is
- Title: what should change. Body: the symptom first, a concrete
  case, and "Found while ..." where that applies
- Close it from the commit: `Fixes #N` for a bug, `Resolves #N` for
  an enhancement; the README or header text changes in the same
  commit
- No milestones or scope labels while there are no releases

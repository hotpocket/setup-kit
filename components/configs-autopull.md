# configs-autopull — keep `.configs` current from the hub

**Status:** opt-in (`component_configs_autopull=yes` on a hub client). Code:
`components/configs-autopull` (the run) and `components/configs-autopull.sh`
(install/doctor, phase 07 after hub client routing). Calibration:
`tests/test-configs-autopull.sh`.

## Why

`.configs` holds the agent rules and skills; agents read them through symlinks
into the live `$GIT_HOME/.configs`. Nothing pulled it, so VMs ran on rules weeks
old (2026-11-30: dev and ai-3090 both 14 commits behind the hub).

## What it does

A user timer (`configs-autopull.timer`: 3 min after boot, then every 15 min)
runs `~/.local/lib/setup-kit/configs-autopull $GIT_HOME/.configs`:

| state | result |
|---|---|
| behind, clean | `fetch --refmap= origin +refs/heads/master:refs/remotes/origin/master`, `git merge --ff-only`; logs old -> new |
| up to date | exit 0 |
| hub unreachable | skipped, exit 0; retried next run |
| no good fetch for 24h (stamp `.git/configs-autopull.fetched`) | refused |
| local commits (ahead or diverged) | refused: they go to the hub through review |
| tracked file modified or staged (also when up to date) | refused |
| hub update would overwrite an ignored or untracked local file | refused (`--no-overwrite-ignore`) |
| origin isn't exactly one URL, `git-hub:.configs.git`, or the path isn't the checkout root | refused (the URL is never printed) |
| not on `master` / detached | refused |
| `index.lock` under 10 min old | skipped (git busy) |
| `index.lock` older | refused (a killed git); inspect, then remove it |
| another run holds the lock | skipped |

It never resets, stashes, rebases, checks out or pushes, and touches no other repo.

## Failures are visible

A refusal exits 1, so `configs-autopull.service` is a failed user unit. The
fleet dashboard (`failed-units`) and `.configs` `bin/fleet-watch` already
report failed user units; the doctor (`check`) names it too. The reason is
one line in `journalctl --user -u configs-autopull`. No other notifier.

## Kill -9 and power loss

`core.fsync=committed` comes from `git-fsync` (phase 00). The lock is
`flock` on the git dir, released by the kernel. A run killed inside the merge
leaves either a stale `index.lock` (refused after 10 min) or tracked files
that differ from HEAD (refused). Either way the unit fails, nothing local is
lost, and the box's owner fixes the checkout by hand. The run never guesses
that a dirty tree is its own half-done merge.

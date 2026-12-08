# configs-autopull — keep `.configs` at what is released

**Status:** opt-in (`component_configs_autopull=yes` on a hub client). Code:
`components/configs-autopull` (the run) and `components/configs-autopull.sh`
(install/doctor; phase 07 sources it after hub client routing, and it runs
alone as `bash components/configs-autopull.sh check|install`). Calibration:
`tests/test-configs-autopull.sh`; the hub side is in `tests/test-git-hub.sh`
(H6c-H6h, RP1-RP5, RA1-RA5, RO8a).

## Why

`.configs` holds the agent rules and skills; agents read them through symlinks
into the live `$GIT_HOME/.configs`. Nothing pulled it, so VMs ran on rules weeks
old (2026-11-30: dev and ai-3090 both 14 commits behind the hub). The hub's
master is not the answer: it carries commits release review has not passed.
Only RELEASED commits may go live.

## Release source

`configs_autopull_source` in the host conf:

| value | fetches | for |
|---|---|---|
| `hub` (default) | `origin` (`git-hub:.configs.git`) `refs/released/master` | boxes with no GitHub credential (dev) |
| `github` | remote `github`, URL exactly `configs_repo`, `refs/heads/master` | boxes with a `.configs` deploy key (ai-3090) |

`refs/released/<branch>` is published by `git-hub release` on the hub
(components/git-hub.md): GitHub's branch for a forwarding repo, the release
mark for a review-only repo. Only the release run writes it: the hub's `update`
hook refuses pushes to `refs/released*`, provisioning purges any that predate
its guard and marks the repo, and release publishes only on a marked, guarded
repo. `git-hub forward` refuses `.configs`: only a verdict's exact sha leaves. The hub lists `.configs` in `git_hub_review_all`, so every
`.configs` range, docs and vault included, is release-reviewed before it can
count as released. A passed release reaches a `hub`-source box within about 45
minutes (up to 30 for the hub's next release run, up to 15 for the timer).

## What a run does

A user timer (`configs-autopull.timer`: 3 min after boot, then every 15 min)
runs `~/.local/lib/setup-kit/configs-autopull <checkout> <remote> <url> <ref>`:

| state | result |
|---|---|
| behind the release, clean | `git merge --ff-only` to the released commit; logs old -> new |
| up to date with the release | exit 0 |
| any commit checked out that the release doesn't contain (ahead or diverged) | refused: the box runs unreleased rules. It clears by itself once release passes those commits (dev: up to about 45 min after the pass); otherwise remove them by hand |
| tracked file modified or staged (also when up to date) | refused |
| release would overwrite an ignored or untracked local file | refused (`--no-overwrite-ignore`) |
| the source remote isn't exactly its configured URL (after `insteadOf`; one URL only), or the path isn't the checkout root | refused (URLs are never printed) |
| not on `master` / detached | refused |
| release source unreachable, HEAD inside the last release fetched | skipped, exit 0; retried next run |
| release source unreachable, HEAD not in the last release fetched | refused |
| no good fetch for 24h (stamp `.git/configs-autopull.fetched`) | refused |
| `index.lock` under 10 min old | skipped (git busy) |
| `index.lock` older | refused (a killed git); inspect, then remove it |
| another run holds the lock | skipped |

At the release (advanced, up to date, an interrupted update finished, or the
source unreachable with HEAD at the last verified release), every run then runs
the checkout's own `bin/rules-lint --write-roster` (`python3 -I`, 30 s cap so the run stays inside the
unit's 5 min limit, then killed 5 s later; a timeout is logged as one), as `.configs` `setup.sh install` does, so `~/.config/agent-roster.json`
follows the checked-out Models table and `rules-lint` stays green after a
released Models change. It writes only when the roster differs, so a run killed
between the merge and the write is repaired by the next. A failed write keeps
the pull, logs `ROSTER NOT REBUILT: <reason>` and exits 1; the next run tries
again. Only the roster: the rest of `setup.sh install` (links, other generated
files) is not run unattended.

The source's tip is read first by its exact name (`ls-remote`, filtered to that
refname): fetch would otherwise take a look-alike such as
`refs/tags/refs/released/master` when the real ref is absent. Anything but one
full sha is a failed fetch. The fetch lands in `refs/configs-autopull/fetched`
and must equal that tip before the private ref (`refs/configs-autopull/released`)
moves. It runs with
`--refmap=`, `--no-tags` and `--no-recurse-submodules`; every git call runs with
`core.hooksPath=/dev/null`; the unit sets `PATH=/usr/bin:/bin`.
It never resets, stashes, rebases, checks out or pushes, and touches no other repo.

## Before enabling on a box (in order)

1. The hub (103) runs this kit: `.configs.git` has `hub.releasedCutover=done`
   (`git --git-dir=<root>/.configs.git config hub.releasedCutover`), its host
   conf lists `.configs` in `git_hub_review_all`, and a docs-only `.configs`
   push was seen going to review, not out.
2. The box's host conf names its source (`configs_autopull_source=hub|github`)
   before the new kit's install runs there.
3. The box's `.configs` checkout is clean and at or behind the release
   (`git -C $GIT_HOME/.configs merge-base --is-ancestor HEAD <released sha>`),
   or Brandon has accepted a red unit there until release catches up.
   Open decision (Brandon, via the Rules lobby): today agents pull the hub's
   master into running clones, which this timer reports as unreleased.
4. The tools the unit runs resolve under its `PATH=/usr/bin:/bin`:
   `env -i PATH=/usr/bin:/bin sh -c 'command -v git ssh flock timeout find sync'`.
5. After enabling: one run by hand (`systemctl --user start
   configs-autopull.service`), its journal line read, and later an unattended
   run seen advancing the box when a release lands.

## Failures are visible

A refusal exits 1, so `configs-autopull.service` is a failed user unit. The
fleet dashboard (`failed-units`) and `.configs` `bin/fleet-watch` already
report failed user units; the doctor (`check`) names it too. The reason is
one line in `journalctl --user -u configs-autopull`. No other notifier.
Turning the flag off makes `install` disable and stop the timer.

## Kill -9 and power loss

`core.fsync=committed` comes from `git-fsync` (phase 00). The lock is `flock`
on the git dir, released by the kernel. Before merging, the run writes
`.git/configs-autopull.pending` ("<old> <target>": same-dir temp, fsync,
rename, dir fsync). On the next run: HEAD at either end with a clean tree
means the update finished or never started, so the record is dropped and the
run carries on; HEAD at `<old>` with the index and tracked files exactly
`<target>` is finished. Anything else (a local edit on top, files a power cut
left stale) is refused and the record kept, for a human. Without the record,
a dirty tree is never taken for a half-done update.

## Not covered yet: a missing checkout

Phase 08 never pulls an existing `.configs` on a box with this component on.
But any install that finds `.configs` MISSING can clone it from `configs_repo`
(on a hub client, the hub's master: HEAD, which may hold unreleased commits):

1. the worker preamble (`profiles/worker/preamble-github-auth.sh`);
2. the workstation preamble (`profiles/workstation/preamble-github-auth.sh`,
   e.g. with `git_auth=none`);
3. phase 06 (`profiles/workstation/06-configs.sh`), which may then run the
   clone's `setup.sh` before this timer exists;
4. phase 08's clone of a missing repo (`ensure_repo` in
   `profiles/workstation/08-claude-skills.sh`), when a conduct skill is selected.

The timer then refuses (the checkout is ahead of the release), but by then the
clone is live. Until all of these bootstrap from the released ref (follow-up,
needs Brandon's yes), before any install on a box whose `.configs` is missing:
check that the hub's `.configs` master equals `refs/released/master`, or
pre-place a checkout at the released commit. Tracked in
`docs/temporary-measures.md`.

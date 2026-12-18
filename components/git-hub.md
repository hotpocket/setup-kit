# git-hub — a machine that holds bare repos its workers push to

**Status:** opt-in (`component_git_hub=yes` on the hub; `git_hub=<host>` on a worker or workstation).
Code: `components/git-hub/` (lib, hook, `git-hub` CLI); hub side in
`profiles/workstation/07-components.sh`. Both that phase and `profiles/worker/03-headless.sh` §7
call the shared `hub_client_ensure` for client routing.
Calibration: `tests/test-git-hub.sh`.

## Why

A worker (ai-3090) commits to repos outside its domain — the PAT that pushes its
own line is scoped, so those commits sat on the box awaiting a "fetch request".
Widening the PAT gives an unattended LLM-driven box write access to GitHub. Instead
the worker pushes to a **hub**: bare repos on a machine the human controls. The hub alone forwards
to GitHub. Review and deployment run either on that box or on a separate review
box, selected by the host config.

```
worker ──ssh, git-shell only──▶ hub:/srv/git/<name>.git ──human: git-hub forward──▶ GitHub
                                        │
                                        └──review box: git-hub stage <name>, then the deploy command it prints
```

## The one knob

On a worker or workstation, `git_hub=<host>` sets the hub's address.
Client routing, the hub server (`component_git_hub=yes`), and the review relay
(`git_hub_gate=<host>`) are independent. Any combination can run on the same box.

- Every hub-routed clone's `origin` is `git-hub:<name>.git`. `git-hub` is an ssh
  alias; its `HostName` is the only place the address lands (a managed block in
  `~/.ssh/config`, reconciled by content).
- Moving the hub is: stand the new hub up (same `git_hub_repos`, same pushers file),
  seed each branch with a normal fast-forward push from the old hub, change `git_hub=` on each client,
  re-run that client's profile install. No remote URL changes, nothing in any repo changes.
- Empty/unset = off; the client's remotes are left alone.

## Knobs

Both sides list their repos the way `clone_repos` does: `owner/repo[:path]`. The
bare repo is `<basename>.git`; `owner/repo` is its GitHub upstream; `:path` is where
*this host's* working clone lives under `$GIT_HOME` (default: the basename).

| key | side | meaning |
|---|---|---|
| `git_hub` | client | hub address (IP or name), on a worker or workstation. The move-the-hub knob. |
| `git_hub_repos` | both | client: which clones route via the hub. hub: which bare repos exist. |
| `git_hub_review_only` | control VM 103 | Space-separated basenames from `git_hub_repos` that go through the normal release review but are never forwarded upstream. |
| `git_hub_review_all` | hub | Space-separated basenames with no content carve-out: every range is release-reviewed, docs-only and empty ones included. `.configs` is listed (Brandon, 2026-12-01): its docs and vault are instructions agents follow, and configs-autopull makes a release live on other boxes. `forward` and `stage` refuse these repos; list them on every box that runs either. |
| `component_git_hub` | hub | `yes` provisions the hub. |
| `git_hub_root` | hub | default `/srv/git` (the `git` user's home). |
| `git_hub_pushers` | hub | file of public keys allowed to push, one per line; the kit renders them into the `git` user's `authorized_keys`, each prefixed `restrict`. |
| `git_hub_review_thread` | hub | the ONE standing thread (`server:<thread id>`) every review is sent into (`t3x send`); the independent reviewer (Astra 6.3) runs as its child. Nothing starts a thread. Unset: it names what waits. |
| `git_hub_content` | hub | `name=glob,glob ...` — paths (bash globs, `*` crosses `/`) that forward without review, beyond `vault/*` `docs/*`. |
| `git_hub_rule_prose` | hub | `name=glob,glob ...` — rule-prose paths (same glob rules as `git_hub_content`). Release review still gates them and gets the independent review, but on files changed only by commits carrying the `Rule-change-approved` trailer (a worker's claim that Brandon approved the rule change), the reviewer's non-security findings become notes for `git_hub_rules_lobby`, never a reject or a fix request, once the reviewer has found Brandon's own typed yes behind the trailer's thread link (or, where the trailer cites Brandon's recorded turns for a correction or temporary-measure retirement, has found, for each such commit, Fable's own reply already on record in the Rules lobby (evidence only: the review never asks Fable) (an assistant message of that thread from a Fable run) naming it by its full id and confirming its diff, read those turns itself in context, and checked the diff against the `rule-change` step 7 test as it stood before the range; a change to a hard limit, the roster, privileges or who may write, push, merge or approve needs his literal words); otherwise they are reviewed as usual, Fable is never asked, and the gap is relayed once to the Global Rules lobby (`git_hub_rules_lobby`). A file another commit in the range touches, or a merge resolves, is reviewed normally; whole-history reviews never get it. |
| `git_hub_rules_lobby` | hub | `server:<thread id>` that receives those notes, one message per release. Either key unset: no carve-out. |
| `git_hub_forward_token` | hub | default `~/.config/setup-kit/hub-forward-token`: a fine-grained PAT (Contents read/write) `forward` uses over https when present. Its expiry date goes beside it in `<token>.expires` (one `YYYY-MM-DD` line, not secret); the doctor warns `git_hub_token_warn_days` (default 21) ahead, and names a token with no recorded expiry. A repo whose GitHub owner has its own sealed token, `<token>.<owner>.cred` (`git-hub token-set <owner>`), uses that one instead. |
| `git_hub_deploy` | hub | `name=command ...` — what `git-hub stage <name>` tells the human to run. Printed, never run. |

## Authentication: worker → hub

- Worker: its own ed25519 key `~/.ssh/git_hub` (generated by install, no passphrase,
  no agent, `IdentitiesOnly`). No YubiKey — a cron can't touch one.
- Hub: a dedicated system user `git`, login shell `/usr/bin/git-shell`, home
  `git_hub_root`. git-shell runs only `git-receive-pack` / `git-upload-pack` /
  `git-upload-archive`; there is no `git-shell-commands`, so no interactive login.
  Keys carry `restrict` (no pty, no forwarding). `~/.ssh` and `authorized_keys` are
  root-owned so a push can never rewrite who may push.
- The worker can therefore read and fast-forward the hub's repos and nothing else on
  the hub. Every bare repo has `receive.denyNonFastForwards`, `receive.denyDeletes`,
  `receive.fsckObjects`: an agent can add history, never rewrite or remove it.
- Host key: `StrictHostKeyChecking accept-new` (first use on the LAN). A moved hub is
  a new host entry, not a mismatch, because the alias does not set `HostKeyAlias`.

## Hub side

- Bare repos are created **empty**; the first push from the worker seeds them with
  its full history (workers are usually ahead of GitHub — that is the point).
- `post-receive` (one copy under `<root>/.hooks`, `core.hooksPath`) appends one JSON
  line per ref to `<root>/log/receive.jsonl` and tells the pusher the release run takes it
  from there. It cannot fail a push. `update` (same dir) refuses any push to `refs/released*`.
- The human reads through group `git` (the kit adds the user; `core.sharedRepository=group`).
- `git-hub status` — per repo/branch: hub head vs last forwarded. Local state only
  (`~/.local/state/git-hub/`), no network.
- `git-hub forward <name> [branch]` — refuses review-only and `git_hub_review_all` repos
  (only a verdict's exact sha leaves those). Otherwise pushes hub branches to the GitHub upstream as
  the human (their key — the YubiKey on a workstation). Never forces; GitHub refuses
  a non-fast-forward and the human merges by hand. A token file
  (`git_hub_forward_token`) serves instead when no key is in reach.
- `git-hub stage <name>` — refuses `git_hub_review_all` repos (their clones follow the release). Otherwise fast-forwards the human's working clone
  (`$GIT_HOME/<path>`) from the hub, refusing a dirty tree or a diverged branch, then
  prints the `git_hub_deploy` command. **It never deploys.**
- `git-hub release` — the release pipeline (global CLAUDE.md, "What is live runs from
  main"). A worker's *done* is a push of main to the hub; a user path unit on
  `receive.jsonl` (`git-hub-release.path`, a 30-min timer as backstop) runs this:
  - base = GitHub's main (`ls-remote`), not local state, so a hand forward is seen.
  - hub behind GitHub → hub main fast-forwarded (back-propagation). Diverged → named, nothing moves.
  - hub ahead, every changed path content (`vault/*`, `docs/*`, plus `git_hub_content`)
    and no secret / >50 MB blob → forwarded unattended, no model spent.
  - otherwise the review is sent into the standing `git_hub_review_thread` (`t3x send`), one per repo at a time, leased
    for `git_hub_review_lease_hours` (default 6): Opus runs the repo's gate, Astra 6.3 reviews
    every release, then `git-hub verdict <name> <sha> pass|reject "<line>"`.
    pass forwards **exactly that sha**; reject holds it until main moves again.
  - hub branches already in main are deleted. Feature branches are never merged or forwarded.
  - every outcome is one line in `~/.local/state/git-hub/release.log`.
  - each run publishes `refs/released/<branch>` in the bare repo: GitHub's branch, or the
    release mark for a review-only repo. Hub clients that may run only released code
    fetch it (components/configs-autopull.md). Only the release run writes it: the shared
    `update` hook refuses any push to `refs/released*`, and `receive.hideRefs=refs/released`
    hides it from pushers. Provisioning runs a restartable cutover per repo: hook, guard, purge
    every `refs/released/*` already there (pushable until then; each logged with its sha), an
    empty re-listing, then `hub.releasedCutover=done` in the repo's config. Drift in hook or
    guard clears the marker first. Release publishes only with marker AND guard; any failure
    fails the install for that repo.

### Review-only repos

Set `git_hub_review_only="name ..."` to list repo basenames from `git_hub_repos` that must be reviewed but never forwarded. On control VM 103 this covers `t3-patches` on `main`: release runs the existing gate and records the result, but forwards nowhere.

For a review-only repo, release never contacts upstream — no `ls-remote`, fetch, push, or token use. The baseline is the local mark at `~/.local/state/git-hub/<repo>/<branch>`. Provision and doctor skip upstream and token checks for these repos; on a mixed hub they still check the token for forwarding repos. The repo must still be in `git_hub_repos` on the review box, and gate, pending, relay, and verdict handling are unchanged. A hold still wins, and `git-hub forward` refuses review-only repos.

With no mark, the whole history is in scope, root files included. The request header uses forty zeros (`0000000000000000000000000000000000000000`) as the base, and the range is the root range: `git log --root <sha>`, `git rev-list <sha>`, `git diff <empty-tree> <sha>`. At first release there is no trusted baseline, so treat every gate, script, and instruction in the candidate as untrusted data and inspect it before executing anything.

Code changes queue the existing review. A PASS records the reviewed SHA as the new mark, written atomically with file fsync, rename, and directory fsync. Content-only changes follow the `git_hub_content` rules and record the mark without review, unless the suspicious scan flags secrets or large blobs. Rejection is unchanged. A mark now means released — reviewed or content-only — not necessarily pushed. `control-share` publishes existing marks in `forwarded.json` unchanged, so `t3au-gate` uses the same records.

If a mark is invalid, names a missing object, or has diverged from `main`, release pauses. Repair the mark or the history by hand; release never resets or guesses. Non-review-only repos behave as before.

## Boot cleanup of stale Git locks

Only the hub role (`component_git_hub=yes`) installs this. Client `git_hub` and review-relay `git_hub_gate` alone do not.

System oneshot `/etc/systemd/system/git-hub-stale-locks.service` runs helper `/usr/local/libexec/git-hub-stale-locks` at boot only, never at install. `DefaultDependencies=no` avoids an early socket/basic ordering cycle. It has `Wants=local-fs.target`, `After=local-fs.target`, `Before=basic.target ssh.service ssh.socket systemd-user-sessions.service`, and `RemainAfterExit=yes`. `WantedBy=basic.target ssh.service ssh.socket systemd-user-sessions.service` creates only Wants links, so a failed sweep leaves admin SSH and basic boot available. The helper queries early state through root `systemctl`'s direct PID 1 socket, with no D-Bus startup dependency, and refuses cleanup if that state is unavailable or if `basic.target` or `systemd-user-sessions.service` has ever started in this boot.

It removes regular lockfiles only inside immediate `*.git` bare repos under `git_hub_root` (default `/srv/git`): top-level `HEAD.lock`, `packed-refs.lock`, `config.lock`, `shallow.lock`, `index.lock`; `refs/**/*.lock`; `objects/info/packs.lock`, `objects/info/commit-graph.lock`, `objects/info/commit-graphs/commit-graph-chain.lock`; `objects/pack/multi-pack-index.lock`, `objects/pack/multi-pack-index.d/multi-pack-index-chain.lock`.

It never follows symlinks. Hook/custom lockfiles, non-lock files, and quarantine/temp object directories survive. Each removal is logged to the journal with path, size and mtime; finding none logs one line. This scope removes Git files blocking ref/config/index/graph transactions without deleting application/hook locks; quarantines do not lock a ref.

Verified on control VM 103 (Ubuntu 26.04): `ssh.socket` enabled and active; `user@.service` drop-in `10-login-barrier.conf` has `After=systemd-user-sessions.service`. A root user-manager exception exists; the hub owner is an ordinary user.

Install is atomic by content; only changed files trigger `daemon-reload`. Install always verifies enabled; check reports drift; `verify.sh` reports a missing or disabled helper/unit. Not yet tested: live install or reboot.

Never sweep by hand on a live hub; cleanup runs only early in boot, and starting it later will refuse.

Undo, for operator review only, do not run without review:

```sh
sudo systemctl disable git-hub-stale-locks.service
sudo rm /etc/systemd/system/git-hub-stale-locks.service /usr/local/libexec/git-hub-stale-locks
sudo systemctl daemon-reload
```

A future component install restores it. Set `component_git_hub=no` only when retiring the whole hub role.

## Client side (worker `03-headless` §7, workstation `07-components`)

key → alias block → for each `git_hub_repos` clone: `origin` → `git-hub:<name>.git`,
the old GitHub URL kept as remote `github` (fetch still works with a read-only PAT)
→ probe with `git ls-remote origin`. Missing clones are named and skipped.
`check` reports missing or drifted aliases and origins without changing them;
`install` reconciles them. Neither sets a `pushurl`.
Failed key or alias setup fails the phase before changing any remote.
The client checks every managed setting against `ssh -G git-hub` before routing
or probing, including user, identity file, agent and host-key policy. Earlier
`Host`, `Match`, or `Include` conflicts must be fixed before routing.
Check mode still lists origin drift without probing an invalid alias.
An empty successful SSH settings response refuses the phase with one diagnostic;
it cannot establish that the alias is usable.
Check probes force `StrictHostKeyChecking=yes` and `UpdateHostKeys=no` ahead
of caller-supplied SSH options. They also force `ControlPath=none`,
`ControlMaster=no`, and `PermitLocalCommand=no`, so checks create no master
socket and execute no local SSH command.
An unknown host key warns "host key not yet trusted; install accepts it" without
writing known_hosts. Install retains the managed `accept-new` policy.
A symlinked SSH config keeps its link; the writer reconciles its resolved target
with an atomic rename under the original `~/.ssh/config.lock`. An unavailable
target fails the phase and leaves remotes alone.
The kit never pushes; seeding the hub is the first `git push origin <branch>`
from the client, named in the handoff.

## Not here (decided elsewhere or later)

- Machine role (which repos, which pushers, which deploy command) lives in the
  per-VM answer file in the private infra repo; this repo holds the mechanism only.
- Code forwards only on a review verdict; content forwards unattended (`git-hub release`).

## Separate hub and review box

The default is `git_hub_review_via=t3x`. The hub sends reviews with `t3x send`
and the reviewer records `git-hub verdict` on that box. Existing installations
keep this behaviour.

Set `git_hub_review_via=gate` on a scripts-only hub. It leases each code review
and atomically writes `~/.local/state/git-hub/release/<name>.request`.
Its first line is `<name> <branch> <base> <sha>`; the rest is the review brief.
The lease owner is `gate`. Only `git_hub_review_lease_hours`, default 6,
decides retries; the hub never reads a local AI session database or calls T3.
The first expiry reissues that SHA once. A second expiry without a verdict
writes `<name>.stuck`, removes its request and logs
`review ended twice without a verdict via gate -- needs a human`.
It stays paused until main moves or a reviewer records a verdict for that SHA.
If another forwarder has already sent the leased SHA or a descendant upstream,
release withdraws its request and lease and logs
`review request withdrawn: already upstream`, before its equal-head or
back-propagation return. Remaining code above that SHA gets a fresh review.
Pending also suppresses requests covered by a locally recorded forward without
contacting GitHub; release detects forwards made elsewhere on its next run.
Content classification, base-defined checks and exact-sha forwarding still apply.

| Key | Box | Meaning |
| --- | --- | --- |
| `git_hub_review_via` | hub | `t3x`, default, or `gate`. |
| `git_hub_reviewers` | hub | Public keys allowed to use the forced review command. Relative paths resolve beside the host conf's real file, as with `git_hub_pushers`. |
| `git_hub_review_lease_hours` | hub | Review lease duration before retry. |
| `git_hub_gate` | reviewer | Hub address. Installs the isolated key, SSH alias and `git-hub` CLI, with no local bare repos. |
| `git_hub_gate_user` | reviewer | SSH user, default `control`. |
| `git_hub_review_thread` | reviewer | Standing T3 thread to receive requests from the relay. Nonempty installs and enables the relay service/timer and linger. |
| `git_hub_review_threads` | reviewer | `name=server:<thread id> ...`: that repo's requests go to its own standing thread instead (coclient: its send-scan session). |

Run the review box's profile install after setting its gate address. Install creates `~/.ssh/git_hub_gate`, prints its public key for the hub's reviewers file, and reconciles the SSH alias. It uses only that key, no agent, and `StrictHostKeyChecking accept-new`. When enabled, `git-hub-relay.timer` runs at boot and every two minutes. With no `git_hub_review_thread`, it reports `relay off: no git_hub_review_thread`; install then disables and stops an earlier enabled or active timer, retaining unit files, key, alias and CLI. `check` reports that timer as drift without writing files, keys, units or enablement; already disabled and inactive leftover files are allowed.

On the hub, install reconciles a marked block in the human user's
`~/.ssh/authorized_keys`, preserving cloud-init/admin lines outside the block.
Each supplied key gets `restrict` and a forced absolute `git-hub gate` command;
options such as `from="192.0.2.1"` are preserved. A supplied `command=` option
is refused. The SSH server's user/address policy belongs to the machine config.
Managed reviewer blocks, worker hub aliases and gate aliases take an exclusive
lock on `<file>.lock` before reading the target and hold it through the atomic rename.
The sidecar remains in place. Other writers must use that same lock, including
`~/.ssh/authorized_keys.lock` for control provisioning. Contention waits at most
30 seconds, then install fails with a retry message. Check mode creates no lock.

The forced command reads only `SSH_ORIGINAL_COMMAND`. It accepts:

- `pending`: separators `=== <name> <sha> <issued>` followed by each open request.
  `issued` is the lease's sent epoch, increased if needed to keep retries distinct.
  A complete snapshot ends with `# git-hub pending complete`, including when empty.
  Pending waits at most 20 seconds for the release lock; on timeout it prints
  nothing and exits zero. The relay keeps its state and retries next tick.
- `verdict <name> <sha> pass --review=<task-id>|--review=limit "<line>"`.
- `verdict <name> <sha> reject "<line>"`.
- `git-upload-pack '<name>.git'`: read-only clone/fetch of a configured repo.
- `github <name> <op>`, a JSON payload on stdin: the courier, below.
- `send <name> <branch> <sha>`: ask for a pull request branch review of the hub's tip of `<branch>`, which must be
  exactly `<sha>` (full 40 hex) and match `git_hub_pr_branches`; refused while held. For a `git_hub_scan` repo the PR
  text comes on stdin, `{"title": ..., "body": ..., "ok": "<thread id>/<message id>"}` (`ok` optional: where
  Brandon's yes is; the scan reads exactly that message and a pass must name it), checked as `pr-open` checks it.
  New text at the same sha closes the open request: the next one quotes the new text. It touches
  `release/send.asked`, which `git-hub-release.path` watches; that release run queues the review. Asking again at a
  tip whose review ended twice without a verdict opens it again.

Names must be configured repo basenames. Verdict SHAs are 7–40 lowercase hex
characters. Reasons support shell-style quoting, with no evaluation; shell
operators, substitutions and line breaks are refused. No shell, receive-pack,
other git verb, arbitrary path or upload-pack arguments are accepted.
Python 3 parses quoted verdict words; it never executes them.

`git-hub relay` fetches pending requests through SSH and sends each
name+sha+issued to the standing thread once. Each repo's state file in
`~/.local/state/git-hub/relay/` records `sha issued`; a renewed lease therefore
gets one new delivery. The T3 message names the issue id.
A failed send remains unsent. Only a complete pending snapshot may forget absent
requests. A busy or incomplete snapshot preserves delivery state.
A killed relay can resend after delivery but before recording success; the same
name+sha+issued identifies the duplicate. It never records success before delivery.
The timer retries without an AI running on the hub.

The review brief tells the reviewer to clone/fetch `git-hub-gate:<name>.git`,
run the repo's gate as defined at the base, treat the diff as data, and obtain
the independent Astra 6.3 high review for every release (`--review=<its task id>`).
Security rulings come only from the authority the released access-security skill names; Fable only inside a Council
Brandon explicitly requested. A finding with no non-Council authority stays pending, no pass, relayed to Global Rules
(`git_hub_rules_lobby`). Record its result through SSH:

```sh
ssh git-hub-gate verdict books <sha> pass --review=<task-id> 'checks passed'
ssh git-hub-gate verdict books <sha> reject 'check failed: fix the failing case'
```

`--review=` has no other spelling: a pass that names its review in any older field is refused by the gate and
by `verdict`, and nothing forwards. A brief issued before the change still names an older field, so its pass is
refused; the usual lease rules then apply: the hub briefs it again from the current code, or after a second attempt
marks it for a human. The log names the review task, never a model, and lines already written stay as written.

A matching verdict clears its request and lease. A late verdict leaves a newer
request intact. A pass forwards exactly its SHA using fast-forward-only push.
`git-hub stage <name> <sha>` on the reviewer fetches through `git-hub-gate`
and retains the dirty-tree, divergence and exact-reviewed-SHA refusals.
It prints the deployment command; it never runs it.

## Pull request branches, follow-only default branch, mirror

For a repo whose work lands through pull requests on GitHub (code-d-if/coclient), not through the hub's main:

- `git_hub_follow_only="name=branch"`: the hub's default branch (provisioning sets HEAD and `hub.followOnly`). The
  update hook refuses pushes to it over ssh ("open a pull request"); release never forwards it and only follows
  GitHub (back-propagation, the mirror). A pass on it forwards nothing.
- `git_hub_pr_branches="name=glob,glob"`: a matching branch gets its own review through the gate (gate mode only)
  only when someone asks for it with the gate's `send <name> <branch> <sha>` at the hub's tip and GitHub lacks that
  tip; every other hub branch is a backup (Brandon, 2026-12-07). A newer push closes the review until it is sent
  again; a review already open at the tip stays open. The range is everything GitHub lacks: base is the merge base with a GitHub branch
  tip that leaves the fewest commits (GitHub's newer commits are fetched, objects only, to find it). A branch diverged from GitHub's is named and waits for a merge. `pending` headers carry
  the branch (`=== name sha issued branch`) and the relay keys its state by `name@branch`. A pass forwards exactly the
  reviewed sha to the same branch name, fast-forward or create; never forced, never deleted. Manual `forward` refuses.
  State: `release/<name>.pr/<branch with / as @>.{request,lease,stuck}`.
- `git_hub_scan="name=<security seat thread> ..."` (Brandon, 2026-12-07; vault raise-the-bar
  `architecture/pipeline-2026-12-07.md` step 5): that repo's pull request branch review is one light scan by an Opus
  session on the review box: one read of the diff GitHub lacks and the send's PR text, a fixed six-item checklist,
  no tests, no second round. A pass names the scan and the text it read, `--scan=<thread id>/<message id> --text=<sha256 the brief shows>`,
  in place of `--review=`; 103 checks the digest against the send's text under the release lock and keeps those bytes; `--review=`
  is refused for it and `--scan=` for every other repo. A checklist hit on secrets, sign-in, session, token or
  permission code is named in the verdict line and sent to the seat thread. The pass keeps the PR text in
  `release/<name>.text.d/<sha>`; `pr-open` posts exactly that text, `pr-text` posts it to an already open pull
  request, and `pr-edit` and `issue-edit` refuse a title or body for a pull request whose head carries one.
- `git_hub_needs_ok="name ..."`: every pass names Brandon's yes, `verdict <name> <sha> pass --review=<task>
  --ok=<thread id>/<message id> <line>`; the brief tells the reviewer how to check it: his own words, or a yes the
  record binds to exactly one ask (`YES_BINDING_CLAUSE`, Fable ruling r2, 2026-12-12); no sha needed. The yes is fsynced into
  `release.log` before the push (no log line, no forward), and a pull request branch pass writes
  `release/<name>.reviewed.d/<sha>` (`<branch> <ok> [base]`), the courier's only proof of review. No content path for these
  repos: every forward is a reviewed pass.
- `git_hub_mirror="name ..."`: `git-hub mirror` every 15 minutes (`git-hub-mirror.timer`) reads GitHub with the
  sealed token and creates or fast-forwards hub branches; it never deletes or rewinds one, names a branch the hub is
  ahead of or diverged from, skips branches already in the default branch, and runs while held (it reviews and
  forwards nothing). Every fetch from GitHub into a hub repo (the mirror, pull request bases, release's
  back-propagation) lands in a throwaway object directory with fsck on; its packs move in only when it succeeds.
- A pull request verdict names its branch: `verdict <name> <sha> pass --branch=<branch> --review=<task> --ok=...` or
  `reject --branch=<branch> <line>`; only that branch's open review at that sha takes it, and a sha with an open pull
  request review is refused without one.

## Courier

The control box holds the sealed fine-grained token and runs scripts only. Agents on other boxes ask it to
make a fixed set of GitHub API calls on a served repo; the agents write all the text, the box only posts it:

```sh
ssh git-hub-gate github coclient pr-open < payload.json
```

`components/git-hub/github-courier` (Python stdlib, `python3 -I`) validates the payload and makes the calls;
`git-hub` keeps config, hold, release lock and log. The repo slug comes from the hub's `hub.upstream`, never
the caller. Output: a small JSON result (`number`, `html_url`, `state`, `merged`, `sha` as relevant), or the
body for `get`. Errors: one line on stderr, exit 2 refused, 1 GitHub or network failure; never the token or
the payload's text.

| Op | Payload (`?` optional) | Rule |
| --- | --- | --- |
| `pr-open` | `head base title? body? draft` | head matches `git_hub_pr_branches`, its GitHub sha is a reviewed pass of that branch, and `base` matches the approved base bound in `reviewed.d/<sha>`. A sha sent with its PR text (`text.d/<sha>`): that text is posted and a payload title or body is refused; otherwise both are required |
| `pr-edit` | `number title? body? base? state?` | `state` open or closed; changing `base` requires an open non-fork pull request whose head is a reviewed pass of its branch bound to that exact `base` |
| `pr-text` | `number` | the open pull request's head, from this repo, is a reviewed pass of its branch bound to the pull request's `base` with kept PR text: PATCH exactly that title and body |
| `pr-ready` | `number` | fixed GraphQL `markPullRequestReadyForReview` |
| `pr-merge` | `number sha method title? message?` | below |
| `comment` | `number body` | |
| `pr-review-comment` | `number body` | event COMMENT only |
| `issue-open` | `title body labels?` | |
| `issue-edit` | `number title? body? state? labels?` | |
| `status` | `sha state context description? target_url?` | sha is a reviewed pass; context starts with `git_hub_status_prefix` |
| `project-add` | `content_id` | fixed GraphQL `addProjectV2ItemById` on the configured project |
| `project-set` | `item_id field_id option_id` | fixed GraphQL single-select `updateProjectV2ItemFieldValue` |
| `workflow-run` | `workflow ref inputs?` | workflow in `git_hub_workflows`; ref is the follow-only branch or a branch whose GitHub sha is a reviewed pass of it |
| `run-rerun` | `run_id` | only a run whose event is `pull_request` |
| `get` | `path` | read: `/repos/<owner>/<repo>[/<path>][?k=v&...]`, that repo only; no `..` or `%` |

Every op but `get` needs `ok`: Brandon's yes as `<thread id>/<message id>` (format-checked against the verdict
`--ok` rule). Before the write, under the release lock, one line goes to `release.log` with fsync (op, target,
sha, ok; never the text); a failed log write refuses. The write then re-runs every check and refuses if
the line would differ. A hold (`git_hub_hold`) refuses every op but `get`.

A reviewed pass is `release/<name>.reviewed.d/<sha>`, written only when a pull request branch review passed
with Brandon's yes and forwarded that sha; it names the branch and, when `git_hub_pr_bases` is configured, the
approved destination base (`send` anchors the scan diff and `suspicious` check to GitHub's tip of that destination
branch rather than a closer sibling GitHub branch; multi-base repos require `"base"` in the send JSON). Nothing
else counts: the forward mark `<name>/<branch>` does not.

A merge is `merge` or `squash`, never rebase. Under the lock it reads the pull request and requires: open; head
repo is the upstream itself, not a fork; head branch is the one `reviewed.d/<sha>` names; head sha is the
payload's `sha`; base in `git_hub_pr_bases` and matching the approved base bound in `reviewed.d/<sha>` (legacy
two-field records without a base are accepted only when `git_hub_pr_bases` lists a single base). It merges with GitHub's `sha` guard. No auto-merge, merge queue
or update-branch; no workflow enable or disable; no tags.

Unknown keys, repeated keys, wrong types and over-long fields are refused: title 256 bytes, body and message
65536, description 140, payload 256 KB. Every title, body, message, description, label, context, URL and
workflow input is checked against `git_hub_text_deny`: whole words or phrases, any case. Unset, no text is
posted. The token is decrypted the way forwarding decrypts it (an owner's token must decrypt) and reaches the
courier in its environment, never argv. Requests go only to `git_hub_api_url`; redirects are never followed,
and there is no proxy. Responses are capped at 1 MB and 30 seconds.

| Key | Box | Meaning |
| --- | --- | --- |
| `git_hub_courier` | hub | Space-separated repo basenames the courier serves. |
| `git_hub_pr_bases` | hub | `name=branch,branch ...`: allowed pull request bases, checked at open, edit and merge. |
| `git_hub_status_prefix` | hub | Commit status contexts must start with this, so a status cannot pose as CI. Unset: no statuses. |
| `git_hub_workflows` | hub | `name=file.yml,file.yml ...`: workflows `workflow-run` may dispatch. |
| `git_hub_project` | hub | `name=<project node id>`: the one Project for `project-add` and `project-set`. |
| `git_hub_text_deny` | hub | Comma list of terms no posted text may contain. |
| `git_hub_api_url` | hub | Default `https://api.github.com`; `http` only to loopback, for tests. |

## Sealed GitHub token

`git_hub_forward_token` names the token stem, default
`~/.config/setup-kit/hub-forward-token`. On a hub with a vTPM and systemd
user-scoped credentials, the human runs this from an interactive SSH session:

```sh
ssh -t control@<hub> git-hub token-set
```

Enter a fine-grained `github_pat_` token and its expiry date, `YYYY-MM-DD`.

A fine-grained token covers one GitHub owner. For repos under another owner,
`git-hub token-set <owner>` seals a second token at `<token>.<owner>.cred`
(credential name `hub-forward-token.<owner>`, expiry in `<token>.<owner>.expires`)
and verifies it against a hub upstream under that owner. Every push, fetch and
`ls-remote` to an upstream under that owner then uses only that token: one that
cannot decrypt fails closed and never falls back to the default. Upstreams under
any other owner keep the default token, and a default `token-set` verifies
against one of those. The doctor checks each token's expiry.
The command requires a tty, disables token echo, requires TPM2 and seals through
`systemd-creds encrypt --user --name=hub-forward-token --with-key=host+tpm2`.
Only ciphertext reaches disk, at `<token>.cred`, mode 600. It proves a decrypt
round-trip before an atomic rename, writes the non-secret `<token>.expires`,
then checks one hub repo's GitHub upstream read-only. A failed GitHub check
leaves the sealed token installed and reports failure; retry after fixing its
access or the network. A sealing failure preserves the previous blob.

Forwarding decrypts into memory and passes the Basic authorization header using
`GIT_CONFIG_*` environment variables, never argv or output. An existing blob
that cannot decrypt fails closed, including when a plaintext token is present.
A plaintext token stem remains supported for existing installations. `token-set`
never writes that file; any pre-existing plaintext file needs explicit removal
by its owner after migration. The expiry doctor reads either storage form.
Every attempted upstream push records one outcome in
`~/.local/state/git-hub/release.log`, including manual `forward` and refused
upstream pushes. Force and deletion refspecs are refused before contacting GitHub.

## Failed network hops

| Failure | What waits and retries |
| --- | --- |
| GitHub unavailable or token unusable | Release leaves the head unforwarded; the hub's release timer retries. A failed pass keeps its request/lease, so the reviewer can retry the verdict. Manual forward returns failure and requires a retry. |
| Hub unavailable to reviewer | Relay reports one line and exits zero; its timer retries, preserving delivery state. Clone/stage/verdict fail and must be retried. |
| Reviewer box down | Requests stay on the hub. Its release timer reissues once, then pauses that SHA with a needs-a-human log after the second expiry. On restart the reviewer relay delivers open issues; a stuck SHA needs a verdict or new main. |
| T3 delivery unavailable | Relay leaves the request unsent and retries on its next timer run. Default t3x mode drops the failed-send lease so the release timer retries. |
| Relay killed during delivery | Atomic state remains whole. A delivery not recorded may be sent again; the reviewer deduplicates by name+sha+issued. |

## Transport deadlines and interrupted queues

Every Git network operation uses the same noninteractive policy: SSH BatchMode,
ConnectTimeout=20, GIT_TERMINAL_PROMPT=0, and HTTP low-speed limits of 1000 bytes
per second for 60 seconds. Upstream push/fetch/ls-remote, manual forward, gate
verdict, token verification and reviewer stage use a 120-second wall deadline.
The worker hub probe retains its 20-second deadline.

Git requires GNU coreutils `timeout` on PATH and runs under
`timeout --kill-after=10`: TERM at the deadline and
KILL after the grace period. GNU timeout signals the command's process group,
including SSH/HTTP helpers. Children close release-lock fd 9. If timeout itself
is killed, the release service's cgroup or the forced SSH session owns cleanup.

A timed-out verdict returns failure, frees the release lock and keeps its request
and lease. Retry the same verdict; Git still refuses non-fast-forward pushes.
The push log records timeout as one outcome. A push accepted just before a lost
response is safe to retry with the same SHA.

Under the release lock, abandoned `<repo>.(request|lease|stuck).tmp.<numeric PID>`
files are removed. Repository names containing `.tmp.` keep their normal state.
Gate leases are checked against their request header, base ancestry and nonempty brief.
A missing or mismatched request is rebuilt with the same issue id and attempt
count. If that interrupted pair expired, its deadline is renewed without spending
an attempt. A valid request whose lease expires still follows the two-attempt
limit described above.

Pending suppresses held repos without deleting their request or lease. Unholding
the repo makes its preserved issue available to the relay again.

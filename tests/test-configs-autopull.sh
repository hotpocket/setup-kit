#!/bin/bash
# Calibration for component_configs_autopull (components/configs-autopull.md).
# Local bare repos stand in for the hub and GitHub; a stand-in ssh serves the
# git-hub and github.com-configs aliases from them. A clone is the VM's
# .configs. No network, no real systemd: phase 07 runs on the memory
# fixture's fake machine.
source "$(dirname "$0")/memory-fixture.sh"
RUN="$KIT_DIR/components/configs-autopull"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
G="$TMP/git"; HUB="$TMP/hub.git"; GH="$TMP/gh.git"; C="$G/.configs"; W="$TMP/writer"
GH_URL=git@github.com-configs:hotpocket/.configs.git
commit() { echo "$2" > "$1/$3"; git -C "$1" add -A && git -C "$1" commit -qm "$2"; }
push() { git -C "$W" push -q origin master; }
release() { git --git-dir="$HUB" update-ref refs/released/master "$(git -C "$W" rev-parse "${1:-HEAD}")"; }
fresh() {   # hub one released commit ahead of a clean clone; writer holds the hub's view
  rm -rf "$G" "$HUB" "$GH" "$W"; mkdir -p "$G"
  git init -q --bare -b master "$HUB"
  git clone -q "$HUB" "$W" 2>/dev/null; commit "$W" one rules.md; push; release
  git clone -q "$HUB" "$C"; route "$HUB"
  commit "$W" two rules.md; push; release
  git clone -q --bare "$HUB" "$GH"; echo "$GH" > "$TMP/ghpath"   # GitHub = what is released
}
route() {   # origin stays the hub alias; the stand-in ssh serves it from a local path
  git -C "$C" remote set-url origin git-hub:.configs.git; echo "$1" > "$TMP/hubpath"
}
cat > "$TMP/bin/ssh" <<'SH'
#!/bin/bash
case "${*: -2:1}" in
  git-hub) p="$(cat "$TMP/hubpath")" ;;
  git@github.com-configs) p="$(cat "$TMP/ghpath")" ;;
  *) exit 255 ;;
esac
[[ -e "$TMP/switch-during-fetch" ]] && git -C "$TMP/git/.configs" checkout -q -b side
exec git-upload-pack "$p"
SH
chmod +x "$TMP/bin/ssh"; export TMP
pull() { "$RUN" "$C" origin git-hub:.configs.git refs/released/master > "$TMP/out" 2>&1; rc=$?; }
pullgh() { "$RUN" "$C" github "$GH_URL" refs/heads/master > "$TMP/out" 2>&1; rc=$?; }
at() { [[ "$(git -C "$C" rev-parse HEAD)" == "$(git -C "$W" rev-parse "$1")" ]]; }

# ---- what it follows: the release, never the hub's unreleased master
fresh; commit "$W" three rules.md; push   # on the hub, not released
pull
assert 'behind: fast-forwards to the RELEASED commit, not the hub master' '(( rc == 0 )) && at HEAD~1 && [[ "$(cat "$C/rules.md")" == two ]] && grep -q -- "-> .* (1 commit" "$TMP/out"'
pull
assert 'up to date with the release: exit 0, says so' '(( rc == 0 )) && grep -q "up to date" "$TMP/out" && at HEAD~1'
git -C "$C" fetch -q origin && git -C "$C" merge -q --ff-only origin/master
pull
assert 'ahead of the release, even with every commit on the hub: refused, HEAD kept' '(( rc == 1 )) && grep -q "REFUSED: 1 commit(s) checked out that are not released" "$TMP/out" && at HEAD'
release; pull
assert 'once released: up to date' '(( rc == 0 )) && grep -q "up to date" "$TMP/out"'
fresh; commit "$C" mine local.md; mine=$(git -C "$C" rev-parse HEAD); pull
assert 'a local commit, release moved on (diverged): refused, kept' '(( rc == 1 )) && grep -q "REFUSED: 1 commit(s) checked out that are not released" "$TMP/out" && [[ "$(git -C "$C" rev-parse HEAD)" == "$mine" ]]'
fresh; pull; commit "$C" mine local.md; mine=$(git -C "$C" rev-parse HEAD); pull
assert 'a local commit (ahead): refused, kept' '(( rc == 1 )) && grep -q "REFUSED: 1 commit(s) checked out that are not released" "$TMP/out" && [[ "$(git -C "$C" rev-parse HEAD)" == "$mine" ]]'

# ---- GitHub as the release source
fresh; git -C "$C" remote add github "$GH_URL"; commit "$W" three rules.md; push; release
pullgh
assert 'github source: follows GitHub master even when the hub released more' '(( rc == 0 )) && at HEAD~1'
git --git-dir="$GH" fetch -q "$HUB" master:master; pullgh
assert 'github source: GitHub moves, the box follows' '(( rc == 0 )) && at HEAD'
git -C "$C" remote set-url github "$HUB"; pullgh
assert 'github source: remote not exactly the configured URL: refused' '(( rc == 1 )) && grep -q "REFUSED: remote github must be exactly" "$TMP/out"'

# ---- local state it must not touch
fresh; echo edit > "$C/rules.md"; pull
assert 'dirty tracked file: refused, edit kept' '(( rc == 1 )) && grep -q "REFUSED: tracked files changed: rules.md" "$TMP/out" && [[ "$(cat "$C/rules.md")" == edit ]]'
fresh; echo edit > "$C/rules.md"; git -C "$C" add rules.md; pull
assert 'staged change: refused' '(( rc == 1 )) && grep -q "REFUSED: tracked files changed" "$TMP/out"'
fresh; pull; echo edit > "$C/rules.md"; pull
assert 'up to date but dirty: refused, edit kept' '(( rc == 1 )) && grep -q "REFUSED: tracked files changed" "$TMP/out" && [[ "$(cat "$C/rules.md")" == edit ]]'
fresh; echo two > "$C/rules.md"; git -C "$C" add rules.md; pull
assert 'staged edit equal to the release, no interrupted-update record: refused' '(( rc == 1 )) && grep -q "REFUSED: tracked files changed" "$TMP/out" && ! at HEAD'
fresh; git -C "$C" checkout -qb side; pull
assert 'other branch: refused' '(( rc == 1 )) && grep -q "REFUSED: on side, want master" "$TMP/out"'
fresh; echo '*.local' >> "$C/.git/info/exclude"; echo mine > "$C/sso.local"; commit "$W" hub sso.local; push; release; pull
assert 'ignored local file the release would overwrite: refused, file kept' '(( rc == 1 )) && grep -q "REFUSED: merge failed" "$TMP/out" && [[ "$(cat "$C/sso.local")" == mine ]]'
fresh; mkdir -p "$C/.git/hooks"; printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$TMP" > "$C/.git/hooks/post-merge"; chmod +x "$C/.git/hooks/post-merge"; pull
assert 'configured hooks never run' '(( rc == 0 )) && at HEAD && [[ ! -e "$TMP/hook-ran" ]]'

# ---- reachability and busy
fresh; pull; commit "$W" three rules.md; push; release; route "$TMP/gone.git"; pull
assert 'hub unreachable: skipped, exit 0, nothing moved' '(( rc == 0 )) && grep -q "unreachable; skipped" "$TMP/out" && at HEAD~1'
touch -d '2 days ago' "$C/.git/configs-autopull.fetched"; pull
assert 'unreachable for a day: refused so it is seen' '(( rc == 1 )) && grep -q "REFUSED: no good fetch" "$TMP/out"'
fresh; touch "$TMP/switch-during-fetch"; pull; rm -f "$TMP/switch-during-fetch"
assert 'branch switched during the fetch: refused, nothing merged' '(( rc == 1 )) && grep -q "REFUSED: on side" "$TMP/out" && [[ "$(git -C "$C" rev-parse master)" != "$(git -C "$W" rev-parse HEAD)" ]]'
fresh; pull; commit "$C" mine local.md; pull; route "$TMP/gone.git"; pull
assert 'unreleased commit, then the source goes away: stays refused, never turns green' '(( rc == 1 )) && grep -q "REFUSED: release source unreachable, and HEAD is not in the last release" "$TMP/out"'
fresh; git --git-dir="$HUB" tag v-evil "$(git -C "$W" rev-parse HEAD)"; pull
assert 'the fetch brings in no tags' '(( rc == 0 )) && at HEAD && [[ -z "$(git -C "$C" tag -l v-evil)" ]]'
fresh; pull; rel0="$(git -C "$C" rev-parse refs/configs-autopull/released)"; head0="$(git -C "$C" rev-parse HEAD)"
commit "$W" evil rules.md; git -C "$W" push -q origin "HEAD:refs/heads/refs/released/master" "HEAD:refs/tags/refs/released/master"
git --git-dir="$HUB" update-ref -d refs/released/master; pull
assert 'released ref absent, a look-alike branch and tag planted: HEAD and the private ref unchanged' \
  '[[ -n "$rel0" && "$(git -C "$C" rev-parse HEAD)" == "$head0" && "$(git -C "$C" rev-parse refs/configs-autopull/released)" == "$rel0" ]] && ! grep -q evil "$C/rules.md"'
fresh; pull; git -C "$C" checkout -qb side; route "$TMP/gone.git"; pull
assert 'other branch with the hub unreachable: still refused' '(( rc == 1 )) && grep -q "REFUSED: on side" "$TMP/out"'
fresh; pull; echo edit > "$C/rules.md"; route "$TMP/gone.git"; pull
assert 'dirty with the hub unreachable: still refused' '(( rc == 1 )) && grep -q "REFUSED: tracked files changed" "$TMP/out"'
fresh; git -C "$C" remote add github "$GH_URL"; pullgh; echo "$TMP/gone.git" > "$TMP/ghpath"; pullgh
assert 'github source unreachable: skipped, exit 0' '(( rc == 0 )) && grep -q "unreachable; skipped" "$TMP/out"'
fresh; touch "$C/.git/index.lock"; pull
assert 'fresh index.lock: skipped, exit 0' '(( rc == 0 )) && grep -q "git busy" "$TMP/out"'
touch -d '1 hour ago' "$C/.git/index.lock"; pull
assert 'stale index.lock: refused' '(( rc == 1 )) && grep -q "REFUSED: stale" "$TMP/out"'

# ---- what it fetches from and where it writes
fresh; git -C "$C" config remote.origin.fetch +refs/heads/none:refs/remotes/origin/none; pull
assert 'narrowed fetch refspec: still fast-forwards to the release' '(( rc == 0 )) && at HEAD'
fresh; git -C "$C" branch side; side=$(git -C "$C" rev-parse side); git -C "$C" config remote.origin.fetch +refs/heads/master:refs/heads/side; pull
assert 'a fetch refspec aimed at a local branch: that branch untouched' '(( rc == 0 )) && at HEAD && [[ "$(git -C "$C" rev-parse side)" == "$side" ]]'
fresh; git -C "$C" remote set-url origin "$HUB"; pull
assert 'origin not the hub alias: refused' '(( rc == 1 )) && grep -q "REFUSED: remote origin must be exactly" "$TMP/out" && ! at HEAD'
fresh; git -C "$C" remote set-url origin "$TMP/other.git"; git -C "$C" config --add remote.origin.url git-hub:.configs.git; pull
assert 'a second origin URL: refused' '(( rc == 1 )) && grep -q "REFUSED: remote origin must be exactly" "$TMP/out" && ! at HEAD'
fresh; git -C "$C" config url."$HUB".insteadOf git-hub:; pull
assert 'an insteadOf rewrite of the hub alias: refused' '(( rc == 1 )) && grep -q "REFUSED: remote origin must be exactly" "$TMP/out" && ! at HEAD'
fresh; git -C "$C" config --add remote.origin.url ""; pull
assert 'an empty second origin URL: refused' '(( rc == 1 )) && grep -q "REFUSED: remote origin must be exactly" "$TMP/out" && ! at HEAD'
fresh; git -C "$C" remote set-url origin "https://u:s3cret@example.com/x.git"; pull
assert 'a wrong origin URL is never printed (it can hold a password)' '(( rc == 1 )) && ! grep -q s3cret "$TMP/out"'
fresh; mkdir "$C/sub"; "$RUN" "$C/sub" origin git-hub:.configs.git refs/released/master > "$TMP/out" 2>&1; rc=$?
assert 'a subdirectory, not the checkout root: refused' '(( rc == 1 )) && grep -q "not its root" "$TMP/out" && ! at HEAD'

# ---- the generated roster follows the checked-out Models table (the checkout's own rules-lint --write-roster)
RJ="$HOME/.config/agent-roster.json"
cat > "$TMP/fake-rules-lint" <<'PY'
import os, pathlib, sys
assert sys.argv[1:] == ['--write-roster']
if os.path.exists(os.environ['TMP'] + '/roster-fail'): print('rules-lint: failed to write roster', file=sys.stderr); sys.exit(1)
t = pathlib.Path.home() / '.config' / 'agent-roster.json'; want = open('rules.md').read()
if t.exists() and t.read_text() == want: sys.exit(0)
t.parent.mkdir(parents=True, exist_ok=True); t.write_text(want); print('Wrote ~/.config/agent-roster.json')
PY
with_lint() { mkdir -p "$W/bin"; cp "$TMP/fake-rules-lint" "$W/bin/rules-lint"; commit "$W" "$1" rules.md; push; release; rm -f "$RJ"; }
fresh; with_lint models; pull
assert 'a release that changes the Models table: pulled, roster rebuilt from it' '(( rc == 0 )) && at HEAD && [[ "$(cat "$RJ")" == models ]] && grep -q "rebuilt ~/.config/agent-roster.json" "$TMP/out"'
pull
assert 'up to date, roster current: nothing written, no line' '(( rc == 0 )) && grep -q "up to date" "$TMP/out" && ! grep -q rebuilt "$TMP/out"'
echo old > "$RJ"; pull
assert 'up to date, roster stale (a run killed after the merge): rebuilt' '(( rc == 0 )) && [[ "$(cat "$RJ")" == models ]] && grep -q rebuilt "$TMP/out"'
touch "$TMP/roster-fail"; commit "$W" models2 rules.md; push; release; pull
assert 'roster write fails: the pull stands, the unit fails and says why' '(( rc == 1 )) && at HEAD && grep -q "ROSTER NOT REBUILT: rules-lint: failed to write roster" "$TMP/out" && [[ "$(cat "$RJ")" == models ]]'
rm -f "$TMP/roster-fail"; pull
assert 'next run: roster rebuilt' '(( rc == 0 )) && [[ "$(cat "$RJ")" == models2 ]] && grep -q rebuilt "$TMP/out"'
echo old > "$RJ"; touch "$TMP/roster-fail"; route "$TMP/gone.git"; pull
assert 'source unreachable, roster write fails: still a failed unit' '(( rc == 1 )) && grep -q "ROSTER NOT REBUILT" "$TMP/out" && [[ "$(cat "$RJ")" == old ]]'
rm -f "$TMP/roster-fail"; pull
assert 'source unreachable, at the last verified release: roster rebuilt, skipped' '(( rc == 0 )) && [[ "$(cat "$RJ")" == models2 ]] && grep -q "unreachable; skipped" "$TMP/out"'
rm -f "$RJ"
fresh; with_lint models; pull; rm -f "$RJ"; git -C "$C" update-ref -d refs/configs-autopull/released
git -C "$C" tag refs/configs-autopull/released HEAD; route "$TMP/gone.git"; pull
assert 'private release ref gone, a same-named tag present, source unreachable: refused, no roster write' '(( rc == 1 )) && grep -q "REFUSED: release source unreachable, and HEAD is not in the last release" "$TMP/out" && [[ ! -e "$RJ" ]]'

# ---- kill -9 mid-unit: a git that does part of the merge, then SIGKILLs the
# whole run. The durable record lets the next run finish exactly that update.
mkdir -p "$TMP/kill1" "$TMP/kill2"; real_git=$(command -v git)
for k in 1 2; do
  if (( k == 1 )); then step="\"$real_git\" read-tree -m -u HEAD \"\$4\""   # files + index new, HEAD old
  else step="\"$real_git\" \"\$@\""; fi                                     # the whole merge, record not yet removed
  cat > "$TMP/kill$k/git" <<SH
#!/bin/bash
# argv: -c core.hooksPath=/dev/null -c submodule.recurse=false merge --ff-only --no-overwrite-ignore --quiet <target>
if [[ "\$5" == merge ]]; then set -- "\$5" "\$6" "\$7" "\${@: -1}"; $step; kill -9 -- -\$(ps -o pgid= -p \$\$ | tr -d ' '); fi
exec "$real_git" "\$@"
SH
  chmod +x "$TMP/kill$k/git"
done
killrun() { PATH="$TMP/kill$1:$PATH" setsid -w "$RUN" "$C" origin git-hub:.configs.git refs/released/master > "$TMP/out" 2>&1; rc=$?; }
fresh; killrun 1
assert 'kill -9 mid-merge: run died with files new, HEAD old, the record on disk' '(( rc == 137 )) && [[ "$(cat "$C/rules.md")" == two ]] && ! at HEAD && [[ -s "$C/.git/configs-autopull.pending" ]]'
pull
assert 'next run finishes exactly that update' '(( rc == 0 )) && grep -q "finished an interrupted update" "$TMP/out" && at HEAD && git -C "$C" diff --quiet HEAD && [[ ! -e "$C/.git/configs-autopull.pending" ]]'
fresh; with_lint models; killrun 1; pull
assert 'next run after an interrupted update: roster rebuilt' '(( rc == 0 )) && grep -q "finished an interrupted update" "$TMP/out" && [[ "$(cat "$RJ")" == models ]]'
rm -f "$RJ"
fresh; killrun 2
assert 'kill -9 after the merge, before the record is removed' '(( rc == 137 )) && at HEAD && [[ -s "$C/.git/configs-autopull.pending" ]]'
pull
assert 'next run clears the record and is up to date' '(( rc == 0 )) && grep -q "up to date" "$TMP/out" && [[ ! -e "$C/.git/configs-autopull.pending" ]]'
fresh; printf '%s %s\n' "$(git -C "$C" rev-parse HEAD)" "$(git -C "$W" rev-parse HEAD)" > "$C/.git/configs-autopull.pending"; pull
assert 'record but killed before the merge touched anything: record dropped, update done' '(( rc == 0 )) && at HEAD && [[ ! -e "$C/.git/configs-autopull.pending" ]] && grep -q -- "-> " "$TMP/out"'
fresh; old=$(git -C "$C" rev-parse HEAD); pull; printf '%s %s\n' "$old" "$(git -C "$W" rev-parse HEAD)" > "$C/.git/configs-autopull.pending"; echo one > "$C/rules.md"; pull
assert 'HEAD at the target but files stale (power cut): refused, record kept' '(( rc == 1 )) && grep -q "REFUSED: an interrupted update" "$TMP/out" && [[ -s "$C/.git/configs-autopull.pending" ]]'
fresh; killrun 1; echo mine >> "$C/rules.md"; pull
assert 'interrupted update plus a local edit: refused, edit kept, record kept' '(( rc == 1 )) && grep -q "REFUSED: an interrupted update" "$TMP/out" && grep -q mine "$C/rules.md" && [[ -s "$C/.git/configs-autopull.pending" ]]'

# ---- install wiring (fake HOME and systemctl)
U="$HOME/.config/systemd/user"
export GIT_HOME="$G"; fresh; conf
run07
assert 'off by default: names the flag, writes nothing' 'grep -q "configs-autopull: opt-in" "$TMP/out" && [[ ! -e "$U/configs-autopull.timer" ]]'
conf component_configs_autopull=yes; run07
assert 'check: reports drift, writes nothing' 'grep -q "WARN.*configs-autopull" "$TMP/out" && [[ ! -e "$U/configs-autopull.timer" ]] && ! grep -q "enable --now" "$CALLS"'
run07 install
assert 'install (hub source): script, units, timer enabled' '[[ -x "$HOME/.local/lib/setup-kit/configs-autopull" ]] && grep -qx "ExecStart=%h/.local/lib/setup-kit/configs-autopull $C origin git-hub:.configs.git refs/released/master" "$U/configs-autopull.service" && grep -qx OnUnitActiveSec=15min "$U/configs-autopull.timer" && grep -qx "Environment=PATH=/usr/bin:/bin" "$U/configs-autopull.service" && grep -q "enable --now configs-autopull.timer" "$CALLS"'
run07 install
assert 'second install changes nothing' '! grep -qE "daemon-reload|enable --now" "$CALLS"'
eval "$(sed -n 's|^ExecStart=%h|"$HOME"|p' "$U/configs-autopull.service")" > "$TMP/out" 2>&1
assert 'the installed script runs the unit command line' 'at HEAD'
conf component_configs_autopull=no; run07 install
assert 'flag off with the timer enabled: install disables and stops it' 'grep -q "disable --now configs-autopull.timer" "$CALLS"'
rm -f "$STATE"/enabled-configs-autopull.timer "$STATE"/active-configs-autopull.timer
conf component_configs_autopull=yes configs_autopull_source=github "configs_repo=$GH_URL"
bash "$KIT_DIR/components/configs-autopull.sh" install > "$TMP/out" 2>&1
assert 'runs alone (no phase 07), github source: unit follows GitHub master' 'grep -qx "ExecStart=%h/.local/lib/setup-kit/configs-autopull $C github $GH_URL refs/heads/master" "$U/configs-autopull.service" && grep -q "enable --now configs-autopull.timer" "$CALLS"'
finish

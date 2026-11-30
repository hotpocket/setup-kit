#!/bin/bash
# Calibration for component_configs_autopull (components/configs-autopull.md).
# A local bare repo is the hub, a clone is the VM's .configs. No network, no
# real systemd: phase 07 runs against the memory fixture's fake machine.
source "$(dirname "$0")/memory-fixture.sh"
RUN="$KIT_DIR/components/configs-autopull"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
G="$TMP/git"; HUB="$TMP/hub.git"; C="$G/.configs"; W="$TMP/writer"
commit() { echo "$2" > "$1/$3"; git -C "$1" add -A && git -C "$1" commit -qm "$2"; }
fresh() {   # hub one commit ahead of a clean clone; writer holds the hub's view
  rm -rf "$G" "$HUB" "$W"; mkdir -p "$G"
  git init -q --bare -b master "$HUB"
  git clone -q "$HUB" "$W" 2>/dev/null; commit "$W" one rules.md; git -C "$W" push -q origin master
  git clone -q "$HUB" "$C"; route "$HUB"
  commit "$W" two rules.md; git -C "$W" push -q origin master
}
route() {   # origin stays the hub alias; a stand-in ssh serves it from a local path
  git -C "$C" remote set-url origin git-hub:.configs.git; echo "$1" > "$TMP/hubpath"
}
cat > "$TMP/bin/ssh" <<'SH'
#!/bin/bash
# Stand-in for the git-hub alias: serve fetches from the path in $TMP/hubpath.
[[ "${*: -2:1}" == git-hub ]] || exit 255
exec git-upload-pack "$(cat "$TMP/hubpath")"
SH
chmod +x "$TMP/bin/ssh"; export TMP
pull() { "$RUN" "$C" > "$TMP/out" 2>&1; rc=$?; }
head_is() { [[ "$(git -C "$C" rev-parse HEAD)" == "$(git -C "$1" rev-parse HEAD)" ]]; }

fresh; commit "$C" mine local.md; mine=$(git -C "$C" rev-parse HEAD)   # hub moved on too: diverged
pull
assert 'diverged: refused, non-zero, HEAD kept' '(( rc == 1 )) && grep -q "REFUSED: diverged" "$TMP/out" && [[ "$(git -C "$C" rev-parse HEAD)" == "$mine" ]]'
pull; git -C "$C" reset -q --hard origin/master; commit "$C" mine local.md; mine=$(git -C "$C" rev-parse HEAD)
pull
assert 'ahead: refused, non-zero, local commit kept' '(( rc == 1 )) && grep -q "REFUSED: 1 local commit" "$TMP/out" && [[ "$(git -C "$C" rev-parse HEAD)" == "$mine" ]]'

fresh; echo edit > "$C/rules.md"; pull
assert 'dirty tracked file: refused, non-zero, edit kept' '(( rc == 1 )) && grep -q "REFUSED: tracked files changed: rules.md" "$TMP/out" && [[ "$(cat "$C/rules.md")" == edit ]]'
fresh; echo edit > "$C/rules.md"; git -C "$C" add rules.md; pull
assert 'staged change: refused, non-zero' '(( rc == 1 )) && grep -q "REFUSED: tracked files changed" "$TMP/out"'
fresh; git -C "$C" checkout -qb side; pull
assert 'other branch: refused' '(( rc == 1 )) && grep -q "REFUSED: on side, want master" "$TMP/out"'

fresh; pull
assert 'clean and behind: fast-forwarded to the hub head' '(( rc == 0 )) && head_is "$W" && [[ "$(cat "$C/rules.md")" == two ]] && grep -q -- "-> .* (1 commit" "$TMP/out"'
pull
assert 'up to date: exit 0, says so' '(( rc == 0 )) && grep -q "up to date" "$TMP/out"'

fresh; pull; git -C "$W" commit -qm three --allow-empty; git -C "$W" push -q origin master; route "$TMP/gone.git"; before=$(git -C "$C" rev-parse HEAD); pull
assert 'hub unreachable: skipped, exit 0, nothing moved' '(( rc == 0 )) && grep -q "hub unreachable; skipped" "$TMP/out" && [[ "$(git -C "$C" rev-parse HEAD)" == "$before" ]]'
touch -d '2 days ago' "$C/.git/configs-autopull.fetched"; pull
assert 'hub unreachable for a day: refused so it is seen' '(( rc == 1 )) && grep -q "REFUSED: no good fetch" "$TMP/out"'

fresh; touch "$C/.git/index.lock"; pull
assert 'fresh index.lock: skipped, exit 0' '(( rc == 0 )) && grep -q "git busy" "$TMP/out"'
touch -d '1 hour ago' "$C/.git/index.lock"; pull
assert 'stale index.lock: refused' '(( rc == 1 )) && grep -q "REFUSED: stale" "$TMP/out"'

fresh; pull; echo edit > "$C/rules.md"; pull
assert 'up to date but dirty: refused, edit kept' '(( rc == 1 )) && grep -q "REFUSED: tracked files changed" "$TMP/out" && [[ "$(cat "$C/rules.md")" == edit ]]'
fresh; echo '*.local' >> "$C/.git/info/exclude"; echo mine > "$C/sso.local"; commit "$W" hub sso.local; git -C "$W" push -q origin master; pull
assert 'ignored local file the hub would overwrite: refused, file kept' '(( rc == 1 )) && grep -q "REFUSED: merge failed" "$TMP/out" && [[ "$(cat "$C/sso.local")" == mine ]]'
fresh; git -C "$C" config remote.origin.fetch +refs/heads/none:refs/remotes/origin/none; pull
assert 'narrowed fetch refspec: still fast-forwards to the hub head' '(( rc == 0 )) && head_is "$W"'
fresh; git -C "$C" remote set-url origin "$HUB"; pull
assert 'origin not the hub alias: refused' '(( rc == 1 )) && grep -q "REFUSED: origin must be" "$TMP/out" && ! head_is "$W"'
fresh; git -C "$C" remote set-url origin "$TMP/other.git"; git -C "$C" config --add remote.origin.url git-hub:.configs.git; pull
assert 'a second origin URL: refused' '(( rc == 1 )) && grep -q "REFUSED: origin must be" "$TMP/out" && ! head_is "$W"'
fresh; git -C "$C" config url."$HUB".insteadOf git-hub:; pull
assert 'an insteadOf rewrite of the hub alias: refused' '(( rc == 1 )) && grep -q "REFUSED: origin must be" "$TMP/out" && ! head_is "$W"'
fresh; git -C "$C" config --add remote.origin.url ""; pull
assert 'an empty second origin URL: refused' '(( rc == 1 )) && grep -q "REFUSED: origin must be" "$TMP/out" && ! head_is "$W"'
fresh; git -C "$C" remote set-url origin "https://u:s3cret@example.com/x.git"; pull
assert 'a wrong origin URL is never printed (it can hold a password)' '(( rc == 1 )) && ! grep -q s3cret "$TMP/out"'
fresh; git -C "$C" branch side; side=$(git -C "$C" rev-parse side); git -C "$C" config remote.origin.fetch +refs/heads/master:refs/heads/side; pull
assert 'a fetch refspec aimed at a local branch: that branch untouched' '(( rc == 0 )) && head_is "$W" && [[ "$(git -C "$C" rev-parse side)" == "$side" ]]'
fresh; pull; git -C "$C" checkout -qb side; route "$TMP/gone.git"; pull
assert 'other branch with the hub unreachable: still refused' '(( rc == 1 )) && grep -q "REFUSED: on side" "$TMP/out"'
fresh; pull; echo edit > "$C/rules.md"; route "$TMP/gone.git"; pull
assert 'dirty with the hub unreachable: still refused' '(( rc == 1 )) && grep -q "REFUSED: tracked files changed" "$TMP/out"'
fresh; echo two > "$C/rules.md"; git -C "$C" add rules.md; pull
assert 'staged edit equal to the hub: refused, not taken for a half-done merge' '(( rc == 1 )) && grep -q "REFUSED: tracked files changed" "$TMP/out" && ! head_is "$W"'
fresh; mkdir "$C/sub"; "$RUN" "$C/sub" > "$TMP/out" 2>&1; rc=$?
assert 'a subdirectory, not the checkout root: refused' '(( rc == 1 )) && grep -q "not its root" "$TMP/out" && ! head_is "$W"'

# kill -9 inside the merge: a git that writes the new index and files, then
# SIGKILLs the run before HEAD moves. The next run refuses; nothing is lost.
fresh; mkdir -p "$TMP/killbin"; real_git=$(command -v git)
cat > "$TMP/killbin/git" <<SH
#!/bin/bash
if [[ "\$1" == merge ]]; then "$real_git" read-tree -m -u HEAD origin/master; kill -9 -- -\$(ps -o pgid= -p \$\$ | tr -d ' '); fi
exec "$real_git" "\$@"
SH
chmod +x "$TMP/killbin/git"
PATH="$TMP/killbin:$PATH" setsid -w "$RUN" "$C" > "$TMP/out" 2>&1; rc=$?
assert 'kill -9 mid-merge: run died, files new, HEAD old' '(( rc == 137 )) && [[ "$(cat "$C/rules.md")" == two ]] && ! head_is "$W"'
pull
assert 'next run after the kill refuses, visible; the hub still has the content' '(( rc == 1 )) && grep -q "REFUSED: tracked files changed" "$TMP/out" && ! head_is "$W" && [[ "$(cat "$C/rules.md")" == two ]]'
fresh; PATH="$TMP/killbin:$PATH" setsid -w "$RUN" "$C" >/dev/null 2>&1; echo mine >> "$C/rules.md"; pull
assert 'half-done merge plus a local edit: refused, edit kept' '(( rc == 1 )) && grep -q "REFUSED: tracked files changed" "$TMP/out" && grep -q mine "$C/rules.md"'

# Install wiring through phase 07 (fake HOME and systemctl).
export GIT_HOME="$G"; fresh; conf
run07
assert 'off by default: names the flag, writes nothing' 'grep -q "configs-autopull: opt-in" "$TMP/out" && [[ ! -e "$HOME/.config/systemd/user/configs-autopull.timer" ]]'
conf component_configs_autopull=yes; run07
assert 'check: reports drift, writes nothing' 'grep -q "WARN.*configs-autopull" "$TMP/out" && [[ ! -e "$HOME/.config/systemd/user/configs-autopull.timer" ]] && ! grep -q "enable --now" "$CALLS"'
run07 install
U="$HOME/.config/systemd/user"
assert 'install: script, units for this GIT_HOME, timer enabled' '[[ -x "$HOME/.local/lib/setup-kit/configs-autopull" ]] && grep -qx "ExecStart=%h/.local/lib/setup-kit/configs-autopull $C" "$U/configs-autopull.service" && grep -qx OnUnitActiveSec=15min "$U/configs-autopull.timer" && grep -q "enable --now configs-autopull.timer" "$CALLS"'
run07 install
assert 'second install changes nothing' '! grep -qE "daemon-reload|enable --now" "$CALLS"'
"$(grep -o '%h/[^ ]*' "$U/configs-autopull.service" | sed "s|%h|$HOME|")" "$C" > "$TMP/out" 2>&1
assert 'the installed script runs the unit command line' 'head_is "$W"'
finish

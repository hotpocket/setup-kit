# shellcheck shell=bash disable=SC2034
# Stale Git lock boot sweep: install, lock recovery, symlink safety, late-boot guard, verify.
SL="$TMP/stale"; mkdir -p "$SL/home" "$SL/bin" "$SL/hub" "$SL/system/proc"
export KIT_GIT_HUB_SYSTEM_ROOT="$SL/system" KIT_MEMORY_ROOT="$SL/system"
export INVOCATION_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export ROOT="$SL/hub" HH="$SL/home" BIN="$SL/bin" SL
printf 'MemTotal: 33554432 kB\n' > "$KIT_MEMORY_ROOT/proc/meminfo"
cp "$TMP/bin/sudo" "$TMP/bin/loginctl" "$TMP/bin/ssh" "$BIN/"
cat > "$BIN/systemctl" <<'S'
#!/bin/bash
echo "$*" >> "$SL/systemctl.calls"
case "$*" in
  'show basic.target -p InactiveExitTimestampMonotonic --value')
    [[ ! -f "$SL/no-basic-state" ]] || exit 1
    [[ -f "$SL/basic-started" ]] && echo 12345 || echo 0;;
  'show systemd-user-sessions.service -p InactiveExitTimestampMonotonic --value')
    [[ ! -f "$SL/no-barrier-state" ]] || exit 1
    [[ -f "$SL/login-started" ]] && echo 12345 || echo 0;;
  'is-enabled -q git-hub-stale-locks.service') [[ -f "$SL/enabled" ]];;
  'enable git-hub-stale-locks.service')
    touch "$SL/enabled"
    ud="$KIT_GIT_HUB_SYSTEM_ROOT/etc/systemd/system"
    for target in $(sed -n 's/^WantedBy=//p' "$ud/git-hub-stale-locks.service"); do
      mkdir -p "$ud/$target.wants"
      ln -sfn ../git-hub-stale-locks.service "$ud/$target.wants/git-hub-stale-locks.service"
    done;;
  *git-hub-stale-locks*) exit 98;;
esac
S
chmod +x "$BIN/"*
export PATH="$BIN:/usr/bin:/bin"
CONF="$SL/host.conf"
slconf() {
  printf '%s\n' configs=no configs_role=agent component_oom_zram=no component_resource_guards=no tmp_on_disk=no \
    component_docker_rootless=no component_aws_cli=no component_uutils_ls=no component_clipboard=no \
    "git_hub_root=$ROOT" "git_hub_user=$ME" 'git_hub_repos=acme/books' "$@" > "$CONF"
}
slphase() {
  env PATH="$BIN:/usr/bin:/bin" HOME="$HH" HOST_CONF="$CONF" KIT_LOG_DIR="$SL/logs" KIT_QUIET=0 \
    bash "$KIT_DIR/profiles/workstation/07-components.sh" "$1" > "$TMP/out" 2>&1
}
slverify() {
  env PATH="$BIN:/usr/bin:/bin" HOME="$HH" KIT_HOST_CONF="$CONF" KIT_VERBOSE=1 \
    bash "$SL/verify-kit/verify.sh" > "$TMP/out" 2>&1
}
UNIT="$KIT_GIT_HUB_SYSTEM_ROOT/etc/systemd/system/git-hub-stale-locks.service"
SWEEP="$KIT_GIT_HUB_SYSTEM_ROOT/usr/local/libexec/git-hub-stale-locks"
slsweep() {
  SWEEP_RC=0
  env PATH="$BIN:/usr/bin:/bin" "$SWEEP" "$ROOT" > "$TMP/out" 2>&1 || SWEEP_RC=$?
}

slconf component_git_hub=no; slphase install
assert 'SL1. non-hub install writes no boot sweep or unit' '[[ ! -e "$UNIT" && ! -e "$SWEEP" ]]'
slconf component_git_hub=yes; slphase check
assert 'SL2. hub check reports missing boot sweep, creates nothing' \
  'grep -q "WARN.*git-hub-stale-locks.*missing" "$TMP/out" && [[ ! -e "$UNIT" && ! -e "$SWEEP" ]]'
slphase install
assert 'SL3. hub installs executable and enabled system oneshot without starting it' \
  '[[ -x "$SWEEP" && -f "$UNIT" && -f "$SL/enabled" ]] && ! grep -Eq "(start|restart|--now).*git-hub-stale-locks" "$SL/systemctl.calls"'
assert 'SL4. boot unit precedes basic.target, SSH and user-session barrier with SuccessExitStatus=75' \
  'grep -qx "DefaultDependencies=no" "$UNIT" && grep -qx "After=local-fs.target" "$UNIT" && grep -qx "Before=basic.target ssh.service ssh.socket systemd-user-sessions.service" "$UNIT" && grep -qx "WantedBy=basic.target ssh.service ssh.socket systemd-user-sessions.service" "$UNIT" && grep -qx "SuccessExitStatus=75" "$UNIT" && grep -Fqx "ExecStart=/usr/local/libexec/git-hub-stale-locks \"$ROOT\"" "$UNIT"'
: > "$SL/systemctl.calls"; slphase install
assert 'SL5. identical install does not reload system manager' '! grep -qx daemon-reload "$SL/systemctl.calls"'
BASIC_WANT="$KIT_GIT_HUB_SYSTEM_ROOT/etc/systemd/system/basic.target.wants/git-hub-stale-locks.service"
rm -f "$BASIC_WANT"; slphase check
assert 'SL6. check detects missing basic.target pull-in without enabling' \
  'grep -q "WARN.*git-hub-stale-locks.*basic.target" "$TMP/out" && [[ ! -e "$BASIC_WANT" ]]'
slphase install
assert 'SL7. install repairs missing basic.target pull-in' '[[ "$(readlink -f "$BASIC_WANT")" == "$UNIT" ]]'

W="$SL/work"; git init -q -b main "$W"; git -C "$W" commit -q --allow-empty -m initial
git -C "$W" push -q "$ROOT/books.git" main > "$TMP/out" 2>&1
git -C "$W" commit -q --allow-empty -m next
printf 'left by killed git\n' > "$ROOT/books.git/refs/heads/main.lock"
if git -C "$W" push "$ROOT/books.git" main > "$TMP/out" 2>&1; then PUSH_REFUSED=0; else PUSH_REFUSED=1; fi
assert 'SL8. stale ref lock refuses a real push' '(( PUSH_REFUSED ))'
slsweep
assert 'SL9. sweep removes stale ref lock and logs removal' \
  '(( SWEEP_RC == 0 )) && [[ ! -e "$ROOT/books.git/refs/heads/main.lock" ]] && grep -Fq "$ROOT/books.git/refs/heads/main.lock" "$TMP/out"'
git -C "$W" push -q "$ROOT/books.git" main > "$TMP/out" 2>&1; PUSH_RC=$?
assert 'SL10. real push succeeds after sweep' \
  '(( PUSH_RC == 0 )) && [[ "$(git --git-dir="$ROOT/books.git" rev-parse main)" == "$(git -C "$W" rev-parse HEAD)" ]]'

mkdir -p "$SL/outside" "$ROOT/books.git/hooks" "$ROOT/books.git/refs/tags" \
  "$ROOT/books.git/objects/info/commit-graphs" "$ROOT/books.git/objects/pack/multi-pack-index.d" \
  "$ROOT/not-bare.git"
printf preserve > "$SL/outside/main.lock"; cp "$SL/outside/main.lock" "$SL/outside/HEAD.lock"
ln -s "$SL/outside/main.lock" "$ROOT/books.git/refs/heads/link.lock"
ln -s "$SL/outside" "$ROOT/books.git/refs/escape"
ln -s "$SL/outside" "$ROOT/escape.git"
printf preserve > "$ROOT/books.git/hooks/tool.lock"
printf preserve > "$ROOT/books.git/custom.lock"
printf preserve > "$ROOT/not-bare.git/HEAD.lock"
LOCKS=(HEAD.lock packed-refs.lock config.lock shallow.lock index.lock refs/heads/next.lock refs/tags/tag.lock \
  objects/info/packs.lock objects/info/commit-graph.lock objects/info/commit-graphs/commit-graph-chain.lock \
  objects/pack/multi-pack-index.lock objects/pack/multi-pack-index.d/multi-pack-index-chain.lock)
for lock in "${LOCKS[@]}"; do printf stale > "$ROOT/books.git/$lock"; done
slsweep
LEFT=0; for lock in "${LOCKS[@]}"; do [[ ! -e "$ROOT/books.git/$lock" ]] || ((LEFT++)); done
assert 'SL11. every supported Git lock recovered; symlinks, hooks, custom locks and non-bare repos survive' \
  '(( SWEEP_RC == 0 && LEFT == 0 )) && [[ -L "$ROOT/books.git/refs/heads/link.lock" && -L "$ROOT/books.git/refs/escape" && -L "$ROOT/escape.git" && "$(cat "$SL/outside/main.lock")" == preserve && "$(cat "$ROOT/books.git/hooks/tool.lock")" == preserve && "$(cat "$ROOT/books.git/custom.lock")" == preserve && "$(cat "$ROOT/not-bare.git/HEAD.lock")" == preserve ]]'
slsweep
assert 'SL12. clean sweep logs no stale Git locks' '(( SWEEP_RC == 0 )) && grep -qx "no stale Git locks" "$TMP/out"'

# Late-boot and safety guards: never remove locks after boot or on bad state/root.
printf preserve > "$ROOT/books.git/refs/heads/main.lock"
touch "$SL/basic-started"; slsweep; rm "$SL/basic-started"
assert 'SL13. basic.target already started skips with exit 75 and preserves lock' \
  '(( SWEEP_RC == 75 )) && [[ "$(cat "$ROOT/books.git/refs/heads/main.lock")" == preserve ]] && grep -q "basic target already started" "$TMP/out"'
touch "$SL/login-started"; slsweep; rm "$SL/login-started"
assert 'SL14. login barrier already started skips with exit 75 and preserves lock' \
  '(( SWEEP_RC == 75 )) && [[ "$(cat "$ROOT/books.git/refs/heads/main.lock")" == preserve ]] && grep -q "login barrier already started" "$TMP/out"'
touch "$SL/no-barrier-state"; slsweep; rm "$SL/no-barrier-state"
assert 'SL15. unavailable boot state fails closed and preserves lock' \
  '(( SWEEP_RC == 1 )) && [[ "$(cat "$ROOT/books.git/refs/heads/main.lock")" == preserve ]]'
INVOCATION_ID= slsweep
assert 'SL16. direct run without INVOCATION_ID refuses and preserves lock' \
  '(( SWEEP_RC == 1 )) && [[ "$(cat "$ROOT/books.git/refs/heads/main.lock")" == preserve ]]'
ln -s "$ROOT" "$SL/root-link"
env PATH="$BIN:/usr/bin:/bin" "$SWEEP" "$SL/root-link" > "$TMP/out" 2>&1; LINK_RC=$?
env PATH="$BIN:/usr/bin:/bin" "$SWEEP" "$SL/missing-root" > "$TMP/out" 2>&1; MISS_RC=$?
assert 'SL17. symlinked or missing hub root fails closed without touching locks' \
  '(( LINK_RC == 1 && MISS_RC == 1 )) && [[ "$(cat "$ROOT/books.git/refs/heads/main.lock")" == preserve ]]'

mkdir -p "$SL/outside-parent/nested"
git init -q --bare "$SL/outside-parent/nested/books.git"
printf preserve > "$SL/outside-parent/nested/books.git/HEAD.lock"
ln -s "$SL/outside-parent" "$SL/ancestor-link"
env PATH="$BIN:/usr/bin:/bin" "$SWEEP" "$SL/ancestor-link/nested" > "$TMP/out" 2>&1; ANC_RC=$?
env PATH="$BIN:/usr/bin:/bin" "$SWEEP" "$SL/outside-parent/nested/../nested" > "$TMP/out" 2>&1; DOTDOT_RC=$?
assert 'SL17b. symlinked ancestor or dotdot segment in git_hub_root is refused and preserves outside HEAD.lock' \
  '(( ANC_RC == 1 && DOTDOT_RC == 1 )) && [[ "$(cat "$SL/outside-parent/nested/books.git/HEAD.lock")" == preserve ]]'

mkdir -p "$SL/verify-kit"
cp "$KIT_DIR/verify.sh" "$SL/verify-kit/"
ln -s "$KIT_DIR/manifests" "$SL/verify-kit/manifests"
slverify
assert 'SL18. independent verify accepts installed enabled boot sweep' 'grep -q "PASS.*git-hub stale-lock sweep" "$TMP/out"'
rm -f "$BASIC_WANT"; slverify
assert 'SL19. independent verify rejects missing basic.target pull-in' 'grep -q "FAIL.*git-hub stale-lock sweep.*basic.target" "$TMP/out"'
slconf component_git_hub=no; slverify
assert 'SL20. independent verify has no boot-sweep requirement on non-hub' '! grep -q "git-hub stale-lock sweep" "$TMP/out"'

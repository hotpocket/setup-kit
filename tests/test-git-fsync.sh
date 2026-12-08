#!/bin/bash
# System Git fsync enforcement (00-identity.sh + verify.sh) for user and bare hub repos.
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
K="$TMP/kit"; BIN="$TMP/bin"; mkdir -p "$K" "$BIN"
cp -a "$KIT_DIR"/{lib.sh,profiles,components,manifests,verify.sh} "$K/"
export HOME="$TMP/home" USER=fixture PATH="$BIN:/usr/bin:/bin"
export HOST_CONF="$TMP/host.conf" KIT_HOST_CONF="$TMP/host.conf"
export KIT_LOG_DIR="$TMP/logs" KIT_VERBOSE=1 CALLS="$TMP/calls"
export GIT_CONFIG_SYSTEM="$TMP/gitconfig" GIT_CONFIG_GLOBAL="$TMP/global"
unset GIT_CONFIG_NOSYSTEM GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS KIT_RUN_LOG
export KIT_GIT_HUB_SYSTEM_ROOT="$TMP/hub-system"
mkdir -p "$KIT_GIT_HUB_SYSTEM_ROOT/etc/systemd/system/basic.target.wants" "$KIT_GIT_HUB_SYSTEM_ROOT/usr/local/libexec"
: > "$KIT_GIT_HUB_SYSTEM_ROOT/etc/systemd/system/git-hub-stale-locks.service"
install -m 0755 /dev/null "$KIT_GIT_HUB_SYSTEM_ROOT/usr/local/libexec/git-hub-stale-locks"
ln -s ../git-hub-stale-locks.service "$KIT_GIT_HUB_SYSTEM_ROOT/etc/systemd/system/basic.target.wants/git-hub-stale-locks.service"

cat > "$BIN/sudo" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$CALLS"
if [[ "$*" == '-n -H -u fixture-writer -- env -i '* ]]; then
  [[ ! -e "${CALLS%/*}/writer-denied" ]] || exit 1
  shift 5
  exec "$@"
fi
[[ "$1" == git && "$2" == config && "$3" == --system ]] || exit 99
[[ "${FSYNC_WRITE_FAIL:-0}" == 0 ]] || exit 1
exec "$@"
SH
printf '#!/bin/bash\nexport GIT_CONFIG_SYSTEM=%q\nexec /usr/bin/git "$@"\n' "$GIT_CONFIG_SYSTEM" > "$BIN/git"
printf '#!/bin/bash\nif [[ "$1" == passwd && "$2" == fixture-writer && -f %q ]]; then printf "fixture-writer:x:%%s:1000::%%s:/usr/bin/git-shell\\n" "$(cat %q)" %q; else exit 2; fi\n' \
  "$TMP/writer.uid" "$TMP/writer.uid" "$TMP/writer-home" > "$BIN/getent"
printf '#!/bin/bash\nif [[ "$*" == -u && "$HOME" == %q ]]; then cat %q; else exec /usr/bin/id "$@"; fi\n' \
  "$TMP/writer-home" "$TMP/writer.uid" > "$BIN/id"
printf '#!/bin/bash\n[[ "$*" == "show -p Timezone --value" ]] && echo America/Los_Angeles\n' > "$BIN/timedatectl"
printf '#!/bin/bash\n[[ "$*" == -a ]] && echo en_US.utf8\n' > "$BIN/locale"
printf '#!/bin/bash\necho none\n' > "$BIN/systemd-detect-virt"
printf '#!/bin/bash\necho fixture-host\n' > "$BIN/hostname"
for tool in lspci systemctl journalctl coredumpctl dpkg gh; do printf '#!/bin/bash\nexit 0\n' > "$BIN/$tool"; done
chmod +x "$BIN"/*

reset() {
  chmod 700 "$TMP/writer-home" 2>/dev/null || true
  rm -rf "$GIT_CONFIG_SYSTEM" "$GIT_CONFIG_SYSTEM.lock" "$HOME" "$TMP/hub" "$TMP/writer-home" "$TMP/writer.uid" "$TMP/writer-denied"
  mkdir -p "$HOME"
  printf '%s\n' profile=workstation headless=yes configs=no cond_nvidia=no group_dev_cloud=no \
    lang_python=no lang_node=no lang_flutter=no component_oom_zram=no \
    component_resource_guards=no component_clipboard=no tmp_on_disk=no > "$HOST_CONF"
  printf '[core]\n\tfsync = committed\n\tfsyncMethod = fsync\n' > "$GIT_CONFIG_GLOBAL"
  : > "$CALLS"; : > "$TMP/out"; PROFILE=workstation; export FSYNC_WRITE_FAIL=0
}
seed() { printf '[core]\n\tfsync = committed\n\tfsyncMethod = fsync\n' > "$GIT_CONFIG_SYSTEM"; }
hub() {
  seed; mkdir -p "$TMP/hub" "$TMP/writer-home"
  git init -q --bare "$TMP/hub/source.git"
  /usr/bin/id -u > "$TMP/writer.uid"
  printf '\ncomponent_git_hub=yes\ngit_hub_user=fixture-writer\ngit_hub_root="%s"\ngit_hub_repos="acme/source"\n' "$TMP/hub" >> "$HOST_CONF"
}
# shellcheck disable=SC2034
phase() { bash "$K/profiles/$PROFILE/00-identity.sh" "${1:-install}" > "$TMP/out" 2>&1; RC=$?; }
# shellcheck disable=SC2034
verify() { bash "$K/verify.sh" > "$TMP/out" 2>&1; RC=$?; }
get() { git config --system --get "$1"; }
contains() { grep -Fq -- "$1" "$TMP/out"; }
pass=0; fail=0
assert() {
  if eval "$2"; then ((pass++)); echo "  ok   $1"
  else ((fail++)); echo "  FAIL $1"; cat "$TMP/out"; fi
}

reset; phase
assert 'fresh install sets system core.fsync=committed and core.fsyncMethod=fsync' \
  '(( RC == 0 )) && [[ "$(get core.fsync)" == committed && "$(get core.fsyncMethod)" == fsync ]]'

reset; printf '[receive]\n\tdenyNonFastForwards = true\n[core]\n\tfsync = none\n' > "$GIT_CONFIG_SYSTEM"; phase
assert 'install reconciles wrong core.fsync while preserving unrelated system keys' \
  '(( RC == 0 )) && [[ "$(get core.fsync)" == committed && "$(get receive.denyNonFastForwards)" == true ]]'

reset; seed; phase
assert 'already correct install writes nothing and reports unchanged' \
  '(( RC == 0 )) && [[ ! -s "$CALLS" ]] && contains "system settings already correct; nothing to change"'

reset; seed; git config --system core.fsync none; phase check
assert 'check reports system drift without writing' \
  '(( RC == 0 )) && [[ ! -s "$CALLS" && "$(get core.fsync)" == none ]] && contains "[WARN]  git fsync: system core.fsync missing or different"'

reset; PROFILE=worker; printf '\nprofile=worker\n' >> "$HOST_CONF"; phase
assert 'worker profile sets both system keys through shared phase' \
  '(( RC == 0 )) && [[ "$(get core.fsync)" == committed && "$(get core.fsyncMethod)" == fsync ]]'

reset; FSYNC_WRITE_FAIL=1; phase
assert 'failed sudo write fails phase and names repair' \
  '(( RC != 0 )) && contains "[FAIL]  git fsync: cannot set system core.fsync"'

reset; seed; verify
assert 'verify passes on correct system policy' \
  '(( RC == 0 )) && contains "PASS  git fsync: system core.fsync=committed" && contains "PASS  git fsync: system core.fsyncMethod=fsync"'

reset; seed; git config --system core.fsync none; verify
assert 'verify fails when system core.fsync is wrong despite valid user config' \
  '(( RC != 0 )) && contains "FAIL  git fsync: system core.fsync must be committed"'

reset; seed; git config --global core.fsync none; verify
assert 'verify fails on user global core.fsync=none override and names origin' \
  '(( RC != 0 )) && contains "FAIL  git fsync: invoking user core.fsync" && contains "file:$GIT_CONFIG_GLOBAL"'

reset; seed; git config --global core.fsyncMethod writeout-only; phase check
assert 'doctor fails on user global core.fsyncMethod override while still running identity' \
  '(( RC != 0 )) && contains "[FAIL]  git fsync: invoking user core.fsyncMethod" && contains "timezone America/Los_Angeles"'

reset; seed; git config --global core.fsync all; verify
assert 'verify accepts core.fsync=all override' '(( RC == 0 )) && contains "PASS  git fsync: invoking user core.fsync=all"'

reset; hub; verify
assert 'managed bare hub repo inherits system policy and passes' \
  '(( RC == 0 )) && contains "PASS  git fsync: hub source.git core.fsync=committed"'

git --git-dir="$TMP/hub/source.git" config core.fsync none; verify
assert 'managed bare hub repo local core.fsync=none override fails with repo origin' \
  '(( RC != 0 )) && contains "FAIL  git fsync: hub source.git core.fsync" && contains "file:$TMP/hub/source.git/config"'

reset; hub; printf '[core]\n\tfsync = "committed\\nnone"\n' >> "$TMP/hub/source.git/config"; verify
assert 'quoted multiline core.fsync is never truncated to a pass' \
  '(( RC != 0 )) && contains "FAIL  git fsync: hub source.git core.fsync"'

reset; hub; printf '[core]\nfsync=none\n' > "$TMP/writer-home/.gitconfig"; verify
assert 'hub writer .gitconfig core.fsync=none fails verify with writer origin' \
  '(( RC != 0 )) && contains "FAIL  git fsync: hub source.git core.fsync" && contains "file:$TMP/writer-home/.gitconfig"'
phase check
assert 'hub writer .gitconfig core.fsync=none fails doctor with writer origin' \
  '(( RC != 0 )) && contains "[FAIL]  git fsync: hub source.git core.fsync" && contains "file:$TMP/writer-home/.gitconfig"'

reset; hub; mkdir -p "$TMP/writer-home/.config/git"; printf '[core]\nfsync=none\n' > "$TMP/writer-home/.config/git/config"; verify
assert 'hub writer XDG config core.fsync=none fails verify with XDG origin' \
  '(( RC != 0 )) && contains "FAIL  git fsync: hub source.git core.fsync" && contains "file:$TMP/writer-home/.config/git/config"'

reset; hub; chmod 000 "$TMP/writer-home"; verify; chmod 700 "$TMP/writer-home"
assert 'unreadable hub writer home fails closed as not checked' \
  '(( RC != 0 )) && contains "not checked: hub source.git" && ! contains "PASS  git fsync: hub source.git core.fsync"'

reset; hub; echo "$(( $(/usr/bin/id -u) + 1 ))" > "$TMP/writer.uid"; verify
assert 'noninteractive sudo probe checks another hub writer identity and passes' \
  '(( RC == 0 )) && contains "PASS  git fsync: hub source.git core.fsync=committed" && grep -q -- "-n -H -u fixture-writer -- env -i" "$CALLS"'

touch "$TMP/writer-denied"; verify
assert 'denied noninteractive sudo probe fails closed as not checked' \
  '(( RC != 0 )) && contains "not checked: hub source.git" && ! contains "PASS  git fsync: hub source.git core.fsync"'

echo "git-fsync: $pass passed, $fail failed"
(( fail == 0 ))

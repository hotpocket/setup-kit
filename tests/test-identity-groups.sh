#!/bin/bash
# Phase 00's group loop never adds the user to group docker (root for any process of the user; Fable ruling 14,
# 2026-12-05): rootless Docker (component_docker_rootless, the default) needs no group, and the explicit rootful mode
# adds it itself in 07-components. The other device groups still get added.
KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
H="$TMP/home"; BIN="$TMP/bin"; mkdir -p "$H" "$BIN"
export HOME="$H" HOST_CONF="$TMP/host.conf" PATH="$BIN:/usr/bin:/bin" USER=agents
export KIT_LOG_DIR="$TMP/logs" XDG_CONFIG_HOME="$H/.config" GIT_CONFIG_GLOBAL="$H/.gitconfig"
export GIT_CONFIG_SYSTEM="$TMP/system.gitconfig"
printf '[core]\n  fsync = committed\n  fsyncMethod = fsync\n' > "$GIT_CONFIG_SYSTEM"
unset KIT_RUN_LOG GIT_CONFIG_NOSYSTEM
for c in timedatectl systemd-detect-virt dpkg locale-gen update-locale; do
  printf '#!/bin/bash\ncase "$*" in "show -p Timezone --value") echo America/Los_Angeles ;; esac\nexit 0\n' > "$BIN/$c"; chmod +x "$BIN/$c"
done
printf '#!/bin/bash\n[[ "$1" == -a ]] && echo en_US.utf8\nexit 0\n' > "$BIN/locale"; chmod +x "$BIN/locale"
printf '#!/bin/bash\necho "$*" >> "%s/sudo.calls"\nexit 0\n' "$TMP" > "$BIN/sudo"; chmod +x "$BIN/sudo"
# Every group exists; the user is in none of them.
printf '#!/bin/bash\n[[ "$1" == group ]] && { echo "$2:x:999:"; exit 0; }\nexit 2\n' > "$BIN/getent"; chmod +x "$BIN/getent"
printf '#!/bin/bash\n[[ "$1" == -nG ]] && { echo agents; exit 0; }\nexec /usr/bin/id "$@"\n' > "$BIN/id"; chmod +x "$BIN/id"
printf 'timezone=America/Los_Angeles\n' > "$HOST_CONF"
pass=0; fail=0
assert() { if eval "$2"; then ((pass++)); echo "  ok   $1"; else ((fail++)); echo "  FAIL $1"; sed 's/^/       | /' "$TMP/out" | tail -8; fi; }
bash "$KIT_DIR/profiles/workstation/00-identity.sh" install > "$TMP/out" 2>&1
touch "$TMP/sudo.calls"
assert 'install never adds the user to group docker' '! grep -qE "usermod -aG docker( |$)" "$TMP/sudo.calls"'
assert 'install still adds kvm, libvirt and dialout' 'grep -q "usermod -aG kvm" "$TMP/sudo.calls" && grep -q "usermod -aG libvirt" "$TMP/sudo.calls" && grep -q "usermod -aG dialout" "$TMP/sudo.calls"'
echo "identity-groups: $pass passed, $fail failed"
(( fail == 0 ))

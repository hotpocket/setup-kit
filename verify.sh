#!/usr/bin/env bash
# INDEPENDENT verification — checks the system against the manifests using
# only traditional tools. Deliberately does NOT source lib.sh or reuse the
# installer's logic: a bug shared between installer and verifier would lie
# twice. Read-only except for one benign refresh: with sudo it runs `apt-get
# update` to test source health (refreshes /var/lib/apt/lists, installs
# nothing). Exit 0 = system matches manifests.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
CONF="${KIT_HOST_CONF:-hosts/$(hostname).conf}"   # override for tests
PASS=0; FAILN=0
# Quiet by default (mirrors bootstrap): FAILs and the summary print; per-line
# PASS detail goes to logs/verify-last.log. -v (or KIT_VERBOSE=1) restores
# per-line PASS output. Deliberately self-contained — no lib.sh (see above).
VERBOSE="${KIT_VERBOSE:-0}"; SETTLE=0; prev=""
for a in "$@"; do
  [[ "$a" == -v ]] && VERBOSE=1
  [[ "$a" == --settle ]] && SETTLE=30
  [[ "$prev" == --settle && "$a" =~ ^[0-9]+$ ]] && SETTLE="$a"
  prev="$a"
done
VLOG="logs/verify-last.log"
mkdir -p logs; : > "$VLOG"
# Quiet mode is a pytest-style stream — '.' per pass, 'x' per fail — with the
# FAIL detail replayed as a report before the summary. fnote() attaches
# indented context lines to the preceding failv.
declare -a FAILS=()
pass() {
  printf 'PASS  %s\n' "$*" >> "$VLOG"
  if (( VERBOSE )); then printf 'PASS  %s\n' "$*"; else printf '.'; fi
  PASS=$((PASS+1))
}
failv() {
  printf 'FAIL  %s\n' "$*" >> "$VLOG"
  if (( VERBOSE )); then printf 'FAIL  %s\n' "$*"; else printf 'x'; FAILS+=("FAIL  $*"); fi
  FAILN=$((FAILN+1))
}
fnote() {
  printf '%s\n' "$*" >> "$VLOG"
  if (( VERBOSE )); then printf '%s\n' "$*"; else FAILS+=("$*"); fi
}

# -- tiny, independent conf reader ------------------------------------------
# trim edges only — list values (skip_pkgs) are space-separated inside
cv() { sed -n "s/^$1=\([^#]*\).*/\1/p" "$CONF" 2>/dev/null | tail -1 | sed 's/^ *//;s/ *$//'; }
gon() { [[ "$(cv "group_${1//-/_}")" == yes ]]; }
# headless=yes (profiles/worker): no snaps/flatpaks/debs phases ran, no
# session exists — those checks would grade a desktop the host never wanted.
HEADLESS=0; [[ "$(cv headless)" == yes ]] && HEADLESS=1
CONFIGS_ROLE="$(cv configs_role | sed 's/^"\(.*\)"$/\1/; s/^'"'"'\(.*\)'"'"'$/\1/')"; CONFIGS_ROLE="${CONFIGS_ROLE:-full}"
[[ "$CONFIGS_ROLE" == agent ]] && HEADLESS=1
# configs=no (a box without the owner's .configs): dictation/ocr/tts default
# off, as in 07 — each serves a .configs tool. dflt KEY prints the value with
# that default applied.
CFG_DEF=yes; [[ "$(cv configs)" == no ]] && CFG_DEF=no
dflt() { local v; v="$(cv "$1")"; echo "${v:-$CFG_DEF}"; }
# Class: every verifier setting resolved differently from its installer.
# Keep this reader independent, matching conf_get: last line, comment/trailing-
# space removal, outer quotes, then empty fallback.
conf_value() {
  local value
  value="$(sed -n "s/^$1=//p" "$CONF" 2>/dev/null | tail -1 \
    | sed 's/[[:space:]]*#.*//; s/[[:space:]]*$//; s/^"\(.*\)"$/\1/; s/^'"'"'\(.*\)'"'"'$/\1/')"
  printf '%s\n' "${value:-$2}"
}
AWS_CLI_WANT="$(conf_value component_aws_cli "$(conf_value group_dev_cloud yes)")"

echo "=== independent verify: $(hostname) — $(date -Iseconds) ==="
[[ -f "$CONF" ]] || { echo "no $CONF — nothing to verify against"; exit 1; }

# System Git policy also protects bare hubs. User/repo values cannot satisfy
# this check, and verification deliberately does not share installer helpers.
for pair in core.fsync=committed core.fsyncMethod=fsync; do
  key="${pair%%=*}"; want="${pair#*=}"
  if [[ "$(git --git-dir=/dev/null config --system --includes --get "$key" 2>/dev/null)" == "$want" ]]; then
    pass "git fsync: system $key=$want"
  else
    failv "git fsync: system $key must be $want; rerun workstation or worker install"
  fi
done

# Evaluate coverage independently of the installer's Bash bitmask. Git adds
# positive components after subtracting negatives from the Linux default.
fsync_covers_committed() {
  printf '%s\n' "$1" | awk '
    { text = text (NR > 1 ? "\n" : "") $0 }
    END {
      basepack = 1
      while (length(text)) {
        sub(/^[, \t\r\n]+/, "", text)
        if (text == "none") { basepack = 0; break }
        comma = index(text, ",")
        if (comma) { token = substr(text, 1, comma - 1); text = substr(text, comma + 1) }
        else { token = text; text = "" }
        if (token == "") break
        negated = substr(token, 1, 1) == "-"
        if (negated) token = substr(token, 2)
        if (token !~ /^(loose-object|pack|reference|objects|committed|added|all|pack-metadata|commit-graph|index|derived-metadata|none)$/) { bad = 1; break }
        if (negated) {
          if (token ~ /^(pack|objects|committed|added|all)$/) offpack = 1
        } else {
          if (token ~ /^(loose-object|objects|committed|added|all)$/) loose = 1
          if (token ~ /^(pack|objects|committed|added|all)$/) pack = 1
          if (token ~ /^(reference|committed|added|all)$/) reference = 1
        }
      }
      if (bad || !loose || !reference || !(pack || (basepack && !offpack))) exit 1
    }'
}
verify_fsync_writer_query() {
  local repo="$1" key="$2" scope="$3"
  # A read-only noninteractive probe also supports git-shell writers.
  [[ "$FSYNC_WRITER_UID" =~ ^[0-9]+$ && "$FSYNC_WRITER_HOME" == /* ]] || return 77
  local -a command=(git --git-dir="$repo" config --null --includes --show-origin)
  [[ "$scope" != system ]] || command+=(--system)
  command+=(--get "$key")
  local -a probe=(env -i "HOME=$FSYNC_WRITER_HOME" "XDG_CONFIG_HOME=$FSYNC_WRITER_HOME/.config" "PATH=$PATH" /bin/sh -c '
    uid=$1; shift
    [ "$(id -u)" = "$uid" ] || exit 77
    [ -d "$HOME" ] && [ -r "$HOME" ] && [ -x "$HOME" ] || exit 77
    for path in "$HOME/.config" "$HOME/.config/git"; do
      [ ! -e "$path" ] || { [ -d "$path" ] && [ -r "$path" ] && [ -x "$path" ]; } || exit 77
    done
    for file in "$HOME/.gitconfig" "$HOME/.config/git/config"; do
      [ ! -e "$file" ] || [ -r "$file" ] || exit 77
    done
    exec "$@"
  ' verify-fsync "$FSYNC_WRITER_UID" "${command[@]}")
  if [[ "$FSYNC_WRITER_UID" != "$(id -u)" ]]; then
    probe=(sudo -n -H -u "$FSYNC_WRITER" -- "${probe[@]}")
  fi
  "${probe[@]}" 2>/dev/null
}
verify_fsync_effective() {
  local label="$1" repo="$2" scope="${3:-}" key value origin good want display="$1"
  [[ "$scope" != system ]] || display+=" system"
  local -a record
  for key in core.fsync core.fsyncMethod; do
    mapfile -d '' -t record < <(
      if [[ -n "$scope" ]]; then verify_fsync_writer_query "$repo" "$key" "$scope"
      else git --git-dir="$repo" config --null --includes --show-origin --get "$key" 2>/dev/null; fi
      printf '%s\0' "$?"
    )
    if [[ -n "$scope" ]] && { (( ${#record[@]} != 3 )) || [[ "${record[2]:-}" != 0 ]]; }; then
      failv "not checked: $label for writer $FSYNC_WRITER in $repo. Check noninteractive probe permissions and that the writer HOME and HOME/.config are readable, then rerun."
      return 1
    fi
    origin="${record[0]:-unavailable}"; value="${record[1]:-}"; good=0; want=fsync
    if (( ${#record[@]} != 3 )); then origin=unavailable; value=; fi
    [[ "$key" != core.fsync ]] || want=committed
    if (( ${#record[@]} == 3 )) && [[ "${record[2]}" == 0 ]]; then
      if [[ "$key" == core.fsync ]]; then fsync_covers_committed "$value" && good=1
      elif [[ "$value" == fsync ]]; then good=1; fi
    fi
    if (( good )); then pass "git fsync: $display $key=$value from $origin"
    else failv "git fsync: $display $key lacks required durability from $origin; set $key=$want there"; fi
  done
  return 0
}
# Suppress only the incidental checkout. Normal system, HOME/XDG and command
# scopes remain active; each declared bare hub repo is then checked explicitly.
verify_fsync_effective 'invoking user' /dev/null
if [[ "$(cv component_git_hub)" == yes ]]; then
  FSYNC_HUB_ROOT="$(cv git_hub_root | sed 's/^"\(.*\)"$/\1/; s/^'"'"'\(.*\)'"'"'$/\1/')"
  FSYNC_HUB_ROOT="${FSYNC_HUB_ROOT:-/srv/git}"
  FSYNC_HUB_REPOS="$(cv git_hub_repos | sed 's/^"\(.*\)"$/\1/; s/^'"'"'\(.*\)'"'"'$/\1/')"
  FSYNC_WRITER="$(cv git_hub_user | sed 's/^"\(.*\)"$/\1/; s/^'"'"'\(.*\)'"'"'$/\1/')"
  FSYNC_WRITER="${FSYNC_WRITER:-git}"
  FSYNC_PASSWD="$(getent passwd "$FSYNC_WRITER")"
  IFS=: read -r _ _ FSYNC_WRITER_UID _ _ FSYNC_WRITER_HOME _ <<< "$FSYNC_PASSWD"
  for entry in $FSYNC_HUB_REPOS; do
    slug="${entry%%:*}"; name="${slug##*/}"; repo="$FSYNC_HUB_ROOT/$name.git"
    if [[ -f "$repo/HEAD" ]]; then
      if verify_fsync_effective "hub $name.git" "$repo" system; then
        verify_fsync_effective "hub $name.git" "$repo" effective || true
      fi
    else failv "git fsync: hub $name.git not initialized; effective settings not checked"; fi
  done
fi
pass 'git fsync: other repositories local overrides are outside this check'

# Only the server flag provisions local bare repos. Client and relay settings
# must not require a system sweep. Keep these observations independent of lib.
if [[ "$(cv component_git_hub)" == yes ]]; then
  HUB_SYSTEM_ROOT="${KIT_GIT_HUB_SYSTEM_ROOT:-}"; HUB_SYSTEM_ROOT="${HUB_SYSTEM_ROOT%/}"
  if [[ ! -f "$HUB_SYSTEM_ROOT/etc/systemd/system/git-hub-stale-locks.service" \
     || ! -x "$HUB_SYSTEM_ROOT/usr/local/libexec/git-hub-stale-locks" ]]; then
    failv 'git-hub stale-lock sweep missing; rerun the hub component install'
  elif ! systemctl is-enabled -q git-hub-stale-locks.service 2>/dev/null \
      || [[ "$(readlink -f "$HUB_SYSTEM_ROOT/etc/systemd/system/basic.target.wants/git-hub-stale-locks.service")" != "$HUB_SYSTEM_ROOT/etc/systemd/system/git-hub-stale-locks.service" ]]; then
    failv 'git-hub stale-lock sweep disabled or missing basic.target pull-in; rerun the hub component install'
  else
    pass 'git-hub stale-lock sweep installed and enabled'
  fi
fi

# Parse reach here independently (no lib.sh), by the same rule as lib.sh reach_mode (tests/test-reach.sh RR2):
# the last `reach=` line's value up to any `#`, outer spaces and tabs trimmed, one pair of matching quotes removed.
# Only an absent key keeps the tailnet default.
REACH=tailnet
if grep -q '^reach=' "$CONF"; then
  REACH="$(grep '^reach=' "$CONF" | tail -1 | sed -E 's/^reach=//; s/#.*//; s/^[[:space:]]+//; s/[[:space:]]+$//' \
           | sed -E 's/^"(.*)"$/\1/; t; s/^'"'"'(.*)'"'"'$/\1/')"   # one pair only: `t` skips the second
fi
case "$REACH" in
  tailnet|ssh) ;;
  *) failv "reach='$REACH' unknown; set tailnet or ssh in $CONF before provisioning"
     (( VERBOSE )) || printf '\n%s\n' "${FAILS[@]}"
     exit 1 ;;
esac

# SSH hosts must remain off the tailnet, including headless hosts whose snap
# phase is skipped. Check packages, binaries and running daemons separately.
if [[ "$REACH" == ssh ]]; then
  TS_DRIFT=0
  if [[ "$(dpkg-query -W -f='${db:Status-Status}' tailscale 2>/dev/null)" == installed ]]; then   # held counts too
    failv "reach=ssh: tailscale apt package installed; sudo systemctl disable --now tailscaled && sudo apt-get remove -y tailscale"
    TS_DRIFT=1
  fi
  if command -v snap >/dev/null 2>&1 && snap list tailscale >/dev/null 2>&1; then
    failv "reach=ssh: tailscale snap installed; sudo snap remove tailscale"
    TS_DRIFT=1
  fi
  if (( ! TS_DRIFT )) && { command -v tailscale >/dev/null 2>&1 || command -v tailscaled >/dev/null 2>&1; }; then
    failv "reach=ssh: tailscale binary present; locate and remove its installation"
    TS_DRIFT=1
  fi
  for unit in tailscaled.service snap.tailscale.tailscaled.service; do
    if systemctl is-active --quiet "$unit" 2>/dev/null; then
      failv "reach=ssh: tailscale daemon running ($unit); sudo systemctl disable --now $unit, then remove its installation"
      TS_DRIFT=1
    fi
  done
  # pgrep: 0 = running, 1 = none; missing or any other status means the check did not run (not clean).
  PRC=0
  if ! command -v pgrep >/dev/null 2>&1; then
    failv "reach=ssh: cannot check for a running tailscaled (pgrep missing); sudo apt-get install -y procps, then rerun"
    TS_DRIFT=1
  else
    pgrep -x tailscaled >/dev/null 2>&1 || PRC=$?
    if (( PRC == 0 )); then
      failv "reach=ssh: tailscale daemon process running; identify its launcher, stop it and remove its installation"
      TS_DRIFT=1
    elif (( PRC != 1 )); then
      failv "reach=ssh: cannot check for a running tailscaled (pgrep exited $PRC)"
      TS_DRIFT=1
    fi
  fi
  (( TS_DRIFT )) || pass "reach=ssh: no tailscale package, binary or daemon"
fi

# Worker DHCP policy is opt-in. The checker independently reads netplan and
# compares coverage, bytes and metadata without using the installer's helpers.
DHCP_IDENTIFIER="$(cv net_dhcp_identifier | sed 's/^"\(.*\)"$/\1/; s/^'"'"'\(.*\)'"'"'$/\1/')"
if [[ -n "$DHCP_IDENTIFIER" ]]; then
  if [[ "$DHCP_IDENTIFIER" == mac ]] \
      && sudo /usr/bin/python3 "$PWD/profiles/worker/verify-dhcp.py" "${KIT_NETPLAN_ROOT:-/}"; then
    pass "DHCP identifier: netplan DHCP ethernets use mac (mode 600, root:root)"
  else
    failv "DHCP identifier: missing or drifted; check netplan YAML and run worker install"
  fi
fi

# -- 1. apt packages ----------------------------------------------------------
# wanted = enabled groups' manifests, minus skip_pkgs, minus release-unknowns
SKIPS=" $(cv skip_pkgs | sed 's/^"\(.*\)"$/\1/; s/^'"'"'\(.*\)'"'"'$/\1/') "
declare -a FILES=()
for f in manifests/apt/*.list; do
  g=$(basename "$f" .list)
  [[ "$g" == dropped || "$g" == libs-review || "$g" == misc-review ]] && continue
  gon "$g" && FILES+=("$f")
done
for f in manifests/apt/optional/*.list; do
  gon "$(basename "$f" .list)" && FILES+=("$f")
done
# conditionals re-derived independently — but the host conf's cond_* overrides
# are the user's decision and must read the same here as in lib.sh, or an
# opt-out makes the installer skip a package this verifier then fails forever.
# nvidia: GPU present AND (yes forces, no blocks, auto needs ubuntu-drivers to back it)
if lspci 2>/dev/null | grep -qi nvidia; then
  case "$(cv cond_nvidia)" in
    no)  ;;
    yes) FILES+=(manifests/apt/conditional/nvidia.list) ;;
    *)   ubuntu-drivers devices 2>/dev/null | grep -q 'nvidia-driver' && FILES+=(manifests/apt/conditional/nvidia.list) ;;
  esac
fi
# virtualbox: OPT-IN (cond_virtualbox=yes), and only on bare-metal non-Proxmox
if [[ "$(cv cond_virtualbox)" == yes ]] \
   && [[ "$(systemd-detect-virt 2>/dev/null || true)" == "" || "$(systemd-detect-virt 2>/dev/null)" == none ]] \
   && ! dpkg -s proxmox-ve >/dev/null 2>&1; then
  FILES+=(manifests/apt/conditional/virtualbox.list)
fi
apt_missing=0; apt_total=0
# guard: with no groups enabled FILES is empty, and `grep` with no file args
# would block reading stdin — feed it nothing instead.
if (( ${#FILES[@]} > 0 )); then
  # wine_branch swaps the manifest's stable names for the chosen branch
  # (re-derived here, not shared with lib.sh)
  WB="$(cv wine_branch)"; case "$WB" in devel|staging) ;; *) WB=stable ;; esac
  # a working nvidia driver of ANY series satisfies the manifest's pin
  # (installing the pinned series over a live one removes the running stack);
  # 1b below grades whether that driver actually drives the GPU
  CUR_DRV=$(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 'nvidia-driver-*' 2>/dev/null | awk '/^ii /{print $2; exit}')
  while IFS= read -r p; do
    [[ "$REACH" == ssh && "$p" == tailscale ]] && continue
    [[ "$AWS_CLI_WANT" == yes && "$p" == awscli ]] && continue
    [[ "$p" =~ ^(winehq|wine)-stable$ ]] && p="${p%-stable}-$WB"
    [[ "$SKIPS" == *" $p "* ]] && continue
    [[ "$p" =~ ^nvidia-driver-[0-9]+ && -n "$CUR_DRV" && "$p" != "$CUR_DRV" ]] && continue
    apt-cache show "$p" >/dev/null 2>&1 || continue   # not in this release's archive
    apt_total=$((apt_total+1))
    st=$(dpkg-query -W -f='${Status}' "$p" 2>/dev/null)
    [[ "$st" == "install ok installed" ]] || { failv "apt: $p ($st)"; apt_missing=$((apt_missing+1)); }
  done < <(grep -hvE '^[[:space:]]*(#|$)' "${FILES[@]}" 2>/dev/null | awk '{print $1}' | sort -u)
fi
(( apt_missing == 0 )) && pass "apt: all $apt_total available manifest packages installed"

# -- 1b. nvidia driver actually driving the GPU --------------------------------
# Installed != working: a stale initramfs still loads nouveau early, the nvidia
# module can't bind, and persistenced/cdi-refresh restart-loop — which otherwise
# only surfaces as opaque calm-check noise (caught in the wild: GTX 1080,
# driver 580 built and installed, nvidia-smi dead).
# nvidia_live: is the kernel module ALREADY loaded? /proc/driver/nvidia only
# exists once it is — reading it can't load anything. `nvidia-smi` can: where
# nvidia-modprobe is installed (setuid root) it inserts the module on demand.
# That is a state change, and inserting a GPU module into a live desktop
# session seizes the framebuffer (2026-07-24: killed both monitors until
# reboot). A verifier must never be able to do that — probe, then ask.
nvidia_live() { [[ -r /proc/driver/nvidia/version ]]; }
if [[ " ${FILES[*]} " == *conditional/nvidia.list* ]]; then
  if ! nvidia_live && ! grep -q '^nouveau ' /proc/modules; then
    failv "nvidia: no GPU kernel module loaded (DKMS build failed? secure boot? reboot pending?)"
  elif nvidia_live && nvidia-smi >/dev/null 2>&1; then
    pass "nvidia: driver answering (nvidia-smi)"
  elif nvidia_live; then
    failv "nvidia: module loaded but nvidia-smi can't enumerate the GPU (version mismatch? wedged after a mid-session load — reboot)"
  elif grep -q '^nouveau ' /proc/modules; then
    # no grep -q on the pipe: early exit SIGPIPEs lsinitramfs and pipefail
    # turns a real match into rc 141
    if lsinitramfs "/boot/initrd.img-$(uname -r)" 2>/dev/null \
         | grep 'nvidia-graphics-drivers\.conf' >/dev/null; then
      failv "nvidia: nouveau holds the GPU; initramfs has the blacklist — reboot pending"
    else
      failv "nvidia: nouveau holds the GPU — blacklist missing from initramfs; fix: sudo update-initramfs -u -k all && reboot"
    fi
  else
    failv "nvidia: nvidia-smi not answering and no GPU driver loaded (DKMS build failed? secure boot?)"
  fi
fi

# -- 2. snaps / flatpaks ------------------------------------------------------
(( HEADLESS )) || while IFS= read -r line; do
  line="${line%%#*}"; line=$(echo "$line" | xargs); [[ -z "$line" ]] && continue
  grp=""; [[ "$line" == *" @"* ]] && { grp="${line##*@}"; line="${line% @*}"; }
  name="${line%% *}"
  [[ "$REACH" == ssh && "$name" == tailscale ]] && continue
  [[ -n "$grp" ]] && ! gon "$grp" && continue
  if [[ "$name" == tailscale && "$(dpkg-query -W -f='${db:Status-Status}' tailscale 2>/dev/null)" == installed ]]; then
    pass "tailscale: from apt, not snap (one tailscaled only)"; continue
  fi
  snap list "$name" >/dev/null 2>&1 && pass "snap: $name" || failv "snap: $name"
done < manifests/snap.list
(( HEADLESS )) || while IFS= read -r line; do
  line="${line%%#*}"; line=$(echo "$line" | xargs); [[ -z "$line" ]] && continue
  grp=""; [[ "$line" == *" @"* ]] && { grp="${line##*@}"; line="${line% @*}"; }
  [[ -n "$grp" ]] && ! gon "$grp" && continue
  flatpak info "$line" >/dev/null 2>&1 && pass "flatpak: $line" || failv "flatpak: $line"
done < manifests/flatpak.list
# gnome extensions: only on a GNOME box (CLI present); enablement is login-
# dependent on Wayland, so verify presence (installed), not active state.
if (( ! HEADLESS )) && gon desktop && command -v gnome-extensions >/dev/null 2>&1; then
  while IFS= read -r line; do
    line="${line%%#*}"; line=$(echo "$line" | xargs); [[ -z "$line" ]] && continue
    grp=""; [[ "$line" == *" @"* ]] && { grp="${line##*@}"; line="${line% @*}"; }
    uuid="${line%% *}"
    [[ -n "$grp" ]] && ! gon "$grp" && continue
    # on disk counts: the running shell lists a new extension only after the
    # next login (Wayland), and "installed" is what this check is for
    { gnome-extensions list 2>/dev/null | grep -qxF "$uuid" \
      || [[ -d "$HOME/.local/share/gnome-shell/extensions/$uuid" || -d "/usr/share/gnome-shell/extensions/$uuid" ]]; } \
      && pass "gnome-ext: $uuid" || failv "gnome-ext: $uuid (not installed)"
  done < manifests/gnome-extensions.list
fi

# -- 3. direct debs (url/github methods only; honor optional group gate) ------
(( HEADLESS )) || while IFS=$'\t' read -r name method arg grp; do
  [[ -z "$name" || "$name" == \#* || "$method" == manual ]] && continue
  [[ -n "$grp" ]] && ! gon "$grp" && continue
  dpkg -s "$name" >/dev/null 2>&1 && pass "deb: $name" || failv "deb: $name"
done < <(grep -v '^\s*#' manifests/debs.list 2>/dev/null)

# -- 4. languages — probe the actual binaries ---------------------------------
PYVER=$(grep -hvE '^\s*(#|$)' manifests/lang/python.list | grep -v '^pipx:' | head -1)
command -v python3 >/dev/null && pass "python: system python3 present ($(python3 --version 2>&1))" \
  || failv "python: no system python3"
# The installer provisions pyenv only when lang_python is wanted. Its opt-out
# leaves system python3 mandatory for the kit and the host's scripts.
if [[ "$(cv lang_python)" != no ]]; then
if [[ -x "$HOME/.pyenv/bin/pyenv" ]]; then
  got=$(PYENV_ROOT="$HOME/.pyenv" "$HOME/.pyenv/bin/pyenv" global 2>/dev/null | head -1)
  # policy: global stays system (clean prompt — version only shows in projects
  # with a .python-version). 3.12 is installed as an available version.
  [[ "$got" == system ]] && pass "python: pyenv global = system" \
    || failv "python: pyenv global is '$got' (policy: system, for a quiet prompt)"
  PYENV_ROOT="$HOME/.pyenv" "$HOME/.pyenv/bin/pyenv" versions --bare 2>/dev/null \
    | grep -E "^${PYVER}(\.|$)" | grep -qv / && pass "python: $PYVER available for projects" \
    || failv "python: $PYVER not installed"
else failv "python: pyenv missing"; fi
else pass "python: pyenv not wanted (lang_python=no)"; fi
# audio-tool venvs — deps isolated in dedicated venvs, not in global/bare 3.12
# tts venv: default on (.configs ships the clipboard TTS client + server
# unconditionally), opt-out with component_tts=no (a worker with no desktop
# session to speak from — the audiobook line uses Chatterbox, not kokoro).
if [[ "$(dflt component_tts)" == yes ]]; then
TTS_PY="$HOME/.pyenv/versions/kokoro-tts/bin/python"
[[ -x "$TTS_PY" ]] && "$TTS_PY" -c 'import kokoro,soundfile,sounddevice' 2>/dev/null \
  && pass "tts venv: kokoro/soundfile/sounddevice importable" \
  || failv "tts venv missing or incomplete (~/.pyenv/versions/kokoro-tts)"
# torch must be able to actually run kokoro: either a CUDA build whose cuDNN
# really drives this GPU, or the CPU-only build. The broken middle case — a CUDA
# wheel whose cuDNN refuses the card (cuDNN 9.12+/torch 2.8+ dropped Pascal
# sm_61, GTX 10xx) — still passes the import check above but crashes pipeline
# init and exits the server silently, so run a real cuDNN op to catch it.
# no venv = already reported above; probing torch in it would only add a
# second, misleading FAIL ("CUDA torch can't drive this GPU") for the same gap
if [[ -x "$TTS_PY" ]]; then
"$TTS_PY" - <<'PY' 2>/dev/null
import sys, torch
if torch.version.cuda is None: sys.exit(2)          # CPU-only build: caller judges
import torch.nn as nn
try:
    nn.LSTM(16, 16, 2).cuda()(torch.randn(5, 4, 16, device='cuda')); torch.cuda.synchronize()
    sys.exit(0)                                      # CUDA build that drives the GPU: fine
except Exception:
    sys.exit(1)                                      # CUDA build the GPU can't run: broken
PY
case $? in
  0) pass "tts venv: torch runs kokoro on the GPU (cuDNN op verified)" ;;
  2) # CPU build is correct ONLY when there's no working GPU driver, or the kit
     # deliberately pinned CPU (marker written after cu118 failed on this GPU).
     # A CPU build on a live GPU means something pinned it by mistake — e.g.
     # a GPU probe that ran during a driver outage (caught 2026-07-24).
     if ! { nvidia_live && nvidia-smi -L >/dev/null 2>&1; }; then
       pass "tts venv: torch CPU build (no operational nvidia driver)"
     elif [[ -s "$HOME/.pyenv/versions/kokoro-tts/.torch-cpu-pinned" ]] \
          && [[ "$(cat "$HOME/.pyenv/versions/kokoro-tts/.torch-cpu-pinned")" \
                == "$(lspci -nn 2>/dev/null | grep -iE 'vga|3d controller' | sort)" ]]; then
       # marker must match THIS GPU set — a pin earned by an old card says
       # nothing about the one installed now (mirrors 07-components)
       pass "tts venv: torch CPU build (deliberately pinned — cu118 can't drive this GPU)"
     else
       failv "tts venv: torch is CPU-only but the GPU driver works — kokoro should run on the GPU (re-run 07-components)"
     fi ;;
  *) failv "tts venv: CUDA torch can't drive this GPU — kokoro crashes (re-run 07-components for the cu118/CPU fallback)" ;;
esac
fi
else pass "tts venv: not wanted (component_tts=no)"; fi
# chatterbox venv: opt-in (component_chatterbox=yes on a box that renders the
# audiobook line). Asked from / so an uninstalled ./chatterbook can't answer.
if [[ "$(cv component_chatterbox)" == yes ]]; then
CB_PY="$HOME/.pyenv/versions/chatterbox/bin/python3"
[[ -x "$CB_PY" ]] && (cd / && "$CB_PY" -c 'import perth; from chatterbox.tts_turbo import ChatterboxTurboTTS; import chatterbook; assert perth.PerthImplicitWatermarker' 2>/dev/null) \
  && pass "chatterbox venv: chatterbox-tts + chatterbook importable" \
  || failv "chatterbox venv missing or incomplete (~/.pyenv/versions/chatterbox; re-run 07-components)"
else pass "chatterbox venv: not wanted (component_chatterbox=yes to enable)"; fi
# t3code: opt-in web front end for the coding agents (component_t3code=yes).
# Wanted means a listening service, not just a binary — a t3 with a dead unit
# is what "it worked yesterday" looks like.
if [[ "$(cv component_t3code)" == yes ]]; then
T3_BIN="$(PATH="$HOME/.local/bin:$PATH" command -v t3 2>/dev/null)"
if [[ -z "$T3_BIN" ]]; then failv "t3code: t3 missing (~/.local/bin/t3; re-run 07-components)"
elif systemctl --user is-active -q t3code.service 2>/dev/null; then
  pass "t3code: t3 $("$T3_BIN" --version 2>/dev/null | head -1 | sed "s/^t3 //"), t3code.service active"
else failv "t3code: t3code.service not active (t3 service status; re-run 07-components)"; fi
else pass "t3code: not wanted (component_t3code=yes to enable)"; fi
# codex: opt-in (component_codex=yes). Wanted means usable by t3code: the
# binary AND a login — the login is the user's, so this names the command.
if [[ "$(cv component_codex)" == yes ]]; then
CODEX_BIN="$(PATH="$HOME/.local/bin:$PATH" command -v codex 2>/dev/null)"
if [[ -z "$CODEX_BIN" ]]; then failv "codex: missing (~/.local/bin/codex; re-run 07-components)"
elif "$CODEX_BIN" login status >/dev/null 2>&1; then
  pass "codex: $("$CODEX_BIN" --version 2>/dev/null | head -1), logged in"
else failv "codex: not logged in (codex login --device-auth)"; fi
else pass "codex: not wanted (component_codex=yes to enable)"; fi
# tts flutter client: .configs ships source only (build/ gitignored); 07 builds
# the bundle the ~/bin/tts-clipboard-flutter wrapper execs. Source ≠ usable bin.
TTS_FL_BIN="$HOME/git/.configs/tts-flutter/build/linux/x64/release/bundle/tts_client"
if (( ! HEADLESS )) && [[ "$(dflt component_tts)" == yes ]]; then
[[ -x "$TTS_FL_BIN" ]] && pass "tts flutter client bundle built" \
  || failv "tts flutter client bundle missing (run: cd ~/git/.configs/tts-flutter && flutter build linux --release)"
fi
if [[ "$(dflt component_dictation)" == yes ]]; then
  VOSK_PY="$HOME/.pyenv/versions/vosk/bin/python"
  [[ -x "$VOSK_PY" ]] && "$VOSK_PY" -c 'import vosk' 2>/dev/null \
    && pass "vosk venv: vosk importable (dictation)" \
    || failv "vosk venv missing (~/.pyenv/versions/vosk) — dictation may use a stray interpreter"
fi
# node/flutter per lang_ flag (empty = workstation default yes); java/docker
# only when their apt group is on
LN=$(cv lang_node); LF=$(cv lang_flutter)
if [[ "${LN:-yes}" == yes ]]; then
if [[ -s "$HOME/.nvm/nvm.sh" ]]; then
  v=$(bash -c 'source ~/.nvm/nvm.sh >/dev/null 2>&1; node --version' 2>/dev/null)
  [[ -n "$v" ]] && pass "node: $v via nvm" || failv "node: nvm present but node unusable"
else failv "node: nvm missing"; fi
fi
if gon dev_java; then
java -version >/dev/null 2>&1 && pass "java: $(java -version 2>&1 | head -1)" || failv "java missing"
command -v mvn >/dev/null && pass "maven present" || failv "maven missing"
fi
[[ "${LF:-yes}" == yes ]] && { [[ -x "$HOME/development/flutter/bin/flutter" ]] && pass "flutter SDK present" || failv "flutter missing"; }
if ! gon dev_core; then :
elif command -v docker >/dev/null; then
  DMODE=$(cv component_docker_rootless); DMODE=${DMODE:-yes}
  if docker info 2>/dev/null | grep -qi rootless; then
    [[ "$DMODE" == yes ]] && pass "docker rootless (as configured)" \
      || failv "docker rootless but host conf says rootful"
  else
    [[ "$DMODE" == no ]] && pass "docker rootful (as configured)" \
      || failv "docker NOT rootless (host conf wants rootless)"
  fi
else failv "docker missing"; fi
if gon dev_cloud && [[ "$SKIPS" != *" google-cloud-cli "* ]]; then
  command -v gcloud >/dev/null && pass "gcloud present" || failv "gcloud missing"
fi
# aws must be v2 from Amazon's bundle (components/aws-cli.md); apt's awscli is v1.
# An absent switch inherits the group; an explicit worker opt-in also exempts
# worker.list's v1 in section 1 above. gcloud keeps its separate group gate.
if [[ "$AWS_CLI_WANT" == yes ]]; then
  AWS_V="$(command -v aws >/dev/null 2>&1 && aws --version 2>&1 | sed -n 's|^aws-cli/\([0-9.]*\).*|\1|p')"
  case "$AWS_V" in
    2.*) pass "aws-cli v2 present ($AWS_V)" ;;
    "")  failv "aws missing — aws-cli v2 (components/aws-cli.md)" ;;
    *)   failv "aws is v$AWS_V — v2 required (apt awscli is v1; components/aws-cli.md)" ;;
  esac
fi
command -v gh >/dev/null && pass "gh present" || failv "gh missing"
gon dev_core && { command -v shellcheck >/dev/null && pass "shellcheck present" || failv "shellcheck missing"; }

# -- 4b. dotfiles actually wired (not just cloned) ------------------------------
case "$CONFIGS_ROLE" in
  full|agent) ;;
  *) failv "configs_role=$CONFIGS_ROLE is not full|agent" ;;
esac
if [[ "$(cv configs)" == no ]]; then
  pass "dotfiles: configs=no — the owner's .configs is not used here"
elif [[ "$CONFIGS_ROLE" == agent ]]; then
  CONFIGS_DIR="${GIT_HOME:-$(dirname "$PWD")}/.configs"
  if [[ ! -x "$CONFIGS_DIR/setup.sh" ]] \
      || ! capabilities=$(cd "$CONFIGS_DIR" && ./setup.sh role-capabilities) \
      || ! grep -qx agent <<< "$capabilities"; then
    failv "dotfiles: agent role capability missing; update $CONFIGS_DIR before retrying"
  elif (cd "$CONFIGS_DIR" && PATH="$HOME/.local/bin:$PATH" ./setup.sh check --role agent) >> "$VLOG" 2>&1; then
    pass "dotfiles: configs_role=agent — role doctor passed"
  else
    failv "dotfiles: configs_role=agent — repair its role checks"
  fi

elif [[ "$CONFIGS_ROLE" == full ]]; then
for df in .bashrc .bash_aliases .gitconfig; do
  if [[ -L "$HOME/$df" ]] && readlink -f "$HOME/$df" | grep -q "/.configs/"; then
    pass "dotfile: $df → .configs"
  else
    failv "dotfile: $df not symlinked into .configs"
  fi
done
fi

# -- 4c. launcher assets (custom-tool icons resolve) ---------------------------
if (( ! HEADLESS )) && [[ -d "$HOME/git/.configs/.local/share/icons" ]]; then
  for d in "$HOME"/git/.configs/.local/share/applications/*.desktop; do
    [[ -f "$d" ]] || continue
    icon=$(sed -n 's/^Icon=//p' "$d" | head -1)
    [[ "$icon" == /* ]] && continue   # absolute-path icons resolve trivially
    # a launcher may name a theme icon (folder-pictures from Yaru), not only a
    # shipped one — search the system icon dirs too
    # -print -quit, not '| grep -q .': grep exiting at the first match SIGPIPEs
    # find, and under pipefail that reads as "not found" (it did, 2026-09-05)
    if [[ -n "$(find "$HOME/.local/share/icons" /usr/share/icons -name "$icon.*" -print -quit 2>/dev/null)" ]]; then
      pass "launcher icon: $icon"
    else
      failv "launcher icon missing: $icon (from $(basename "$d"))"
    fi
  done
  # a degenerate per-user hicolor cache (no index.theme) hides icons GTK
  # would otherwise find — flag it
  if [[ -f "$HOME/.local/share/icons/hicolor/icon-theme.cache" \
        && ! -f "$HOME/.local/share/icons/hicolor/index.theme" ]]; then
    failv "degenerate hicolor icon-theme.cache (no index.theme) — rm it"
  else
    pass "no degenerate icon cache"
  fi
fi

# -- 4d. ~/bin wiring — every .configs tool must be the LIVE symlink ------------
# A stale real file in ~/bin silently shadows the .configs version (e.g. a
# stale copy with a dead-venv shebang masking the fixed .configs tool).
if [[ "$(cv configs)" != no && "$CONFIGS_ROLE" == full ]]; then
bin_bad=0; bin_n=0
while IFS= read -r tool; do
  n="$(basename "$tool")"; tgt="$HOME/bin/$n"; bin_n=$((bin_n+1))
  if [[ -L "$tgt" && "$(readlink -f "$tgt")" == "$(readlink -f "$tool")" ]]; then
    :
  elif [[ -e "$tgt" && ! -L "$tgt" ]]; then
    failv "bin: ~/bin/$n is a REAL FILE shadowing .configs/bin (stale copy?)"; bin_bad=$((bin_bad+1))
  else
    failv "bin: ~/bin/$n not linked to .configs/bin"; bin_bad=$((bin_bad+1))
  fi
done < <(find "$HOME/git/.configs/bin" -maxdepth 1 -type f -executable 2>/dev/null)
(( bin_bad == 0 && bin_n > 0 )) && pass "bin: all $bin_n .configs tools live-linked"
fi

# -- 4e. autostart entries wired ------------------------------------------------
(( HEADLESS )) || for src in "$HOME"/git/.configs/.config/autostart/*.desktop; do
  [[ -f "$src" ]] || continue
  n="$(basename "$src")"
  # entries whose Exec binary isn't on this box are intentionally unwired
  exe="$(sed -n 's/^Exec=//p' "$src" | head -1 | tr -d '"' | awk '{print $1}')"
  if [[ -n "$exe" ]] && ! command -v "$exe" >/dev/null 2>&1 && [[ ! -x "$exe" ]]; then
    pass "autostart: $n n/a here ($exe not installed)"
    continue
  fi
  if [[ -e "$HOME/.config/autostart/$n" ]]; then
    pass "autostart: $n"
  else
    failv "autostart: $n not wired into ~/.config/autostart"
  fi
done

# -- 4f. dock pins (only meaningful inside a session) ---------------------------
if (( ! HEADLESS )) && [[ "$(cv dock)" == no ]]; then
  pass "dock: dock=no — the user's own, not checked"
elif (( ! HEADLESS )) && [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]] && command -v gsettings >/dev/null; then
  favs="$(gsettings get org.gnome.shell favorite-apps 2>/dev/null)"
  # manifests/dock.list is the declaration: every installed, non-gated entry
  # must be a favorite, and nothing else may be (Ubuntu's defaults included)
  declare -a DOCK_WANT=()
  while IFS= read -r line; do
    line="${line%%#*}"; line=$(echo "$line" | xargs); [[ -z "$line" ]] && continue
    grp=""; [[ "$line" == *" @"* ]] && { grp="${line##*@}"; line="${line% @*}"; }
    n="${line%% *}"
    [[ -n "$grp" ]] && ! gon "$grp" && continue
    [[ -f "$HOME/.local/share/applications/$n" || -f "/usr/share/applications/$n" \
       || -f "/var/lib/snapd/desktop/applications/$n" ]] || continue
    DOCK_WANT+=("$n")
    [[ "$favs" == *"'$n'"* ]] && pass "dock pin: $n" || failv "dock pin: $n not in favorites"
  done < manifests/dock.list
  for n in $(grep -oE "[A-Za-z0-9_.+-]+\.desktop" <<<"$favs"); do
    printf '%s\n' "${DOCK_WANT[@]}" | grep -qxF "$n" || failv "dock: $n pinned but not in manifests/dock.list"
  done
fi

# -- 4g. clipboard component (components/clipboard.md) ---------------------------
if [[ "$(cv component_clipboard)" == no ]]; then
  pass "clipboard: not wanted (component_clipboard=no)"
elif (( ! HEADLESS )); then
  # middle-click paste of the PRIMARY selection. 26.04's gschema default is
  # false; the component forces it true. A false here = the override didn't
  # take (or got reset). Only inside a session.
  if [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]] && command -v gsettings >/dev/null; then
    [[ "$(gsettings get org.gnome.desktop.interface gtk-enable-primary-paste 2>/dev/null)" == true ]] \
      && pass "middle-click primary paste enabled" \
      || failv "middle-click primary paste disabled (gtk-enable-primary-paste != true)"
  fi
  grep -Eq "^[[:space:]]*([^#]*(&&|\\|\\||;)[[:space:]]*)?(source|\\.)[[:space:]]+[^#;]*clipboard\\.bash([[:space:]\"';]|$)" "$HOME/.bashrc" 2>/dev/null \
    && pass "clipboard: ~/.bashrc sources clipboard.bash" \
    || failv "clipboard: ~/.bashrc doesn't source clipboard.bash (pbcopy/copy missing)"
fi

# -- 5. memory safeguards — independent kernel/service observations -----------
VROOT="${KIT_MEMORY_ROOT:-}"; VROOT="${VROOT%/}"
RAM_MB=$(awk '/^MemTotal:/{print int($2/1024)}' "$VROOT/proc/meminfo")
RAM_CLASS_MB=$(( (RAM_MB + 1023) / 1024 * 1024 ))
if [[ "$(cv tmp_on_disk)" != no ]]; then
  TMP_FS=$(findmnt -rn -o FSTYPE --target "$VROOT/tmp" 2>/dev/null)
  case "$TMP_FS" in
    ''|tmpfs|ramfs) failv "tmp: live ${TMP_FS:-unknown}; disk policy requires next reboot (check fstab/tmp.mount)" ;;
    *) pass "tmp: live disk filesystem $TMP_FS" ;;
  esac
  { if [[ "$(cv tmp_age_rule)" == yes ]]; then
       source "$PWD/manifests/tmpfiles.conf"
       TMP_AGE="$(cv tmp_age | sed 's/^"\(.*\)"$/\1/; s/^'"'"'\(.*\)'"'"'$/\1/')"
       TMP_AGE="${TMP_AGE:-$TMP_AGE_DEFAULT}"
       TMP_DURATION=${TMP_AGE#\~}; TMP_DURATION=${TMP_DURATION##*:}
       [[ "$TMP_AGE" =~ ^~?([abcmABCM]+:)?[^:[:space:]\\\"\']+$ ]] \
         && systemd-analyze timespan -- "$TMP_DURATION" >/dev/null 2>&1 \
         && [[ ! -L "$VROOT/etc/tmpfiles.d/tmp.conf" \
          && "$(stat -c %a "$VROOT/etc/tmpfiles.d/tmp.conf" 2>/dev/null)" == 644 ]] \
         && cmp -s <(printf 'D /tmp 1777 root root %s\n' "$TMP_AGE") "$VROOT/etc/tmpfiles.d/tmp.conf"
     else grep -qx 'q /tmp 1777 root root 10d' "$VROOT/etc/tmpfiles.d/tmp.conf" 2>/dev/null; fi; } \
    && systemctl is-active --quiet systemd-tmpfiles-clean.timer \
    && pass 'tmp: aged cleanup configured and timer active' || failv 'tmp: aged cleanup or timer missing'
fi
if [[ "$(cv component_oom_zram)" != no ]]; then
  SWAP_ROWS=$(swapon --show=NAME,SIZE,PRIO --bytes --noheadings 2>/dev/null)
  awk '$1 ~ /zram/ && $3 == 100 {found=1} END {exit !found}' <<< "$SWAP_ROWS" \
    && pass 'zram swap active at prio 100' || failv 'zram swap not active at prio 100'
  (( RAM_CLASS_MB < 16384 )) && WANT_ZRAM=$((RAM_MB/2)) || WANT_ZRAM=$(( RAM_MB/4 < 8192 ? RAM_MB/4 : 8192 ))
  ZRAM_BYTES=$(awk '$1 ~ /zram/ {s+=$2} END {printf "%.0f",s}' <<< "$SWAP_ROWS")
  # zram/swap metadata can cost a page; allow 1 MiB, never a GiB shortfall.
  (( ZRAM_BYTES >= WANT_ZRAM * 1048576 - 1048576 )) \
    && pass "zram size >= ${WANT_ZRAM} MiB" || failv "zram size below ${WANT_ZRAM} MiB (reboot after config change)"
  POLICY=$(cv swap_policy); POLICY=${POLICY:-auto}
  [[ "$POLICY" == auto ]] && { (( RAM_CLASS_MB < 16384 )) && POLICY=zram+disk || POLICY=zram-only; }
  DISK_BYTES=$(awk '$1 !~ /zram/ {s+=$2} END {printf "%.0f",s}' <<< "$SWAP_ROWS")
  case "$POLICY" in
    zram+disk)
      WANT_DISK=4096; (( RAM_CLASS_MB < 16384 )) && WANT_DISK=$(( (RAM_MB+1023)/1024*1024 ))
      (( DISK_BYTES + 1048576 >= WANT_DISK * 1048576 )) \
        && pass "disk overflow $(((DISK_BYTES+1048575)/1048576)) MiB >= ${WANT_DISK} MiB (metadata tolerance 1 MiB)" \
        || failv "disk overflow $((DISK_BYTES/1048576)) MiB < ${WANT_DISK} MiB"
      awk '$1 !~ /zram/ && $3 >= 100 {bad=1} END {exit bad}' <<< "$SWAP_ROWS" \
        && pass 'disk overflow priority below zram' || failv 'disk overflow priority >= zram 100' ;;
    zram-only) (( DISK_BYTES == 0 )) && pass 'swap policy zram-only' || failv 'swap policy zram-only: disk swap preserved; review by hand' ;;
    *) failv "invalid swap_policy=$POLICY" ;;
  esac
  [[ "$(sysctl -n vm.page-cluster 2>/dev/null)" == 0 ]] && pass 'vm.page-cluster=0' || failv 'vm.page-cluster != 0'
  [[ "$(sysctl -n vm.swappiness 2>/dev/null)" == 10 ]] && pass 'vm.swappiness=10' || failv 'vm.swappiness != 10'
  grep -qx DefaultMemoryPressureDurationSec=60s "$VROOT/etc/systemd/oomd.conf.d/20-longer-duration.conf" 2>/dev/null \
    && pass 'oomd duration 60s' || failv 'oomd duration config drifted'
  LIMIT=$(systemctl show "user@$(id -u).service" -p ManagedOOMMemoryPressureLimit --value 2>/dev/null)
  # Independent decoding of systemd's UINT32_MAX percentage representation.
  [[ "$LIMIT" == 3435973836 || "$LIMIT" == 80% ]] && pass 'oomd live pressure limit 80%' || failv "oomd live pressure limit $LIMIT != 80%"
  systemctl is-active --quiet systemd-oomd.service \
    && pass 'systemd-oomd active' || failv 'systemd-oomd inactive: install/start the oom-zram component'
  for unit in dbus.service org.gnome.Shell@wayland.service org.gnome.Shell@x11.service; do
    [[ "$(systemctl --user show "$unit" -p LoadState --value 2>/dev/null)" == loaded ]] || continue
    [[ "$(systemctl --user show "$unit" -p ManagedOOMPreference --value 2>/dev/null)" == avoid ]] \
      && pass "$unit live oomd shield" || failv "$unit live oomd shield missing"
  done
  for unit in ssh.service tailscaled.service snap.tailscale.tailscaled.service; do
    [[ "$(systemctl show "$unit" -p LoadState --value 2>/dev/null)" == loaded ]] || continue
    PID=$(systemctl show "$unit" -p MainPID --value 2>/dev/null)
    if [[ "$unit" == ssh.service && "$PID" == 0 ]] && systemctl is-active --quiet ssh.socket; then
      pass 'ssh.socket ready; native listener OOM protection applies on activation'; continue
    fi
    SCORE='unknown'; [[ "$PID" =~ ^[1-9][0-9]*$ ]] && SCORE=$(cat "$VROOT/proc/$PID/oom_score_adj" 2>/dev/null)
    [[ "$SCORE" =~ ^-[0-9]+$ ]] && (( SCORE <= -500 )) \
      && pass "$unit kernel OOM preference" || failv "$unit kernel OOM preference pending next start/reboot"
  done
  if [[ "$(cv component_t3code)" == yes ]]; then
    [[ "$(systemctl --user show t3code.service -p OOMPolicy --value 2>/dev/null)" == continue ]] \
      && [[ "$(systemctl --user show t3code.service -p ManagedOOMPreference --value 2>/dev/null)" == avoid ]] \
      && pass 't3code OOM continuation/shield' || failv 't3code OOM policy/shield missing'
  fi
fi
RES_CONF="$(conf_value component_resource_guards auto)"
case "$RES_CONF" in
  auto|yes)
    W=$(sysctl -n fs.inotify.max_user_watches 2>/dev/null); I=$(sysctl -n fs.inotify.max_user_instances 2>/dev/null)
    [[ "$W" =~ ^[0-9]+$ && "$I" =~ ^[0-9]+$ ]] && (( W >= 524288 && I >= 1024 )) \
      && pass "inotify live watch/instance floors (${W}/${I})" \
      || failv "inotify live watch/instance limits too low (${W:-?}/${I:-?}, want >=524288/1024)" ;;
  no) ;;
  *) failv "invalid component_resource_guards=$RES_CONF" ;;
esac
RES="$RES_CONF"
[[ "$RES" == auto ]] && { (( RAM_CLASS_MB < 16384 )) && RES=yes || RES=no; }
if [[ "$RES" == yes ]]; then
  grep -qx SystemMaxUse=512M "$VROOT/etc/systemd/journald.conf.d/60-setup-kit.conf" 2>/dev/null \
    && grep -qx RuntimeMaxUse=64M "$VROOT/etc/systemd/journald.conf.d/60-setup-kit.conf" 2>/dev/null \
    && pass 'journal disk/RAM cap' || failv 'journal disk/RAM cap missing'
  systemctl --user is-active --quiet setup-kit-memory.timer \
    && pass 'memory history timer active' || failv 'memory history timer inactive'
  while read -r unit _; do
    [[ "$unit" =~ ^(localsearch|tracker-miner|tracker-extract)[A-Za-z0-9@_.-]*\.service$ ]] || continue
    [[ "$(systemctl --user show "$unit" -p MemoryMax --value 2>/dev/null)" == 268435456 ]] \
      && pass "indexer $unit memory cap" || failv "indexer $unit memory cap missing"
  done < <(systemctl --user list-unit-files --type=service --no-legend 2>/dev/null)
fi

# -- 5b. lid-ignore component — logind's own answer, not the file ----------------
if [[ "$(cv component_lid_ignore)" == yes ]]; then
  LID_LIVE="$(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 \
    org.freedesktop.login1.Manager HandleLidSwitch HandleLidSwitchExternalPower HandleLidSwitchDocked 2>/dev/null \
    | awk '{print $2}' | tr -d '"' | sort -u | tr '\n' ' ')"
  [[ "$LID_LIVE" == "ignore " ]] \
    && pass "lid: logind ignores lid close (plain, external power, docked)" \
    || failv "lid: logind would act on lid close — handlers: ${LID_LIVE:-unreadable}(want ignore on all three)"
fi

# -- 6. apt health (update needs root; fall back to read-only consistency) ----
if sudo -n true 2>/dev/null; then
  upd="$(sudo -n apt-get update 2>&1 | grep -E '^(E:|Err)')"
  errs=$(grep -c . <<<"$upd" || true); [[ -z "$upd" ]] && errs=0
  [[ "$errs" == 0 ]] && pass "apt sources healthy (apt-get update: 0 errors)" \
    || { failv "apt-get update has $errs errors"; fnote "$(sed 's/^/        /' <<<"$upd")"; }
else
  # no sudo: apt-get check needs the lock — dpkg --audit doesn't and
  # reports broken/half-configured packages (empty output = healthy)
  if [[ -z "$(dpkg --audit 2>/dev/null)" ]]; then
    pass "dpkg consistent (dpkg --audit clean; apt update skipped — no sudo)"
  else
    failv "dpkg --audit reports broken packages"
  fi
fi

# -- 7. system calm — a fresh install should be QUIET --------------------------
# State checks above say "is everything there"; this says "is anything
# misbehaving": restart loops, journal spam, busy processes. Caught in the
# wild: nvidia-cdi-refresh.service restart-looping 1500+ times against a
# driver that didn't support the GPU.
# SETTLE parsed with the other args at the top of the script

# 7a–c. The user manager owns T3, GNOME and agent services; system-only
# checks missed the recorded 94-restarts/5min TTS loop.
for scope in system user; do
  manager=(systemctl); [[ "$scope" == user ]] && manager+=(--user)
  FAILED_UNITS=$("${manager[@]}" --failed --no-legend --plain 2>/dev/null)
  if [[ -z "$FAILED_UNITS" ]]; then pass "calm: $scope no failed units"
  else failv "calm: $scope failed units:"; fnote "$FAILED_UNITS"; fi
  flap=$("${manager[@]}" show '*.service' --property=Id,NRestarts 2>/dev/null \
    | awk -v RS='' -F'\n' '{id="";n=0
        for(i=1;i<=NF;i++){p=index($i,"=");k=substr($i,1,p-1);v=substr($i,p+1)
          if(k=="Id")id=v; if(k=="NRestarts")n=v}
        if(n+0>5) print "        "id" ("n" restarts)"}')
  [[ -z "$flap" ]] && pass "calm: $scope no flapping services (NRestarts ≤ 5)" \
    || { failv "calm: $scope restart-looping service(s):"; fnote "$flap"; }
  act=$("${manager[@]}" list-units --state=activating --type=service --no-legend --plain 2>/dev/null | awk '{print $1}')
  [[ -z "$act" ]] && pass "calm: $scope nothing stuck activating" \
    || { failv "calm: $scope stuck activating:"; fnote "$act"; }
done
# Keep OOM evidence visible even after an automatic service restart succeeds.
OOM_LOG=$(journalctl -k --since '-1 hour' --grep='Out of memory|Killed process|oom-kill' -o cat --no-pager 2>/dev/null)
if [[ -n "$OOM_LOG" ]]; then
  failv 'calm: recent kernel OOM kill(s) — inspect memory history and reduce concurrency'
  fnote "$(head -3 <<< "$OOM_LOG")"
else pass 'calm: no recent kernel OOM kills'; fi

# 7d. journal noise — warnings+errors per 5 min, with top repeat offenders
JWMAX=$(cv calm_journal_warns); JWMAX=${JWMAX:-50}
jw=$(journalctl -p warning --since "-5 min" -o cat 2>/dev/null | wc -l)
if (( jw <= JWMAX )); then
  pass "calm: journal quiet ($jw warnings+ in 5 min, max $JWMAX)"
else
  failv "calm: journal noisy ($jw warnings+ in 5 min, max $JWMAX) — top repeats:"
  fnote "$(journalctl -p warning --since "-5 min" -o cat 2>/dev/null \
    | sort | uniq -c | sort -rn | head -3 | sed 's/^/        /')"
fi

# 7e. coredumps in the last hour
if command -v coredumpctl >/dev/null 2>&1; then
  nc=$(coredumpctl list --since "-1 hour" --no-legend 2>/dev/null | wc -l)
  (( nc == 0 )) && pass "calm: no recent coredumps" \
    || failv "calm: $nc coredump(s) in the last hour (coredumpctl list)"
fi

# 7f/7g. load + churn — only with --settle N (needs a quiet sample window;
# pointless straight after an install while apt/snapd are still digesting)
if (( SETTLE > 0 )); then
  (( VERBOSE )) || echo
  echo "    (settling ${SETTLE}s before load/churn sampling...)"
  sleep "$SETTLE"
  CORES=$(nproc)
  LMAX=$(cv calm_load_per_core); LMAX=${LMAX:-50}   # load1*100/cores
  l1=$(awk '{printf "%d", $1*100}' /proc/loadavg)
  (( l1 / CORES <= LMAX )) \
    && pass "calm: load $(awk '{print $1}' /proc/loadavg) on $CORES cores" \
    || { failv "calm: load high for idle: $(awk '{print $1}' /proc/loadavg) on $CORES cores — top consumers:"
         fnote "$(ps aux --sort=-%cpu | awk 'NR>1&&NR<6{printf "        %s%% %s\n",$3,$11}')"; }
  # fork churn: kernel total-process counter, 5s apart. A respawn loop
  # (modprobe every second) shows here even when each child dies instantly.
  f0=$(awk '/^processes/{print $2}' /proc/stat); sleep 5
  f1=$(awk '/^processes/{print $2}' /proc/stat)
  rate=$(( (f1 - f0) / 5 ))
  FMAX=$(cv calm_fork_rate); FMAX=${FMAX:-20}
  (( rate <= FMAX )) && pass "calm: fork rate ${rate}/s (max $FMAX)" \
    || failv "calm: high fork churn ${rate}/s (max $FMAX) — something is respawning"
fi

# Independent checks for the opt-in tools, including completed cache artifacts.
for tool in uv blender flutter_headless playwright_chromium; do
  if [[ "$(cv component_$tool)" == yes ]]; then
    if python3 -I components/verify-agent-tools.py "$tool" "$PWD" "${KIT_TOOL_ROOT:-/}" "${GIT_HOME:-$(dirname "$PWD")}" >> "$VLOG" 2>&1; then
      pass "agent tool $tool: pinned installation complete"
    else
      failv "agent tool $tool: missing, incomplete or drifted; repair its component install (detail in $VLOG)"
    fi
  fi
done

# The admission gate is opt-in and always read-only, even after an install.
if [[ "$(cv component_emudhra)" == yes ]]; then
  if python3 components/emudhra-check --check; then pass "eMudhra admission"
  else failv "eMudhra admission: patch/rebuild listed consumers, rerun --check"; fi
fi

if (( ! VERBOSE )); then
  echo
  (( ${#FAILS[@]} )) && printf '%s\n' "${FAILS[@]}"
fi
echo "=== verify done: $PASS pass, $FAILN fail — detail: logs/verify-last.log ==="
exit $(( FAILN > 0 ))

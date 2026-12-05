#!/bin/bash
# git hub — shared by workstation/worker profiles and the git-hub CLI.
# Spec: components/git-hub.md. Expects lib.sh already sourced.
#
# Both sides list repos like clone_repos: owner/repo[:path]. The bare repo is
# <basename>.git, owner/repo is its GitHub upstream, :path is where THIS host's
# working clone lives under $GIT_HOME.

GIT_HOME="${GIT_HOME:-$(dirname "$KIT_DIR")}"      # repos are siblings of the kit
GIT_HUB_REPOS="$(conf_get git_hub_repos '')"
GIT_HUB_USER="$(conf_get git_hub_user git)"
GIT_HUB_ROOT="$(conf_get git_hub_root /srv/git)"
GIT_HUB_UPSTREAM_BASE="$(conf_get git_hub_upstream_base git@github.com:)"
GIT_HUB_TOKEN_FILE="$(conf_get git_hub_forward_token "$HOME/.config/setup-kit/hub-forward-token" | sed "s|^~|$HOME|")"

hub_review_only() { [[ " $(conf_get git_hub_review_only '') " == *" $1 "* ]]; }
hub_review_all() { [[ " $(conf_get git_hub_review_all '') " == *" $1 "* ]]; }   # no content carve-out
# git_hub_follow_only="name=branch ...": the hub's default branch for that repo, which only GitHub moves
hub_follow_branch() {
  local e; local -a w; read -r -a w <<< "$(conf_get git_hub_follow_only '')"
  for e in "${w[@]}"; do [[ "${e%%=*}" == "$1" && "${e#*=}" =~ ^[A-Za-z0-9._/-]+$ ]] && { echo "${e#*=}"; return 0; }; done
  return 0
}

# Every Git network operation has both protocol limits and a whole-process
# deadline. Timeout signals Git's process group; children never own our lock.
# shellcheck disable=SC2034 # Shared with the CLI that sources this library.
GIT_HUB_NETWORK_TIMEOUT=120
hub_network_git() {  # <deadline seconds> <git args...>
  local seconds="$1"; shift
  GIT_TERMINAL_PROMPT=0 GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME=60 \
  GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh} -o BatchMode=yes -o ConnectTimeout=20" \
    hub_timeout --kill-after=10 "$seconds" git "$@" 9>&-
}
# Ubuntu 26.04's `timeout` is uutils', which leaves the command's children (ssh, the https helper) running past the
# deadline; GNU's, installed beside it as gnutimeout, signals the whole process group. Prefer GNU wherever it exists.
hub_timeout() { if command -v gnutimeout >/dev/null 2>&1; then gnutimeout "$@"; else timeout "$@"; fi; }

# hub_each <fn>: fn <name> <owner/repo> <clone dir> for every git_hub_repos entry
hub_each() {
  local e slug path rc=0
  for e in $GIT_HUB_REPOS; do
    slug="${e%%:*}"; path="${e#*:}"; [[ "$e" == *:* ]] || path="${slug##*/}"
    [[ "$slug" == */* ]] || { warn "git_hub_repos: bad entry '$e' (want owner/repo[:path])"; continue; }
    "$1" "${slug##*/}" "$slug" "$GIT_HOME/$path" || rc=1   # every repo runs; any failure is reported
  done
  return "$rc"
}

# ------------------------------------------------------------------ hub side
# Boot cleanup is installed only by the server role, never run at install.
# KIT_GIT_HUB_SYSTEM_ROOT is the fake-root seam, like KIT_MEMORY_ROOT.
hub_stale_locks_ensure() {
  local root="${KIT_GIT_HUB_SYSTEM_ROOT:-}" unit=git-hub-stale-locks.service
  local helper=/usr/local/libexec/git-hub-stale-locks changed=0 dir path tmp want quoted
  root="${root%/}"
  # systemd command arguments need both C-style quoting and literal percent
  # and dollar escapes. Reject control characters rather than writing a unit
  # with an unexpected second directive.
  if [[ "$GIT_HUB_ROOT" != /* || "$GIT_HUB_ROOT" == / || "$GIT_HUB_ROOT" == *[$'\n\r\t']* ]]; then
    fail 'git-hub-stale-locks: git_hub_root must be an absolute directory below /'; return 1
  fi
  quoted="${GIT_HUB_ROOT//\\/\\\\}"; quoted="${quoted//\"/\\\"}"
  quoted="${quoted//%/%%}"; quoted="${quoted//\$/\$\$}"
  want="[Unit]
Description=Recover stale Git transaction locks before hub logins
DefaultDependencies=no
Wants=local-fs.target
After=local-fs.target
Before=basic.target ssh.service ssh.socket systemd-user-sessions.service
Conflicts=shutdown.target
Before=shutdown.target
[Service]
Type=oneshot
RemainAfterExit=yes
SuccessExitStatus=75
TimeoutStartSec=60
ExecStart=$helper \"$quoted\"
StandardOutput=journal
StandardError=journal
[Install]
WantedBy=basic.target ssh.service ssh.socket systemd-user-sessions.service"
  path="$root$helper"
  if [[ ! -L "$path" && -x "$path" ]] && cmp -s "$KIT_DIR/components/git-hub/stale-locks" "$path"; then
    ok 'git-hub-stale-locks helper current'
  else
    warn 'git-hub-stale-locks helper missing or drifted'
    if (( INSTALL )); then
      dir="$(dirname "$path")"
      sudo mkdir -p "$dir" || return 1
      tmp="$(sudo mktemp "$path.tmp.XXXXXX")" || return 1
      sudo install -m 0755 "$KIT_DIR/components/git-hub/stale-locks" "$tmp" && sudo mv -f "$tmp" "$path" \
        || { sudo rm -f "$tmp"; return 1; }
      changed=1
    fi
  fi
  path="$root/etc/systemd/system/$unit"
  if [[ ! -L "$path" && -f "$path" && "$(cat "$path")" == "$want" ]]; then
    ok 'git-hub-stale-locks unit current'
  else
    warn 'git-hub-stale-locks unit missing or drifted'
    if (( INSTALL )); then
      dir="$(dirname "$path")"
      sudo mkdir -p "$dir" || return 1
      tmp="$(sudo mktemp "$path.tmp.XXXXXX")" || return 1
      printf '%s\n' "$want" | sudo tee "$tmp" >/dev/null \
        && sudo chmod 0644 "$tmp" && sudo mv -f "$tmp" "$path" \
        || { sudo rm -f "$tmp"; return 1; }
      changed=1
    fi
  fi
  if (( changed )); then sudo systemctl daemon-reload || return 1; fi
  # An old SSH-only enablement still reports enabled. Reconcile the basic
  # pull-in separately, including an install interrupted after writing the unit.
  if ! systemctl is-enabled -q "$unit" 2>/dev/null \
      || [[ "$(readlink -f "$root/etc/systemd/system/basic.target.wants/$unit")" != "$path" ]]; then
    warn 'git-hub-stale-locks unit not enabled before basic.target'
    (( ! INSTALL )) || sudo systemctl enable "$unit" || return 1
  fi
  return 0
}

# hub_keys_render <pushers file>: authorized_keys content. Every key gets
# `restrict` (no pty, no forwarding); options already on the line are kept.
hub_keys_render() {
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" =~ ^(ssh-|ecdsa-|sk-) ]]; then echo "restrict $line"
    else echo "restrict,$line"; fi
  done < "$1"
}

# hub_git <args>: git as the hub user (sudo -u unless that is us)
hub_git() {
  if [[ "$GIT_HUB_USER" == "$(id -un)" ]]; then git "$@"; else sudo -u "$GIT_HUB_USER" git "$@"; fi
}
hub_as() {
  if [[ "$GIT_HUB_USER" == "$(id -un)" ]]; then "$@"; else sudo -u "$GIT_HUB_USER" "$@"; fi
}

# hub_repo_ensure <name> <owner/repo> <unused>: bare repo + its receive policy
# hub_fail <text>: a hub provisioning step failed -- a [FAIL] line on the terminal
# (quiet mode too) naming the repo and step, and the missing.log record.
hub_fail() { miss "$*"; fail "$*"; }

# hub_released_unmark_all: clear the cutover marker on EVERY bare repo under the
# hub root (listed in git_hub_repos or not: the shared hook covers them all), so
# each one's next hub_repo_ensure purges and re-marks. Fails if it cannot.
hub_released_unmark_all() {
  local dir name v list rc=0
  # The hub user's view (install only): list the *.git entries as it (find
  # includes dot-named ones like .configs.git), and fail on any it can't enter
  # or whose config it can't read. Only a read that exits 0 counts as inspected.
  list="$(hub_as find "$GIT_HUB_ROOT" -mindepth 1 -maxdepth 1 -name '*.git')" \
    || { hub_fail "git-hub: cannot list $GIT_HUB_ROOT to clear hub.releasedCutover"; return 1; }
  while IFS= read -r dir; do
    [[ -n "$dir" ]] || continue
    name="$(basename "$dir" .git)"
    hub_as test -x "$dir" || { hub_fail "git-hub: $name.git: cannot enter it to clear hub.releasedCutover"; rc=1; continue; }
    v="$(hub_git --git-dir="$dir" config --get --default unset hub.releasedCutover)" \
      || { hub_fail "git-hub: $name.git: cannot read its config to clear hub.releasedCutover"; rc=1; continue; }
    [[ "$v" == done ]] || continue
    hub_released_hide "$name" "$dir" || { rc=1; continue; }
    if hub_git --git-dir="$dir" config --unset hub.releasedCutover; then
      log "bare repo $name.git: update hook replaced; released-ref cutover will run again"
    else hub_fail "git-hub: $name.git: clear hub.releasedCutover"; rc=1; fi
  done <<< "$list"
  return "$rc"
}

# hub_receive_quiet: no receive-pack runs as the hub user, waiting up to
# GIT_HUB_CUTOVER_WAIT seconds (default 120). Reads /proc: no sudo.
hub_receive_quiet() {
  local waited=0 max="${GIT_HUB_CUTOVER_WAIT:-120}" rc
  [[ "$max" =~ ^[0-9]+$ ]] || { echo "GIT_HUB_CUTOVER_WAIT='$max' is not a whole number of seconds"; return 2; }
  max=$((10#$max))
  # the process itself (git-shell runs git-receive-pack or git receive-pack), not
  # any command line that merely mentions it. pgrep: 1 = none, 0 = running;
  # anything else (error, pgrep missing) is not "quiet".
  while :; do
    pgrep -u "$GIT_HUB_USER" -f '^(git-receive-pack|git receive-pack)( |$)' >/dev/null; rc=$?
    case $rc in
      1) return 0 ;;
      0) (( waited >= max )) && { echo "a push is still running after ${max}s"; return 1; } ;;
      *) echo "cannot tell whether a push is running (pgrep exit $rc)"; return 2 ;;
    esac
    sleep 1; waited=$((waited + 1))
  done
}

# hub_hook_runs <file>: the hub user (who runs receive-pack) can execute it: the
# target's owner, group or other execute bit, whichever class applies to that
# user. Read from stat and id, so check mode never needs sudo.
hub_hook_runs() {
  local owner group mode bit=8#001
  read -r owner group mode < <(stat -L -c '%U %G %a' "$1" 2>/dev/null) || return 1
  if [[ "$owner" == "$GIT_HUB_USER" ]]; then bit=8#100
  elif id -nG "$GIT_HUB_USER" 2>/dev/null | tr ' ' '\n' | grep -qxF "$group"; then bit=8#010; fi
  (( 8#$mode & bit ))
}

# hub_released_safe <bare>: the update hook (refuses refs/released* pushes) is the
# kit's, in force through core.hooksPath, and receive.hideRefs holds refs/released.
hub_released_safe() {
  [[ "$(git --git-dir="$1" config --get core.hooksPath 2>/dev/null)" == "$GIT_HUB_ROOT/.hooks" ]] \
    && hub_hook_runs "$GIT_HUB_ROOT/.hooks/update" && cmp -s "$KIT_DIR/components/git-hub/update" "$GIT_HUB_ROOT/.hooks/update" \
    && git --git-dir="$1" config --get-all receive.hideRefs 2>/dev/null | grep -qx refs/released
}

# hub_released_hide / hub_released_unhide <name> <bare>: uploadpack.hideRefs=
# refs/released, held whenever the cutover marker isn't done. receive.hideRefs
# hides it from pushers only; this keeps fetches (autopull) from seeing a ref an
# in-flight push landed before the cutover finished. Local reads are unaffected.
hub_released_hide() {
  git --git-dir="$2" config --get-all uploadpack.hideRefs 2>/dev/null | grep -qx refs/released && return 0
  hub_git --git-dir="$2" config --add uploadpack.hideRefs refs/released \
    || { hub_fail "git-hub: $1.git: cannot hide refs/released from fetches"; return 1; }
}
hub_released_unhide() {
  git --git-dir="$2" config --get-all uploadpack.hideRefs 2>/dev/null | grep -qx refs/released || return 0
  hub_git --git-dir="$2" config --unset-all uploadpack.hideRefs '^refs/released$' \
    || { hub_fail "git-hub: $1.git: cannot unhide refs/released"; return 1; }
  log "bare repo $1.git: refs/released served to fetches (cutover done)"
}

# hub_released_purge <name> <bare>: delete every refs/released/* (each logged with its sha).
hub_released_purge() {
  local name="$1" dir="$2" list sha ref
  list="$(git --git-dir="$dir" for-each-ref --format='%(objectname) %(refname)' refs/released)" \
    || { hub_fail "git-hub: $name.git: cannot list refs/released"; return 1; }
  while read -r sha ref; do
    [[ -n "$ref" ]] || continue
    hub_git --git-dir="$dir" update-ref -d "$ref" "$sha" || { hub_fail "git-hub: $name.git: cannot purge $ref"; return 1; }
    log "bare repo $name.git: purged $ref ($sha), set before the guard"
  done <<< "$list"
}

hub_repo_ensure() {
  local name="$1" slug="$2" dir="$GIT_HUB_ROOT/$1.git" k v drift=0
  local -A want=(
    [receive.denyNonFastForwards]=true [receive.denyDeletes]=true [receive.fsckObjects]=true
    [core.hooksPath]="$GIT_HUB_ROOT/.hooks" [core.sharedRepository]=group
    [receive.hideRefs]=refs/released   # git refuses pushes to it; only release writes it
  )
  hub_review_only "$name" || want[hub.upstream]="${GIT_HUB_UPSTREAM_BASE}${slug}.git"
  local follow; follow="$(hub_follow_branch "$name")"
  [[ -z "$follow" ]] || want[hub.followOnly]="$follow"   # the update hook refuses pushers this branch
  [[ " $(conf_get git_hub_mirror '') " != *" $name "* ]] || want[fetch.fsckObjects]=true   # git-hub mirror checks it
  if [[ ! -f "$dir/HEAD" ]]; then
    warn "bare repo $name.git missing ($slug)"
    (( INSTALL )) || return 0
    do_or_say hub_git init -q --bare --shared=group -b main "$dir" || { hub_fail "git-hub: init $name.git"; return 1; }
    hub_released_hide "$name" "$dir" || return 1
  fi
  # Released-ref cutover (components/git-hub.md): the update hook, then the
  # guard, then purge every refs/released/* (pushable before the guard, so not
  # trusted), then the marker. publish_released needs marker AND guard. Any drift
  # clears the marker first, so a run killed mid-repair is redone next install.
  local marker=hub.releasedCutover ref sha list why
  if [[ "$(git --git-dir="$dir" config --get "$marker" 2>/dev/null)" == done ]] && ! hub_released_safe "$dir"; then
    warn "bare repo $name.git: released-ref guard drifted; cutover must run again"
    if (( INSTALL )); then
      hub_released_hide "$name" "$dir" || return 1
      hub_git --git-dir="$dir" config --unset "$marker" || { hub_fail "git-hub: $name.git: clear $marker"; return 1; }
    fi
  fi
  for k in "${!want[@]}"; do
    v="$(git --git-dir="$dir" config --get "$k" 2>/dev/null)"
    [[ "$v" == "${want[$k]}" ]] && continue
    drift=1
    if (( INSTALL )); then hub_git --git-dir="$dir" config "$k" "${want[$k]}" || { hub_fail "git-hub: $name.git: set $k"; return 1; }
    else warn "bare repo $name.git: $k is '${v:-unset}', want '${want[$k]}'"; fi
  done
  if [[ -z "$follow" && -n "$(git --git-dir="$dir" config --get hub.followOnly 2>/dev/null)" ]]; then
    drift=1; warn "bare repo $name.git: hub.followOnly set but $name is not follow-only"
    (( INSTALL )) && { hub_git --git-dir="$dir" config --unset hub.followOnly || { hub_fail "git-hub: $name.git: unset hub.followOnly"; return 1; }; }
  fi
  if [[ -n "$follow" && "$(git --git-dir="$dir" symbolic-ref HEAD 2>/dev/null)" != "refs/heads/$follow" ]]; then
    drift=1; warn "bare repo $name.git: default branch is not $follow"
    (( INSTALL )) && { hub_git --git-dir="$dir" symbolic-ref HEAD "refs/heads/$follow" || { hub_fail "git-hub: $name.git: set HEAD to $follow"; return 1; }; }
  fi
  if [[ "$(git --git-dir="$dir" config --get "$marker" 2>/dev/null)" != done ]]; then
    warn "bare repo $name.git: released-ref cutover not done"
    (( INSTALL )) || return 0
    hub_released_safe "$dir" || { hub_fail "git-hub: $name.git: update hook or receive.hideRefs not in force; released refs left unpublished"; return 1; }
    # Purge, drain, purge again: fetches still see refs/released (hideRefs hides
    # it from pushers only), so a planted ref goes before anything waits; a push
    # already past its hook checks can still land one, so wait for every
    # receive-pack the hub user runs to exit, then purge what landed. New pushes
    # meet the update hook (looked up at update time) and are refused.
    hub_released_hide "$name" "$dir" || return 1
    hub_released_purge "$name" "$dir" || return 1
    why="$(hub_receive_quiet)" || { hub_fail "git-hub: $name.git: $why; cutover not finished, run the install again"; return 1; }
    hub_released_purge "$name" "$dir" || return 1
    list="$(git --git-dir="$dir" for-each-ref refs/released)" && [[ -z "$list" ]] \
      || { hub_fail "git-hub: $name.git: refs/released not empty after purge"; return 1; }
    hub_git --git-dir="$dir" config "$marker" done || { hub_fail "git-hub: $name.git: set $marker"; return 1; }
    log "bare repo $name.git: released-ref cutover done"
  fi
  # Fetches see refs/released only on a repo whose cutover is done (also clears
  # a hide left by a run killed between the marker and here).
  if (( INSTALL )) && [[ "$(git --git-dir="$dir" config --get "$marker" 2>/dev/null)" == done ]]; then
    hub_released_unhide "$name" "$dir" || return 1
  fi
  (( drift && INSTALL )) && log "bare repo $name.git: receive policy set"
  [[ -f "$dir/HEAD" ]] && ok "bare repo $name.git${want[hub.upstream]:+ → ${want[hub.upstream]}}"
}

# hub_hook_ensure: <root>/.hooks/{post-receive,update}, by content. update refuses
# pushes to refs/released*; it is in place before any repo's guard and purge.
hub_hook_ensure() {
  local h src dst
  for h in post-receive update; do
    src="$KIT_DIR/components/git-hub/$h" dst="$GIT_HUB_ROOT/.hooks/$h"
    if hub_hook_runs "$dst" && cmp -s "$src" "$dst"; then ok "$h hook current"; continue; fi
    [[ -e "$dst" ]] && warn "$h hook drifted" || warn "$h hook missing"
    (( INSTALL )) || continue
    # A repo marked done before this hook was replaced could hold a ref pushed
    # while the hook was not the kit's: unmark every repo first, so each one's
    # cutover (purge) runs again after the new hook is in place.
    if [[ "$h" == update ]]; then hub_released_unmark_all || return 1; fi
    hub_as mkdir -p "$GIT_HUB_ROOT/.hooks" "$GIT_HUB_ROOT/log" \
      || { hub_fail "git-hub: cannot create $GIT_HUB_ROOT/.hooks or $GIT_HUB_ROOT/log"; return 1; }
    # read as us (the hub user may not reach the kit's checkout), owned by the hub user
    if [[ "$GIT_HUB_USER" == "$(id -un)" ]]; then install -m 0755 "$src" "$dst"
    else sudo install -m 0755 -o "$GIT_HUB_USER" -g "$GIT_HUB_USER" "$src" "$dst"; fi || { hub_fail "git-hub: cannot write $dst"; return 1; }
    log "wrote $dst"
  done
}

# hub_keys_ensure <pushers file>: <root>/.ssh/authorized_keys, by content.
# Root-owned, so a push can never rewrite who may push.
hub_keys_ensure() {
  local pushers="$1" ak="$GIT_HUB_ROOT/.ssh/authorized_keys" want
  if [[ -z "$pushers" || ! -r "$pushers" ]]; then
    warn "git_hub_pushers '${pushers:-unset}' not readable — nobody can push"
    miss "git-hub: pushers file missing (one public key per line)"; return 0
  fi
  want="$(hub_keys_render "$pushers")"
  if [[ -f "$ak" && "$(cat "$ak")" == "$want" ]]; then
    ok "pushers: $(grep -c . <<<"$want") key(s), each restricted"; return 0
  fi
  [[ -f "$ak" ]] && warn "authorized_keys drifted from $pushers" || warn "authorized_keys missing ($pushers)"
  (( INSTALL )) || return 0
  sudo mkdir -p "$GIT_HUB_ROOT/.ssh"
  printf '%s\n' "$want" | sudo tee "$ak" >/dev/null
  sudo chown root:root "$GIT_HUB_ROOT/.ssh" "$ak"; sudo chmod 755 "$GIT_HUB_ROOT/.ssh"; sudo chmod 644 "$ak"
  log "wrote $ak from $pushers"
}

# hub_token_check: each forward token's expiry, read from <token>.expires (one
# YYYY-MM-DD line, not secret; GitHub sets the date when the token is made).
# The default stem and every owner token beside it (<stem>.<owner>.cred).
# Warns git_hub_token_warn_days ahead, so a forward never first fails on the day.
hub_token_check() {
  local e forwarding=0 stem
  for e in $GIT_HUB_REPOS; do
    e="${e%%:*}"; hub_review_only "${e##*/}" || forwarding=1
  done
  (( forwarding )) || return 0
  hub_token_check_one "$GIT_HUB_TOKEN_FILE" ""
  for stem in "$GIT_HUB_TOKEN_FILE".*.cred; do
    [[ -e "$stem" ]] || continue
    stem="${stem%.cred}"; hub_token_check_one "$stem" "${stem##*.}"
  done
}
hub_token_check_one() {  # <stem> <owner, empty for the default>
  local tok="$1" exp="$1.expires" what="git-hub forward token${2:+ ($2)}" d days fix
  # an owner token is only ever sealed; the plaintext stem is the default's legacy form
  if [[ -n "$2" ]]; then fix="run git-hub token-set $2"
  else fix="run git-hub token-set for a sealed token, or replace ${tok/#$HOME/\~} and update ${exp/#$HOME/\~}"; fi
  local warn_days; warn_days="$(conf_get git_hub_token_warn_days 21)"
  [[ -s "$tok" || -e "$tok.cred" ]] || return 0
  if [[ ! -s "$exp" ]]; then
    warn "$what: expiry unknown — write its expiry date (YYYY-MM-DD, from GitHub's token page) to ${exp/#$HOME/\~}"
    return 0
  fi
  d="$(head -1 "$exp")"
  if [[ ! "$d" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || ! date -u -d "$d" +%s >/dev/null 2>&1; then
    warn "$what: ${exp/#$HOME/\~} is not a date (want one YYYY-MM-DD line; contents not shown, they may be secret)"; return 0
  fi
  # both as UTC midnights: local midnights straddling DST are 23 or 25 h apart
  days=$(( ($(date -u -d "$d" +%s) - $(date -u -d "$(date +%F)" +%s)) / 86400 ))
  if (( days < 0 )); then
    warn "$what EXPIRED $d ($(( -days )) days ago) — forwards to GitHub fail while it stays. Make a new token (fine-grained, Contents read/write), $fix"
  elif (( days <= warn_days )); then
    warn "$what expires $d ($days days) — make a new token (fine-grained, Contents read/write), $fix"
  else
    ok "$what valid until $d ($days days)"
  fi
}

# hub_user_ensure: system user, git-shell login, home = root; the human in its group
hub_user_ensure() {
  local shell; shell="$(command -v git-shell || echo /usr/bin/git-shell)"
  if ! getent passwd "$GIT_HUB_USER" >/dev/null; then
    warn "hub user $GIT_HUB_USER missing"
    do_or_say sudo useradd --system --user-group --home-dir "$GIT_HUB_ROOT" --create-home --shell "$shell" "$GIT_HUB_USER"
  elif [[ "$(getent passwd "$GIT_HUB_USER" | cut -d: -f7)" != "$shell" ]]; then
    warn "hub user $GIT_HUB_USER login shell is not git-shell"
    [[ "$GIT_HUB_USER" == "$(id -un)" ]] || do_or_say sudo usermod -s "$shell" "$GIT_HUB_USER"
  else
    ok "hub user $GIT_HUB_USER: git-shell, home $GIT_HUB_ROOT"
  fi
  [[ "$GIT_HUB_USER" == "$(id -un)" ]] && return 0
  if id -nG "$USER" 2>/dev/null | tr ' ' '\n' | grep -qx "$GIT_HUB_USER"; then
    ok "$USER reads the hub (group $GIT_HUB_USER)"
  else
    warn "$USER is not in group $GIT_HUB_USER — git-hub status/forward/stage can't read the repos"
    do_or_say sudo usermod -aG "$GIT_HUB_USER" "$USER" && hint "takes effect at next login (git-hub uses sg or sudo -g meanwhile)"
  fi
}

# ------------------------------------------------------------------ client side
# Same routing for workers and workstations, independent of server/relay flags.
hub_client_ensure() {
  local host GIT_HUB_CLIENT_READY=1; host="$(conf_get git_hub '')"
  section "git hub ($MODE)"
  if [[ -z "$host" ]]; then
    ok "git hub: off (git_hub unset) — remotes left as they are"
    return 0
  fi
  hub_alias_ensure "$host" || {
    fail "git hub client: alias setup failed; fix the warning above and retry install"
    return 1
  }
  if ! hub_client_config_check "$host"; then
    GIT_HUB_CLIENT_READY=0
    (( INSTALL )) && return 1
  fi
  [[ -z "$GIT_HUB_REPOS" ]] && warn "git hub: git_hub_repos empty — no clone routes through $host"
  # Check still lists origin drift, but never probes an invalid effective alias.
  hub_each hub_remote_ensure && (( GIT_HUB_CLIENT_READY ))
}

# Validate the effective settings against the same content that install writes.
# OpenSSH keeps first matches for scalar settings; IdentityFile is additive.
hub_client_config_check() {
  local effective key value identity_found=0 drift=0
  local -A want=() have=()
  if ! effective="$(ssh -G git-hub 2>/dev/null)"; then
    warn "git hub: effective SSH settings unavailable; fix ~/.ssh/config, then retry"
    fail "git hub client: SSH configuration is unusable; remotes unchanged"
    return 1
  fi
  if [[ -z "${effective//[[:space:]]/}" ]]; then
    fail "git hub client: ssh -G git-hub returned no settings; fix SSH configuration or command, then retry; remotes unchanged"
    return 1
  fi
  while read -r key value; do
    [[ -z "$key" || "$key" == '#' || "$key" == Host ]] && continue
    want["${key,,}"]="$value"
  done < <(hub_alias_want "$1")
  while read -r key value; do
    [[ -n "$key" ]] || continue
    if [[ "$key" == identityfile ]]; then
      [[ "$value" != '~/'* ]] || value="$HOME/${value#\~/}"
      [[ "$value" != "${want[identityfile]}" ]] || identity_found=1
    else have["$key"]="$value"; fi
  done <<< "$effective"
  for key in "${!want[@]}"; do
    if [[ "$key" == identityfile ]]; then
      (( identity_found )) && continue
      warn "git hub: effective git-hub identityfile lacks ${want[$key]}; fix ~/.ssh/config, then retry"
    else
      [[ "${have[$key]:-}" == "${want[$key]}" ]] && continue
      warn "git hub: effective git-hub $key is ${have[$key]:-unavailable}, want ${want[$key]}; fix earlier Host/Match/Include settings in ~/.ssh/config, then retry"
    fi
    drift=1
  done
  if (( drift )); then
    fail "git hub client: SSH configuration is unusable; remotes unchanged"
    return 1
  fi
  return 0
}

GIT_HUB_KEY="$HOME/.ssh/git_hub"
# Keep the original marker so existing managed blocks reconcile in place.
_HUB_BEGIN="# >>> setup-kit git-hub (03-headless; edit git_hub= in the host conf, not this block)"
_HUB_END="# <<< setup-kit git-hub"

# hub_alias_want <host>: the managed ~/.ssh/config block
hub_alias_want() {
  printf '%s\nHost git-hub\n  HostName %s\n  User %s\n  IdentityFile %s\n  IdentitiesOnly yes\n  IdentityAgent none\n  StrictHostKeyChecking accept-new\n%s\n' \
    "$_HUB_BEGIN" "$1" "$GIT_HUB_USER" "$GIT_HUB_KEY" "$_HUB_END"
}
# hub_alias_ensure <host>: key + block, by content; replaces the block in place
hub_alias_ensure() {
  local host="$1" cfg="$HOME/.ssh/config" want
  if [[ -f "$GIT_HUB_KEY" ]]; then ok "git hub key ${GIT_HUB_KEY/#$HOME/\~}"
  else
    warn "git hub key ${GIT_HUB_KEY/#$HOME/\~} missing"
    if (( INSTALL )); then
      mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh" || return 1
      do_or_say ssh-keygen -q -t ed25519 -N '' -C "git-hub:$(hostname)" -f "$GIT_HUB_KEY" || return 1
    fi
  fi
  [[ -f "$GIT_HUB_KEY.pub" ]] && hint "hub pushers file needs: $(cat "$GIT_HUB_KEY.pub")"
  want="$(hub_alias_want "$host")"
  hub_block_ensure "$cfg" "$_HUB_BEGIN" "$_HUB_END" "$want" "git-hub alias → $host"
}

# hub_remote_ensure <name> <owner/repo> <clone>: origin → git-hub:<name>.git,
# the previous origin kept as `github`. Then probe the hub through it.
hub_remote_ensure() {
  local name="$1" slug="$2" clone="$3" want="git-hub:$1.git" cur
  if [[ ! -e "$clone/.git" && "$clone" == "$KIT_DIR" ]]; then
    ok "git hub: $name is a setup-kit archive — no git metadata or remote to route"; return 0
  fi
  if [[ ! -e "$clone/.git" ]]; then
    warn "git hub: $slug has no clone at ${clone/#$HOME/\~} — nothing to re-point"; return 0
  fi
  cur="$(git -C "$clone" remote get-url origin 2>/dev/null)"
  if [[ "$cur" != "$want" ]]; then
    warn "git hub: $name origin is ${cur:-unset}, want $want"
    (( INSTALL )) || return 0
    if [[ -n "$cur" ]] && ! git -C "$clone" remote get-url github >/dev/null 2>&1; then
      git -C "$clone" remote add github "$cur"
    fi
    if [[ -n "$cur" ]]; then git -C "$clone" remote set-url origin "$want"
    else git -C "$clone" remote add origin "$want"; fi
    log "$name: origin → $want (was ${cur:-unset}; kept as remote github)"
  fi
  (( ${GIT_HUB_CLIENT_READY:-1} )) || return 0
  local ssh_command="${GIT_SSH_COMMAND:-ssh}" ssh_program probe_error
  if (( ! INSTALL )); then
    # SSH keeps the first command-line value, ahead of both caller options and config.
    ssh_program="${ssh_command%%[[:space:]]*}"
    ssh_command="$ssh_program -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ControlPath=none -o ControlMaster=no -o PermitLocalCommand=no${ssh_command#"$ssh_program"}"
  fi
  if probe_error="$(LC_ALL=C GIT_SSH_COMMAND="$ssh_command" hub_network_git 20 -C "$clone" ls-remote origin 2>&1 >/dev/null)"; then
    ok "$name: origin is the hub ($want)"
  elif (( ! INSTALL )) && grep -Eq '^No .* host key is known for .* and you have requested strict checking[.]' <<< "$probe_error"; then
    warn "git hub: $name — host key not yet trusted; install accepts it"
  else
    warn "git hub: $name — the hub does not answer for $want (key not in its pushers, repo missing, or unreachable)"
    miss "git-hub: $name unreachable through git-hub"
  fi
}

# hub_release_units_ensure: user units that run `git-hub release` whenever the
# hub receives a push (a path unit on the receive log), with a timer as a
# backstop for a missed event. Written by content; install enables them.
hub_release_units_ensure() {
  local ud="$HOME/.config/systemd/user" drift=0 u want
  declare -A units=(
    [git-hub-release.service]="[Unit]
Description=git-hub release: forward content, open reviews for code, on hub main moving
[Service]
Type=oneshot
TimeoutStartSec=30min
Environment=PATH=%h/.local/bin:%h/bin:%h/.bun/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=%h/.local/bin/git-hub release"
    [git-hub-release.path]="[Unit]
Description=git-hub release on every push the hub receives
[Path]
PathChanged=$GIT_HUB_ROOT/log/receive.jsonl
Unit=git-hub-release.service
[Install]
WantedBy=default.target"
    [git-hub-release.timer]="[Unit]
Description=git-hub release backstop, for a push whose event was missed
[Timer]
OnBootSec=5min
OnUnitActiveSec=30min
Unit=git-hub-release.service
[Install]
WantedBy=timers.target"
  )
  for u in "${!units[@]}"; do
    want="${units[$u]}"
    [[ -f "$ud/$u" && "$(cat "$ud/$u")" == "$want" ]] && continue
    drift=1; warn "$u missing or drifted"
    (( INSTALL )) && { mkdir -p "$ud"; printf '%s\n' "$want" > "$ud/$u.tmp" && mv -f "$ud/$u.tmp" "$ud/$u"; log "wrote $ud/$u"; }
  done
  (( drift && INSTALL )) && systemctl --user daemon-reload
  # enablement is its own state: an install that died after writing the files
  # would otherwise read "current" forever and never start them
  for u in git-hub-release.path git-hub-release.timer; do
    systemctl --user is-enabled -q "$u" 2>/dev/null && systemctl --user is-active -q "$u" 2>/dev/null && continue
    drift=1; warn "$u not enabled and running"
    (( INSTALL )) && systemctl --user enable --now "$u" && log "$u: enabled"
  done
  # user units run only while the user manager does: without linger they stop at
  # logout and never start at boot, and the pushes come in as the hub user
  if [[ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" != yes ]]; then
    drift=1; warn "linger off for $USER: git-hub-release stops at logout and never starts at boot"
    (( INSTALL )) && loginctl enable-linger "$USER" && log "linger enabled for $USER"
  fi
  (( drift )) || ok "git-hub-release units current (reviews go to $(conf_get git_hub_review_thread 'nowhere: git_hub_review_thread unset'))"
}

# Replace one marked block, preserving every unrelated line. Temp and rename
# are beside the target, so readers never see a partial authorized_keys/config.
hub_block_ensure() (  # <file> <begin> <end> <content> <label>
  local file="$1" begin="$2" end="$3" content="$4" label="$5" have tmp lockfd resolved
  # Other SSH block writers use the same stable sidecar. This subshell keeps
  # the lock from before the first read through rename, releasing every return.
  if (( INSTALL )); then
    umask 077
    mkdir -p "$(dirname "$file")" && chmod 700 "$(dirname "$file")" || return 1
    exec {lockfd}>>"$file.lock" || { warn "$label: cannot open $file.lock; fix permissions and retry" >&2; return 1; }
    flock -x -w 30 "$lockfd" || { warn "$label: timed out waiting for $file.lock; retry install" >&2; return 1; }
  fi
  # Lock the public path before resolving it, so all config writers share the
  # same sidecar. Rename beside the resolved target, leaving the link intact.
  if [[ -L "$file" ]]; then
    if ! resolved="$(readlink -f -- "$file")" || [[ ! -f "$resolved" || ! -r "$resolved" ]]; then
      warn "$label: symlink target unavailable; fix $file and retry install" >&2
      return 1
    fi
    file="$resolved"
  fi
  have="$(sed -n "\|^$begin\$|,\|^$end\$|p" "$file" 2>/dev/null)"
  [[ "$have" == "$content" ]] && { ok "$label current"; return 0; }
  warn "$label missing or drifted"
  (( INSTALL )) || return 0
  tmp="$(mktemp "$file.tmp.XXXXXX")" || return 1
  # Read content on a separate fd; awk -v would reinterpret backslashes in keys/options.
  if [[ -f "$file" ]]; then
    awk -v b="$begin" -v e="$end" '
      BEGIN { while ((getline l < "/dev/fd/3") > 0) block=block l ORS }
      $0==b { if (!done) printf "%s",block; done=1; skip=1; next }
      $0==e {skip=0; next}
      !skip {print}
      END {if (!done) printf "%s",block}
    ' "$file" 3< <(printf '%s\n' "$content") > "$tmp" || { rm -f "$tmp"; return 1; }
  else printf '%s\n' "$content" > "$tmp"; fi
  chmod 600 "$tmp" && mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
  log "$label reconciled"
)

hub_reviewers_ensure() {
  local reviewers; reviewers="$(conf_get git_hub_reviewers '' | sed "s|^~|$HOME|")"
  [[ -n "$reviewers" ]] || return 0
  [[ "$reviewers" == /* ]] || reviewers="$(dirname "$(readlink -f "$HOST_CONF")")/$reviewers"
  [[ -r "$reviewers" ]] || { warn "git_hub_reviewers unreadable; restore the configured public-key file"; return 1; }
  local begin='# >>> setup-kit git-hub reviewers' end='# <<< setup-kit git-hub reviewers' line want
  local cli="$KIT_DIR/components/git-hub/git-hub"
  # authorized_keys command quoting must remain one forced command.
  [[ "$cli" != *[\"\\$'\n\r']* ]] || { warn "git-hub path cannot be quoted for a forced command"; return 1; }
  want="$begin"
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" =~ ^(ssh-|ecdsa-|sk-) ]]; then
      want+=$'\n'"restrict,command=\"$cli gate\" $line"
    else
      # Do not allow a supplied key option to replace the forced command.
      [[ "$line" != *command=* ]] || { warn "reviewer key has a command option; remove it"; return 1; }
      want+=$'\n'"restrict,command=\"$cli gate\",$line"
    fi
  done < "$reviewers"
  want+=$'\n'"$end"
  hub_block_ensure "$HOME/.ssh/authorized_keys" "$begin" "$end" "$want" 'git-hub reviewers'
}

hub_cli_ensure() {
  local link="$HOME/.local/bin/git-hub"
  [[ "$(readlink -f "$link" 2>/dev/null)" == "$KIT_DIR/components/git-hub/git-hub" ]] && return 0
  warn "git-hub CLI missing or drifted"
  (( INSTALL )) || return 0
  mkdir -p "$(dirname "$link")"; ln -sfn "$KIT_DIR/components/git-hub/git-hub" "$link"
}

hub_gate_ensure() {
  local host; host="$(conf_get git_hub_gate '')"; [[ -n "$host" ]] || return 0
  local key="$HOME/.ssh/git_hub_gate" user want
  user="$(conf_get git_hub_gate_user control)"
  if [[ ! -f "$key" ]]; then
    warn 'git-hub gate key missing'
    if (( INSTALL )); then
      mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
      ssh-keygen -q -t ed25519 -N '' -C "git-hub-gate:$(hostname)" -f "$key" || return 1
    fi
  fi
  [[ ! -f "$key.pub" ]] || hint "hub reviewers file needs: $(cat "$key.pub")"
  local begin='# >>> setup-kit git-hub gate' end='# <<< setup-kit git-hub gate'
  want="$begin
Host git-hub-gate
  HostName $host
  User $user
  IdentityFile $key
  IdentitiesOnly yes
  IdentityAgent none
  StrictHostKeyChecking accept-new
$end"
  hub_block_ensure "$HOME/.ssh/config" "$begin" "$end" "$want" 'git-hub gate alias' || return 1
  hub_cli_ensure
  hub_relay_units_ensure
}

# hub_mirror_units_ensure: `git-hub mirror` every 15 minutes while git_hub_mirror names a repo; off otherwise.
hub_mirror_units_ensure() {
  local ud="$HOME/.config/systemd/user" u want drift=0
  if [[ -z "$(conf_get git_hub_mirror '')" ]]; then
    if systemctl --user is-enabled -q git-hub-mirror.timer 2>/dev/null || systemctl --user is-active -q git-hub-mirror.timer 2>/dev/null; then
      warn 'drift: git-hub-mirror.timer enabled or running with no git_hub_mirror'
      if (( INSTALL )); then systemctl --user disable --now git-hub-mirror.timer || return 1; log 'git-hub-mirror.timer disabled and stopped'; fi
    fi
    return 0
  fi
  local -A units=(
    [git-hub-mirror.service]='[Unit]
Description=git-hub mirror: GitHub -> hub for git_hub_mirror repos (create or fast-forward only)
[Service]
Type=oneshot
TimeoutStartSec=20min
Environment=PATH=%h/.local/bin:%h/bin:%h/.bun/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=%h/.local/bin/git-hub mirror'
    [git-hub-mirror.timer]='[Unit]
Description=git-hub mirror every 15 minutes
[Timer]
OnBootSec=3min
OnUnitActiveSec=15min
Unit=git-hub-mirror.service
[Install]
WantedBy=timers.target'
  )
  for u in "${!units[@]}"; do
    want="${units[$u]}"
    [[ -f "$ud/$u" && "$(cat "$ud/$u")" == "$want" ]] && continue
    drift=1; warn "$u missing or drifted"
    if (( INSTALL )); then mkdir -p "$ud"; printf '%s\n' "$want" > "$ud/$u.tmp" && mv -f "$ud/$u.tmp" "$ud/$u" || return 1; fi
  done
  if (( drift && INSTALL )); then systemctl --user daemon-reload || { hub_fail "git-hub: daemon-reload for git-hub-mirror"; return 1; }; fi
  if ! systemctl --user is-enabled -q git-hub-mirror.timer 2>/dev/null || ! systemctl --user is-active -q git-hub-mirror.timer 2>/dev/null; then
    warn 'git-hub-mirror.timer not enabled and running'
    (( INSTALL )) || return 0
    systemctl --user enable --now git-hub-mirror.timer && systemctl --user is-active -q git-hub-mirror.timer \
      || { hub_fail "git-hub: git-hub-mirror.timer did not start"; return 1; }
  fi
  ok "git-hub-mirror units current ($(conf_get git_hub_mirror ''))"
  return 0
}

hub_relay_units_ensure() {
  local ud="$HOME/.config/systemd/user" u want drift=0
  if [[ -z "$(conf_get git_hub_review_thread '')" ]]; then
    ok 'relay off: no git_hub_review_thread'
    if systemctl --user is-enabled -q git-hub-relay.timer 2>/dev/null \
        || systemctl --user is-active -q git-hub-relay.timer 2>/dev/null; then
      warn 'drift: git-hub-relay.timer enabled or running with no git_hub_review_thread'
      if (( INSTALL )); then
        systemctl --user disable --now git-hub-relay.timer || return 1
        log 'git-hub-relay.timer disabled and stopped'
      fi
    fi
    return 0
  fi
  local -A units=(
    [git-hub-relay.service]='[Unit]
Description=Relay git-hub review requests into the standing review thread
[Service]
Type=oneshot
TimeoutStartSec=5min
Environment=PATH=%h/.local/bin:%h/bin:%h/.bun/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=%h/.local/bin/git-hub relay'
    [git-hub-relay.timer]='[Unit]
Description=Retry remote git-hub review delivery
[Timer]
OnBootSec=2min
OnUnitActiveSec=2min
Unit=git-hub-relay.service
[Install]
WantedBy=timers.target'
  )
  for u in "${!units[@]}"; do
    want="${units[$u]}"
    [[ -f "$ud/$u" && "$(cat "$ud/$u")" == "$want" ]] && continue
    drift=1; warn "$u missing or drifted"
    if (( INSTALL )); then
      mkdir -p "$ud"
      printf '%s\n' "$want" > "$ud/$u.tmp" && mv -f "$ud/$u.tmp" "$ud/$u" || return 1
    fi
  done
  (( drift && INSTALL )) && systemctl --user daemon-reload
  if ! systemctl --user is-enabled -q git-hub-relay.timer 2>/dev/null || ! systemctl --user is-active -q git-hub-relay.timer 2>/dev/null; then
    warn 'git-hub-relay.timer not enabled and running'
    (( INSTALL )) && systemctl --user enable --now git-hub-relay.timer
  fi
  if [[ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" != yes ]]; then
    warn "linger off for $USER: relay stops at logout"
    (( INSTALL )) && loginctl enable-linger "$USER"
  fi
  return 0
}

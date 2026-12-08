#!/bin/bash
# Keep $GIT_HOME/.configs at what is released (components/configs-autopull.md).
# Sourced by phase 07 after hub client routing. Also runs alone, so a box can
# install just this component without converging the rest of phase 07:
#   bash components/configs-autopull.sh check|install
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  SCRIPT_NAME="configs-autopull"
  source "$(dirname "$0")/../lib.sh"
  require_user
  init_mode "${1:-}"
fi

configs_autopull_ensure() {
  local want units="$HOME/.config/systemd/user" bin="$HOME/.local/lib/setup-kit/configs-autopull"
  local repo="${GIT_HOME:-$(dirname "$KIT_DIR")}/.configs" src remote url ref reload=0
  want=$(conf_get component_configs_autopull no)
  if [[ "$want" != yes ]]; then
    if [[ -e "$units/configs-autopull.timer" ]] \
       && { systemctl --user is-enabled --quiet configs-autopull.timer 2>/dev/null \
            || systemctl --user is-active --quiet configs-autopull.timer 2>/dev/null; }; then
      warn "configs-autopull: off ($want) but its timer is enabled or running"
      do_or_say systemctl --user disable --now configs-autopull.timer
    else
      ok "configs-autopull: opt-in, currently '$want' (flip component_configs_autopull=yes on a hub client)"
    fi
    return 0
  fi
  section "configs-autopull ($MODE) — components/configs-autopull.md"
  # Release source: the hub's published released ref (no GitHub credential on
  # the box), or GitHub's master over the box's .configs deploy key.
  src=$(conf_get configs_autopull_source hub)
  case "$src" in
    hub)    remote=origin url="git-hub:.configs.git" ref=refs/released/master ;;
    github) remote=github url="$(conf_get configs_repo '')" ref=refs/heads/master
            [[ -n "$url" ]] || { warn "configs-autopull: source github needs configs_repo"; return 1; } ;;
    *)      warn "configs-autopull: configs_autopull_source=$src is not hub|github"; return 1 ;;
  esac
  source "$KIT_DIR/components/memory-common.sh"
  if [[ ! -d "$repo/.git" ]]; then
    warn "configs-autopull: no .configs checkout at $repo"
  else
    [[ "$(git -C "$repo" remote get-url --all "$remote" 2>/dev/null)" == "$url" ]] \
      || warn "configs-autopull: $repo remote $remote is not exactly the release source; every run will refuse"
  fi
  memory_write "$bin" "$(cat "$KIT_DIR/components/configs-autopull")" user 'configs-autopull script'
  if [[ ! -x "$bin" ]]; then do_or_say chmod +x "$bin"; fi
  memory_write "$units/configs-autopull.service" "[Unit]
Description=Fast-forward .configs to what is released; fails on a checkout it must not touch
[Service]
Type=oneshot
TimeoutStartSec=5min
Nice=10
Environment=PATH=/usr/bin:/bin
ExecStart=%h/.local/lib/setup-kit/configs-autopull $repo $remote $url $ref" user 'configs-autopull service'
  (( MEM_CHANGED )) && reload=1
  memory_write "$units/configs-autopull.timer" $'[Unit]\nDescription=Fast-forward .configs to what is released, every 15 minutes\n[Timer]\nOnBootSec=3min\nOnUnitActiveSec=15min\n[Install]\nWantedBy=timers.target' user 'configs-autopull timer'
  (( MEM_CHANGED )) && reload=1
  if (( reload )); then do_or_say systemctl --user daemon-reload || return 1; fi
  if ! systemctl --user is-enabled --quiet configs-autopull.timer || ! systemctl --user is-active --quiet configs-autopull.timer; then
    warn 'configs-autopull timer not enabled and running'
    do_or_say systemctl --user enable --now configs-autopull.timer
  fi
  if systemctl --user is-failed --quiet configs-autopull.service; then
    warn "configs-autopull refused its last run: journalctl --user -u configs-autopull -n 5"
  fi
  return 0
}
configs_autopull_ensure

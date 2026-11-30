#!/bin/bash
# Keep $GIT_HOME/.configs current from the hub (components/configs-autopull.md).
# Sourced by phase 07 after hub client routing.
AUTOPULL_WANT=$(conf_get component_configs_autopull no)
if [[ "$AUTOPULL_WANT" != yes ]]; then
  ok "configs-autopull: opt-in, currently '$AUTOPULL_WANT' (flip component_configs_autopull=yes on a hub client)"
  return 0
fi
section "configs-autopull ($MODE) — components/configs-autopull.md"
source "$KIT_DIR/components/memory-common.sh"
AUTOPULL_REPO="${GIT_HOME:-$(dirname "$KIT_DIR")}/.configs"
AUTOPULL_BIN="$HOME/.local/lib/setup-kit/configs-autopull"
AUTOPULL_UNITS="$HOME/.config/systemd/user"
if [[ ! -d "$AUTOPULL_REPO/.git" ]]; then
  warn "configs-autopull: no .configs checkout at $AUTOPULL_REPO"
elif [[ "$(git -C "$AUTOPULL_REPO" remote get-url --all origin 2>/dev/null)" != git-hub:.configs.git ]]; then
  warn "configs-autopull: $AUTOPULL_REPO origin is not exactly git-hub:.configs.git (set git_hub= first); every run will refuse"
fi
AUTOPULL_RELOAD=0
memory_write "$AUTOPULL_BIN" "$(cat "$KIT_DIR/components/configs-autopull")" user 'configs-autopull script'
if [[ ! -x "$AUTOPULL_BIN" ]]; then do_or_say chmod +x "$AUTOPULL_BIN"; fi
memory_write "$AUTOPULL_UNITS/configs-autopull.service" "[Unit]
Description=Fast-forward .configs from the hub; fails on a checkout it must not touch
[Service]
Type=oneshot
TimeoutStartSec=5min
Nice=10
ExecStart=%h/.local/lib/setup-kit/configs-autopull $AUTOPULL_REPO" user 'configs-autopull service'
(( MEM_CHANGED )) && AUTOPULL_RELOAD=1
memory_write "$AUTOPULL_UNITS/configs-autopull.timer" $'[Unit]\nDescription=Fast-forward .configs from the hub every 15 minutes\n[Timer]\nOnBootSec=3min\nOnUnitActiveSec=15min\n[Install]\nWantedBy=timers.target' user 'configs-autopull timer'
(( MEM_CHANGED )) && AUTOPULL_RELOAD=1
if (( AUTOPULL_RELOAD )); then do_or_say systemctl --user daemon-reload; fi
if ! systemctl --user is-enabled --quiet configs-autopull.timer || ! systemctl --user is-active --quiet configs-autopull.timer; then
  warn 'configs-autopull timer not enabled and running'
  do_or_say systemctl --user enable --now configs-autopull.timer
fi
if systemctl --user is-failed --quiet configs-autopull.service; then
  warn "configs-autopull refused its last run: journalctl --user -u configs-autopull -n 5"
fi

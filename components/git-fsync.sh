#!/bin/bash
# System policy covers user clones and bare repos alike. Keep unrelated keys.
section "git fsync ($MODE)"
git_fsync_changed=0; git_fsync_failed=0

git_fsync_check() {
  local label="$1" repo="$2" bare="${3:-}" key want out origin val
  for key in core.fsync core.fsyncMethod; do
    want=fsync; [[ "$key" != core.fsync ]] || want=committed
    if [[ -n "$bare" ]]; then
      out="$(env -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS GIT_CONFIG_GLOBAL=/dev/null XDG_CONFIG_HOME=/dev/null \
        git --git-dir="$repo" config --includes --show-origin --get "$key" 2>/dev/null || true)"
    else
      out="$(git --git-dir="$repo" config --includes --show-origin --get "$key" 2>/dev/null || true)"
    fi
    IFS=$'\t' read -r origin val <<< "$out"
    if [[ "$key" == core.fsync && "$val" =~ ^(committed|added|all)$ ]] \
        || [[ "$key" == core.fsyncMethod && "$val" == fsync ]]; then
      ok "git fsync: $label $key=$val from $origin"
    else
      fail "git fsync: $label $key lacks required durability from ${origin:-unavailable}; set $key=$want there"
      git_fsync_failed=1
    fi
  done
}

for git_fsync_pair in core.fsync=committed core.fsyncMethod=fsync; do
  git_fsync_key="${git_fsync_pair%%=*}"; git_fsync_want="${git_fsync_pair#*=}"
  if [[ "$(git --git-dir=/dev/null config --system --includes --get "$git_fsync_key" 2>/dev/null)" == "$git_fsync_want" ]]; then
    continue
  fi
  git_fsync_changed=1
  warn "git fsync: system $git_fsync_key missing or different; want $git_fsync_want"
  if do_or_say sudo git config --system --replace-all "$git_fsync_key" "$git_fsync_want" \
      && { (( ! INSTALL )) || [[ "$(git --git-dir=/dev/null config --system --includes --get "$git_fsync_key" 2>/dev/null)" == "$git_fsync_want" ]]; }; then
    :
  else
    fail "git fsync: cannot set system $git_fsync_key; rerun install with working sudo"
    miss "git fsync: system $git_fsync_key not reconciled (components/git-fsync.md)"
    git_fsync_failed=1
  fi
done

git_fsync_check 'invoking user' /dev/null
if [[ "$(conf_get component_git_hub no)" == yes ]]; then
  git_fsync_root="$(conf_get git_hub_root /srv/git)"
  for git_fsync_entry in $(conf_get git_hub_repos ''); do
    git_fsync_slug="${git_fsync_entry%%:*}"; git_fsync_name="${git_fsync_slug##*/}"
    git_fsync_repo="$git_fsync_root/$git_fsync_name.git"
    if [[ -f "$git_fsync_repo/HEAD" ]]; then
      git_fsync_check "hub $git_fsync_name.git" "$git_fsync_repo" bare
    else
      warn "git fsync: hub $git_fsync_name.git not initialized; effective settings not checked"
    fi
  done
fi

if (( git_fsync_failed )); then
  return 1
elif (( ! git_fsync_changed )); then
  ok "git fsync: system settings already correct; nothing to change"
elif (( INSTALL )); then
  ok "git fsync: system settings reconciled"
fi

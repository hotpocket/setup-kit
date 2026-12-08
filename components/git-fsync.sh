#!/bin/bash
# System policy covers user clones and bare repos alike. Keep unrelated keys.
section "git fsync ($MODE)"
git_fsync_changed=0; git_fsync_failed=0

git_fsync_writer_query() {
  local repo="$1" key="$2"
  [[ "$git_fsync_uid" =~ ^[0-9]+$ && "$git_fsync_home" == /* ]] || return 77
  local -a probe=(env -i "HOME=$git_fsync_home" "XDG_CONFIG_HOME=$git_fsync_home/.config" "PATH=$PATH" /bin/sh -c '
    uid=$1; shift
    [ "$(id -u)" = "$uid" ] || exit 77
    for d in "$HOME" "$HOME/.config" "$HOME/.config/git"; do
      [ "$d" != "$HOME" ] && [ ! -e "$d" ] || { [ -d "$d" ] && [ -r "$d" ] && [ -x "$d" ]; } || exit 77
    done
    for f in "$HOME/.gitconfig" "$HOME/.config/git/config"; do
      [ ! -e "$f" ] || [ -r "$f" ] || exit 77
    done
    exec "$@"
  ' kit-fsync "$git_fsync_uid" git --git-dir="$repo" config --null --includes --show-origin --get "$key")
  [[ "$git_fsync_uid" == "$(id -u)" ]] || probe=(sudo -n -H -u "$git_fsync_writer" -- "${probe[@]}")
  "${probe[@]}" 2>/dev/null
}

git_fsync_check() {
  local label="$1" repo="$2" writer="${3:-}" key want origin val
  local -a record
  for key in core.fsync core.fsyncMethod; do
    want=fsync; [[ "$key" != core.fsync ]] || want=committed
    mapfile -d '' -t record < <(
      if [[ -n "$writer" ]]; then git_fsync_writer_query "$repo" "$key"
      else git --git-dir="$repo" config --null --includes --show-origin --get "$key" 2>/dev/null; fi
      printf '%s\0' "$?"
    )
    if [[ -n "$writer" ]] && { (( ${#record[@]} != 3 )) || [[ "${record[2]:-}" != 0 ]]; }; then
      fail "not checked: $label for writer $git_fsync_writer in $repo. Check noninteractive probe permissions and that the writer HOME and HOME/.config are readable, then rerun."
      git_fsync_failed=1
      return 1
    fi
    origin=unavailable; val=
    if (( ${#record[@]} == 3 )) && [[ "${record[2]}" == 0 ]]; then
      origin="${record[0]}"; val="${record[1]}"
    fi
    if [[ "$key" == core.fsync && "$val" =~ ^(committed|added|all)$ ]] \
        || [[ "$key" == core.fsyncMethod && "$val" == fsync ]]; then
      ok "git fsync: $label $key=$val from $origin"
    else
      fail "git fsync: $label $key lacks required durability from $origin; set $key=$want there"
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
  git_fsync_writer="$(conf_get git_hub_user git)"
  IFS=: read -r _ _ git_fsync_uid _ _ git_fsync_home _ <<< "$(getent passwd "$git_fsync_writer")"
  for git_fsync_entry in $(conf_get git_hub_repos ''); do
    git_fsync_slug="${git_fsync_entry%%:*}"; git_fsync_name="${git_fsync_slug##*/}"
    git_fsync_repo="$git_fsync_root/$git_fsync_name.git"
    if [[ -f "$git_fsync_repo/HEAD" ]]; then
      git_fsync_check "hub $git_fsync_name.git" "$git_fsync_repo" writer || true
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

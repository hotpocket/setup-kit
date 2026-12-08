# shellcheck shell=bash disable=SC2034
# Atomic fsync durability: file fsync -> rename -> dir fsync, and EIO failure leaves no partial publish.
AF="$TMP/atomic-fsync"; mkdir -p "$AF/bin"
export AF LC_ALL=C
printf '#!/bin/bash\necho delivered >> "$AF/deliveries"\n' > "$AF/bin/t3x"
printf '#!/bin/bash\ncat "$AF/pending"\n' > "$AF/bin/ssh"
chmod +x "$AF/bin/"*
export GIT_CONFIG_GLOBAL="$AF/gitconfig"
printf '[init]\n defaultBranch = main\n[core]\n fsync = none\n' > "$GIT_CONFIG_GLOBAL"

afsetup() {
  CASE="$AF/$1"; mkdir -p "$CASE/home" "$CASE/upstream"
  git init -q --bare -b main "$CASE/upstream/books.git"
  git init -q --bare -b main "$CASE/hub/books.git"
  git init -q -b main "$CASE/work"
  git -C "$CASE/work" commit -q --allow-empty -m initial
  BASE=$(git -C "$CASE/work" rev-parse HEAD)
  git -C "$CASE/work" push -q "$CASE/upstream/books.git" main
  mkdir -p "$CASE/work/src"; printf content > "$CASE/work/src/change"
  git -C "$CASE/work" add .; git -C "$CASE/work" commit -q -m next
  HEAD_SHA=$(git -C "$CASE/work" rev-parse HEAD)
  git -C "$CASE/work" push -q "$CASE/hub/books.git" main
  git --git-dir="$CASE/hub/books.git" config hub.upstream "$CASE/upstream/books.git"
  printf '%s\n' "git_hub_root=$CASE/hub" "git_hub_user=$ME" git_hub_repos=acme/books \
    git_hub_review_via=gate git_hub_review_thread=beast-vm:reviews git_hub_gate=fake > "$CASE/host.conf"
  STATE_AF="$CASE/home/.local/state/git-hub"
  printf '=== books %s 12345\nbooks main %s %s\nReview this change.\n# git-hub pending complete\n' \
    "$HEAD_SHA" "$BASE" "$HEAD_SHA" > "$AF/pending"
}
afcli() {
  local -a opts=()
  [[ -z "${AF_INJECT:-}" ]] || { mkdir -p "$STATE_AF/release"; opts=(-e "inject=fsync:error=EIO:when=$AF_INJECT"); }
  env PATH="$AF/bin:/usr/bin:/bin" HOME="$CASE/home" XDG_STATE_HOME="$CASE/home/.local/state" HOST_CONF="$CASE/host.conf" KIT_LOG_DIR="$CASE/logs" \
    strace -f -yy -o "$CASE/trace" -e trace=fsync,rename,renameat,renameat2 "${opts[@]}" \
    bash "$KIT_DIR/components/git-hub/git-hub" "$@" > "$TMP/out" 2>&1
  AF_RC=$?
}
afclean() { [[ -z "$(find "$STATE_AF" -type f -name '*.tmp.*' -print 2>/dev/null)" ]]; }

afsetup release; afcli release
assert 'AF1. unattended release fsyncs temp and state dir around rename and cleans temps' \
  '(( AF_RC == 0 )) && [[ -s "$STATE_AF/release/books.lease" && -s "$STATE_AF/release/books.request" ]] && grep -q "fsync(.*books\.lease\.tmp\." "$CASE/trace" && grep -q "fsync(.*release>)" "$CASE/trace" && afclean'

afsetup file-failure; AF_INJECT=1 afcli release
assert 'AF2. failed file fsync aborts release before publish and removes temp; retry succeeds' \
  '(( AF_RC != 0 )) && grep -Eq "fsync.*EIO.*INJECTED" "$CASE/trace" && [[ ! -e "$STATE_AF/release/books.lease" && ! -e "$STATE_AF/release/books.request" ]] && afclean && AF_INJECT= afcli release && (( AF_RC == 0 )) && [[ -s "$STATE_AF/release/books.lease" && -s "$STATE_AF/release/books.request" ]] && afclean'

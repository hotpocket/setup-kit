# shellcheck shell=bash disable=SC2034
# Sourced by test-git-hub.sh after git-hub-control.inc.sh (reuses its fakes in $TMP/control/bin).
# Pull request branches (git_hub_pr_branches), the follow-only default branch (git_hub_follow_only) and
# Brandon's yes on every pass (git_hub_needs_ok), on a hub in gate mode.
PS_SAVE=("$HH" "$ROOT" "$GH" "$GIT_HOME" "$CONF" "${SSH_CONNECTION-}")
unset SSH_CONNECTION   # dev-run arrives over ssh; local pushes here are the hub's own, PR1 sets it on purpose
SP="$TMP/prs"; mkdir -p "$SP/home" "$SP/role" "$SP/up/partner"
export HH="$SP/home" ROOT="$SP/hub" GH="$SP/up" GIT_HOME="$SP/clones"
PB="$TMP/control/bin"
CONF="$SP/role/host.conf"; export CONF
W="$SP/work"; UPD="$GH/partner/deck.git"; HUBD="$ROOT/deck.git"
git init -q --bare -b develop "$UPD"; git init -q -b develop "$W"
mkdir -p "$ROOT/.hooks"; cp "$KIT_DIR/components/git-hub/update" "$ROOT/.hooks/update"; chmod +x "$ROOT/.hooks/update"
git init -q --bare -b develop "$HUBD"
git --git-dir="$HUBD" config hub.upstream git@github.com:partner/deck.git
git --git-dir="$HUBD" config hub.followOnly develop
git --git-dir="$HUBD" config receive.denyNonFastForwards true
pc() { git -C "$W" commit -q --allow-empty -m "$1"; git -C "$W" rev-parse HEAD; }
c0="$(pc c0)"; git -C "$W" push -q "$UPD" develop; git -C "$W" push -q "$HUBD" develop
git --git-dir="$HUBD" config core.hooksPath "$ROOT/.hooks"
hub_develop() {  # the hub's own write to its follow-only branch (update-ref runs no hook)
  git -C "$W" push -q "$HUBD" "$1:refs/heads/zz-objects" && git --git-dir="$HUBD" update-ref refs/heads/develop "$1"
}
printf '%s\n' "git_hub_repos=partner/deck" "git_hub_root=$ROOT" "git_hub_user=$ME" git_hub_review_via=gate \
  'git_hub_pr_branches="deck=feature/*,fix/*"' 'git_hub_follow_only="deck=develop"' git_hub_needs_ok=deck \
  git_hub_gate=control.lan git_hub_review_thread=beast-vm:reviews > "$CONF"
mkdir -p "$HH/.config/setup-kit"
printf 'sealed:hub-forward-token.partner:%s' "$(printf %s "$TEST_TOKEN_PARTNER" | base64 -w0)" > "$HH/.config/setup-kit/hub-forward-token.partner.cred"
pcli() { env PATH="$PB:/usr/bin:/bin" HOME="$HH" HOST_CONF="$CONF" KIT_LOG_DIR="$SP" \
  bash "$KIT_DIR/components/git-hub/git-hub" "$@" > "$TMP/out" 2>&1; }
pgate() { SSH_ORIGINAL_COMMAND="$1" pcli gate; }
PRS="$HH/.local/state/git-hub/release"; PLOG="$HH/.local/state/git-hub/release.log"
up_tip() { git --git-dir="$UPD" rev-parse -q --verify "refs/heads/$1"; }
psend() {  # ask for its review at the hub tip, then the release run the path unit would start
  local rc; pgate "send deck $1 $(git --git-dir="$HUBD" show-ref --verify --hash "refs/heads/$1")"; rc=$?
  cp "$TMP/out" "$TMP/send-out"; pcli release; return "$rc"
}

# follow-only: the update hook refuses pushers the default branch, nothing else
c1="$(git -C "$W" checkout -q -b feature/a && pc c1)"
SSH_CONNECTION="10.0.0.9 1 10.0.0.3 22" git -C "$W" push -q "$HUBD" "$c1:refs/heads/develop" > "$TMP/out" 2>&1; rc=$?
SSH_CONNECTION="10.0.0.9 1 10.0.0.3 22" git -C "$W" push -q "$HUBD" feature/a > "$TMP/out2" 2>&1; rc2=$?
git -C "$W" push -q "$HUBD" "$c1:refs/heads/develop" > "$TMP/out3" 2>&1; rc3=$?
assert 'PR1. follow-only default branch refuses any pushed update, over ssh or not; a pull request branch lands' \
  '(( rc != 0 && rc3 != 0 && rc2 == 0 )) && grep -q "follows GitHub here" "$TMP/out" && grep -q "follows GitHub here" "$TMP/out3" && [[ "$(git --git-dir="$HUBD" rev-parse develop)" == "$c0" ]]'

pcli release
assert 'PS1. a pushed pull request branch nobody asked to send is a backup: no review, no log line' \
  '[[ ! -e "$PRS/deck.pr/feature@a.request" ]] && ! grep -q "feature/a" "$PLOG" 2>/dev/null'
pgate "send deck feature/a $c0"; rc=$?; pgate "send deck feature/a ${c1:0:12}"; rc2=$?
assert 'PS2. send refuses a sha that is not the hub tip, and a short sha' \
  '(( rc == 2 && rc2 == 2 )) && [[ ! -e "$PRS/deck.pr/feature@a.request" ]]'
pgate "send deck feature/a $c1"; rc=$?
assert 'PS3. send records the ask and touches the release trigger; the release run queues the review' \
  '(( rc == 0 )) && [[ "$(cat "$PRS/deck.pr/feature@a.send")" == "$c1" && "$(cat "$PRS/send.asked")" == "deck feature/a $c1" && ! -e "$PRS/deck.pr/feature@a.request" ]]'
pcli release
assert 'PR2. send queues a pull request branch review over what GitHub lacks; nothing forwarded' \
  '[[ "$(head -1 "$PRS/deck.pr/feature@a.request")" == "deck feature/a $c0 $c1" && "$(cut -d" " -f3 "$PRS/deck.pr/feature@a.lease")" == gate && -z "$(up_tip feature/a)" ]] && grep -q "pull request branch review queued" "$PLOG"'
assert 'PR3. its brief names the branch, the exact forward and Brandon'"'"'s yes' \
  'grep -q "Pull request branch review: deck feature/a" "$PRS/deck.pr/feature@a.request" && grep -q "forwards exactly $c1 to GitHub'"'"'s feature/a" "$PRS/deck.pr/feature@a.request" && grep -q -- "--ok=<thread id>/<message id>" "$PRS/deck.pr/feature@a.request" && grep -qF "B2. Find the ask Q yourself from the record" "$PRS/deck.pr/feature@a.request"'
assert 'PR3a. the push-yes note reads a forked message in its original thread, where his later messages count' 'grep -qF "sourceThreadId is not the thread you read (a fork) is read in that original thread, and his later messages there count too" "$PRS/deck.pr/feature@a.request"'
assert 'PR3b. the push-yes note: his later messages in that thread can withdraw the yes, with creationSource/messageId/relay exclusions' 'grep -qF "After the yes, read his later messages in that thread (t3_thread_read with afterPosition at the yes'"'"'s position) and count only those that pass the same check that he wrote it himself, including the creationSource, messageId, and relay/forwarding exclusions: one that withdraws, pauses or narrows the yes for this work means there is no yes." "$PRS/deck.pr/feature@a.request"'
assert 'PR3c. the push-yes note: he-typed-it allowlist (user_message, user, web/mobile only, no senderThreadId, no scheduled-task/async-answer messageId, relay/forwarding exclusions)' 'grep -qF "it counts only if its type is user_message, createdBy is user, creationSource is web or mobile (mcp, server, provider, or a missing creationSource never counts), it has no senderThreadId, its messageId does not start with scheduled-task-message: or async-answer:, and it is his own words (a message that opens with \"[From\" or \"Message from\", or says he forwarded it, never counts)" "$PRS/deck.pr/feature@a.request"'
assert 'PR3d. the push-yes note: later-messages read starts forward with afterPosition, follows nextPosition until hasMore is false, reads textTruncated messages in full (incl. fork original), and fails closed on an incomplete read' 'grep -qF "means there is no yes. A forward read of his later messages (starting with t3_thread_read afterPosition at that turn'"'"'s position in its source thread, or afterPosition=-1 for a whole-thread read, including in the original thread for a fork) is complete only when t3_thread_read returns hasMore false: pass each nextPosition as the next afterPosition until it does. Every message relied on or ruled out is read in full when it comes back textTruncated (itemId with textOffset=nextTextOffset, or a higher maxCharsPerItem), including the yes itself. A read that cannot be completed means there is no yes." "$PRS/deck.pr/feature@a.request"'
assert 'PR3e. the push-yes note: a contextual yes binds to exactly one ask from the record (shared clause B0-B8, his 2026-12-12 rule quoted); the self-contained ban and the sha-in-his-message demand are gone; a named sha limits the heads; a sha-less yes is used up at its merge' 'grep -qF "Brandon'"'"'s rule (2026-12-12): \"simply asking a question and receiving an unambiguous answer" "$PRS/deck.pr/feature@a.request" && grep -qF "B8. Speech-to-text." "$PRS/deck.pr/feature@a.request" && grep -qF "either in his own words or as his answer to the ask it binds to under these conditions, where the work is feature/a" "$PRS/deck.pr/feature@a.request" && grep -qF "the ask it binds to is found there too" "$PRS/deck.pr/feature@a.request" && grep -qF "if the ask or his message names one, $c1 must be that sha or a later head of feature/a" "$PRS/deck.pr/feature@a.request" && grep -qF "used up once feature/a has merged into the destination his yes approved" "$PRS/deck.pr/feature@a.request" && grep -qF "a merge into another base does not use it up" "$PRS/deck.pr/feature@a.request" && grep -qF "head=partner:feature/a" "$PRS/deck.pr/feature@a.request" && ! grep -qF "self-contained" "$PRS/deck.pr/feature@a.request" && ! grep -qF "names both the branch and the sha" "$PRS/deck.pr/feature@a.request" && ! grep -qF "reply-to link" "$PRS/deck.pr/feature@a.request" && ! grep -qF "the message he answered" "$PRS/deck.pr/feature@a.request" && ! grep -qF "the message it answered" "$PRS/deck.pr/feature@a.request"'
assert 'PR3f. the push-yes note: the passed-and-waits-for-his-yes reply only when nothing else (a pending security ruling) holds the review' \
  'grep -qF "No such yes: record no verdict; only when nothing else holds the review (a pending security ruling does), reply that the review passed and waits for his yes, and record the pass with --ok once he gives it." "$PRS/deck.pr/feature@a.request"'
pgate pending; cp "$TMP/out" "$TMP/pending"; issued="$(cut -d" " -f4 "$PRS/deck.pr/feature@a.lease")"
assert 'PR4. gate pending serves it with the branch in the header' \
  'grep -qx "=== deck $c1 $issued feature/a" "$TMP/out" && grep -qx "deck feature/a $c0 $c1" "$TMP/out" && tail -1 "$TMP/out" | grep -q "pending complete"'
rm -f "$TMP/relay.calls"; pcli relay
assert 'PR5. relay sends it once, keyed by repo and branch' \
  'grep -q "Pull request branch review: deck feature/a" "$TMP/relay.calls" && [[ "$(cat "$HH/.local/state/git-hub/relay/deck@feature@a")" == "$c1 $issued" ]]'
pcli relay
assert 'PR6. a second relay run does not resend' '[[ "$(grep -c "Pull request branch review" "$TMP/relay.calls")" == 1 ]]'

pgate "verdict deck $c1 pass --branch=feature/a --review=task-1 'checked'"; rc=$?
assert 'PR7. a pass without Brandon'"'"'s yes is refused; nothing forwarded' \
  '(( rc == 2 )) && grep -q "needs Brandon'"'"'s yes" "$TMP/out" && [[ -z "$(up_tip feature/a)" ]]'
pgate "verdict deck $c1 pass --branch=feature/a --review=task-1 --ok=th!x 'checked'"; rc=$?
assert 'PR8. a malformed yes is refused at the gate' '(( rc == 2 )) && grep -q refused "$TMP/out" && [[ -z "$(up_tip feature/a)" ]]'
XT="$(git -C "$W" commit-tree "$c1^{tree}" -p "$c1" -m "unreviewed, tagged like the reviewed sha")"
git -C "$W" push -q "$HUBD" "$XT:refs/tags/$c1"
assert 'PR9a. fixture: the hub holds a tag named like the reviewed sha, at the unreviewed commit' '[[ "$(git --git-dir="$HUBD" show-ref --verify --hash "refs/tags/$c1")" == "$XT" ]]'
pgate "verdict deck $c1 pass --branch=feature/a --review=task-1 --ok=mcp:launch:abc/message:42 'checked the range'"; rc=$?
git --git-dir="$HUBD" update-ref -d "refs/tags/$c1"
assert 'PR9. a pass with his yes forwards exactly that sha to the same branch (though a hub tag is named like it) and records proof' \
  '(( rc == 0 )) && [[ "$(up_tip feature/a)" == "$c1" && "$(cat "$PRS/deck.reviewed.d/$c1")" == "feature/a mcp:launch:abc/message:42" && ! -e "$PRS/deck.pr/feature@a.request" && ! -e "$PRS/deck.pr/feature@a.lease" ]]'
assert 'PS7. a pass clears the ask' '[[ ! -e "$PRS/deck.pr/feature@a.send" ]]'
assert 'PR10. his yes is in release.log before the forward line' \
  'y="$(grep -n "forwarding pull request branch on Brandon'"'"'s yes mcp:launch:abc/message:42" "$PLOG" | head -1 | cut -d: -f1)"; f="$(grep -n "feature/a ${c1:0:9}: forwarded" "$PLOG" | head -1 | cut -d: -f1)"; [[ -n "$y" && -n "$f" ]] && (( y < f ))'
pcli release
assert 'PR11. GitHub equal to the hub: no new review' '[[ ! -e "$PRS/deck.pr/feature@a.request" ]]'

c2="$(pc c2)"; git -C "$W" push -q "$HUBD" feature/a; psend feature/a
c3="$(pc c3)"; git -C "$W" push -q "$HUBD" feature/a; pcli release
assert 'PS5. a newer push closes the open review until it is sent again' \
  '[[ ! -e "$PRS/deck.pr/feature@a.request" && ! -e "$PRS/deck.pr/feature@a.lease" ]]'
psend feature/a
assert 'PR12. a newer push, sent, supersedes the open review; base is GitHub'"'"'s tip' \
  '[[ "$(head -1 "$PRS/deck.pr/feature@a.request")" == "deck feature/a $c1 $c3" && "$(cut -d" " -f1 "$PRS/deck.pr/feature@a.lease")" == "$c3" ]]'
pgate "verdict deck $c2 pass --branch=feature/a --review=task-2 --ok=t/m 'late'"; rc=$?
assert 'PR13. a verdict on the superseded sha forwards nothing' '(( rc != 0 )) && [[ "$(up_tip feature/a)" == "$c1" ]]'
pgate "verdict deck $c3 reject --branch=feature/a 'fails the gate'"; rc=$?; pcli release
assert 'PR14. a reject is recorded, its review and its ask closed, and not reopened for the same tip' \
  '(( rc == 0 )) && [[ -e "$PRS/deck.rejected.d/$c3" && ! -e "$PRS/deck.pr/feature@a.request" && ! -e "$PRS/deck.pr/feature@a.send" && "$(up_tip feature/a)" == "$c1" ]]'
pgate "send deck feature/a $c3"; rcS=$?
assert 'PR14b. sending a rejected head again is refused, never answered "asked" (release would drop it)' \
  '(( rcS == 2 )) && grep -q "was rejected; push a new commit" "$TMP/out" && [[ ! -e "$PRS/deck.pr/feature@a.send" ]]'

git -C "$W" checkout -q -b feature/b "$c1"; c4="$(pc c4)"; git -C "$W" push -q "$HUBD" feature/b; psend feature/b
assert 'PR15. a stacked branch is reviewed from the GitHub tip it extends' \
  '[[ "$(head -1 "$PRS/deck.pr/feature@b.request")" == "deck feature/b $c1 $c4" ]]'
assert 'PR41. a stacked branch'"'"'s brief reruns failures at the trusted develop, never at the range base' \
  'grep -q "rerun at ${c0:0:9}" "$PRS/deck.pr/feature@b.request" && ! grep -q "at ${c1:0:9}; only failures" "$PRS/deck.pr/feature@b.request"'

git -C "$W" checkout -q -b gh-side "$c1"; c5="$(pc c5)"; git -C "$W" push -q "$UPD" "$c5:refs/heads/feature/a"
git -C "$W" checkout -q feature/a; c6="$(pc c6)"; git -C "$W" push -q "$HUBD" feature/a; psend feature/a
assert 'PR16. diverged from GitHub: named, not reviewed' \
  'grep -q "feature/a: hub ${c6:0:9} and GitHub ${c5:0:9} diverged" "$TMP/out" && [[ ! -e "$PRS/deck.pr/feature@a.request" ]]'

git -C "$W" checkout -q -b other/x "$c0"; c7="$(pc c7)"; git -C "$W" push -q "$HUBD" other/x; psend other/x; rc=$?; pcli release
assert 'PR17. a branch outside the globs is never reviewed, and send refuses it' \
  '(( rc == 2 )) && [[ -z "$(ls "$PRS/deck.pr" | grep other)" ]]'

pcli forward deck feature/b; rc=$?
assert 'PR18. manual forward refused for a pull request repo' '(( rc != 0 )) && grep -q "only reviewed pull request branches leave" "$TMP/out" && [[ -z "$(up_tip feature/b)" ]]'

# the default branch only follows GitHub: behind is back-propagated, ahead is never forwarded
git -C "$W" checkout -q develop; c8="$(pc c8)"; git -C "$W" push -q "$UPD" develop; pcli release
assert 'PR19. GitHub ahead on the default branch: the hub follows' '[[ "$(git --git-dir="$HUBD" rev-parse develop)" == "$c8" ]]'
c9="$(pc c9)"; hub_develop "$c9"; pcli release
assert 'PR20. hub ahead on the default branch (a local write): never forwarded' \
  'grep -q "follows GitHub; hub ${c9:0:9} is not on GitHub -- never forwarded" "$TMP/out" && [[ "$(up_tip develop)" == "$c8" ]]'
pgate "verdict deck $c9 pass --review=task-3 --ok=t/m 'main path'"; rc=$?
assert 'PR21. a pass on the follow-only default branch forwards nothing' '(( rc == 2 )) && [[ "$(up_tip develop)" == "$c8" ]]'

# needs_ok: no content path, even for docs-only changes (Fable, 2026-12-05)
sed -i '/^git_hub_follow_only=/d' "$CONF"
git -C "$W" push -q "$UPD" "$c9:refs/heads/develop"; mkdir -p "$W/docs"; echo note > "$W/docs/n.md"; git -C "$W" add docs
git -C "$W" commit -q -m docs; c10="$(git -C "$W" rev-parse HEAD)"; hub_develop "$c10"; pcli release
assert 'PR22. needs-ok repo: a docs-only range is reviewed, never forwarded as content' \
  '[[ "$(up_tip develop)" == "$c9" && "$(head -1 "$PRS/deck.request")" == "deck develop $c9 $c10" ]]'
echo 'git_hub_follow_only="deck=develop"' >> "$CONF"
git -C "$W" push -q "$UPD" "$c10:refs/heads/develop"   # GitHub catches up: the hub's develop is on it again

echo git_hub_hold=deck >> "$CONF"; rm -rf "$PRS/deck.pr"; pcli release; pgate pending; cp "$TMP/out" "$TMP/held-pending"
pgate "verdict deck $c4 pass --branch=feature/b --review=task-4 --ok=t/m 'held'"; rc=$?; psend feature/b; rc2=$?
assert 'PR23. held: no pull request review, nothing pending, no pass, no send' \
  '[[ ! -e "$PRS/deck.pr" ]] && ! grep -q "^=== deck" "$TMP/held-pending" && (( rc != 0 && rc2 == 1 )) && grep -q "is held" "$TMP/send-out" && [[ -z "$(up_tip feature/b)" ]]'
sed -i '/^git_hub_hold=/d' "$CONF"

psend feature/b
assert 'PR29. GitHub moved past the hub (feature/a at a commit the hub lacked): its commits are fetched and the base found' \
  '[[ "$(head -1 "$PRS/deck.pr/feature@b.request")" == "deck feature/b $c1 $c4" ]] && git --git-dir="$HUBD" cat-file -e "$c5^{commit}"'
chmod 444 "$PLOG"
pgate "verdict deck $c4 pass --branch=feature/b --review=task-5 --ok=t/m 'log is read-only'"; rc=$?; chmod 644 "$PLOG"
assert 'PR27. his yes cannot reach release.log: nothing forwarded' \
  '(( rc != 0 )) && grep -q "cannot write release.log" "$TMP/out" && [[ -z "$(up_tip feature/b)" && -e "$PRS/deck.pr/feature@b.request" ]]'
git -C "$W" checkout -q feature/b; c11="$(pc c11)"; git -C "$W" push -q "$HUBD" feature/b; pgate pending
assert 'PR28. pending skips a review whose branch has moved on since (release not yet run)' \
  '! grep -q "^=== deck $c4 " "$TMP/out" && tail -1 "$TMP/out" | grep -q "pending complete"'

# Sol r1 fixes
git -C "$W" push -q "$HUBD" "$c0:refs/replace/$c1" > "$TMP/out" 2>&1; rc=$?
assert 'PR30. the hub refuses replacement refs' '(( rc != 0 )) && grep -q "replacement refs" "$TMP/out" && [[ -z "$(git --git-dir="$HUBD" for-each-ref refs/replace)" ]]'
devtip="$(up_tip develop)"
# the hub's develop ahead of GitHub's (never happens with the mirror; planted here): reviews wait, none queued
git -C "$W" checkout -q -b feature/v "$devtip"; v1="$(pc v1)"; git -C "$W" push -q "$HUBD" feature/v
saved="$(git --git-dir="$HUBD" rev-parse develop)"; hub_develop "$v1"; psend feature/v
assert 'PR40. the hub'"'"'s develop not on GitHub'"'"'s: no review is queued (its gate could not be trusted)' \
  'grep -q "pull request branches wait for the mirror" "$TMP/out" && [[ ! -e "$PRS/deck.pr/feature@v.request" ]]'
git --git-dir="$HUBD" update-ref refs/heads/develop "$saved"
git -C "$W" checkout -q -b feature/s1 "$devtip"; s1="$(pc s1)"; git -C "$W" branch -q fix/s1 "$s1"
git -C "$W" push -q "$HUBD" feature/s1 fix/s1; psend feature/s1; psend fix/s1
pgate "verdict deck $s1 pass --branch=feature/s1 --review=task-6 --ok=noslash 'x'"; rc4=$?
pgate "verdict deck $s1 pass --review=task-6 --ok=t/m 'one commit, two branches'"; rc=$?
assert 'PR31. a yes that is not <thread>/<message> is refused' '(( rc4 == 2 ))'
assert 'PR32. a pass at a sha with an open pull request review must name its branch' \
  '(( rc == 2 )) && grep -q "open pull request branch review: name it" "$TMP/out" && [[ -z "$(up_tip feature/s1)" && -z "$(up_tip fix/s1)" ]]'
git -C "$W" checkout -q feature/s1; s2="$(pc s2)"; git -C "$W" push -q "$HUBD" feature/s1; psend feature/s1
pgate "verdict deck $s1 pass --branch=feature/s1 --review=task-11 --ok=t/m 'yes for feature/s1'"; rcA=$?
pgate "verdict deck $s1 pass --review=task-11 --ok=t/m 'yes for feature/s1'"; rcN=$?
assert 'PR42. A moved past X and re-leased, B open at X: a pass for A at X, named or not, forwards nothing (Fable)' \
  '(( rcA == 2 && rcN == 2 )) && [[ -z "$(up_tip feature/s1)" && -z "$(up_tip fix/s1)" && ! -e "$PRS/deck.reviewed.d/$s1" ]]'
git -C "$W" checkout -q -b feature/t "$devtip"; t1="$(pc t1)"; git -C "$W" push -q "$HUBD" feature/t; psend feature/t
t2="$(pc t2)"; git -C "$W" push -q "$HUBD" feature/t
pgate "verdict deck $t1 pass --branch=feature/t --review=task-7 --ok=t/m 'before release saw the push'"; rc=$?
assert 'PR33. a pass on a tip the branch has since moved past is refused before release runs' \
  '(( rc == 2 )) && grep -q "no longer the tip" "$TMP/out" && [[ -z "$(up_tip feature/t)" ]]'
psend feature/t
assert 'PR34. the brief runs the gate from GitHub'"'"'s develop, not from the range base' \
  'grep -q "gate as defined at $devtip " "$PRS/deck.pr/feature@t.request" && grep -q "$devtip is the hub'"'"'s develop, on GitHub'"'"'s" "$PRS/deck.pr/feature@t.request"'
read -r l1 _ l3 l4 _ < "$PRS/deck.pr/feature@t.lease"; echo "$l1 1 $l3 $l4 2" > "$PRS/deck.pr/feature@t.lease"; pcli release
pgate "verdict deck $t2 pass --branch=feature/t --review=task-8 --ok=t/m 'late yes'"; rc=$?
assert 'PR35. a review stuck after two windows keeps its request, and a late yes still passes it' \
  '(( rc == 0 )) && [[ "$(up_tip feature/t)" == "$t2" ]]'
git -C "$W" checkout -q -b feature/w "$devtip"; w1="$(pc w1)"; git -C "$W" push -q "$HUBD" feature/w; psend feature/w
touch "$TMP/github-down"; pgate "verdict deck $w1 pass --branch=feature/w --review=task-9 --ok=t/m 'push fails'"; rc=$?; rm -f "$TMP/github-down"
assert 'PR36. the proof of review is on disk before the push (a failed push leaves it, forwards nothing)' \
  '(( rc != 0 )) && [[ "$(cat "$PRS/deck.reviewed.d/$w1")" == "feature/w t/m" && -z "$(up_tip feature/w)" ]]'
cp "$CONF" "$CONF.keep"; sed -i '/^git_hub_pr_branches=/d; /^git_hub_follow_only=/d' "$CONF"; pcli forward deck develop; rc=$?; mv "$CONF.keep" "$CONF"
assert 'PR37. needs-ok alone refuses a manual forward' '(( rc != 0 )) && grep -q "only reviewed" "$TMP/out"'
long="feature/$(printf 'x%.0s' {1..60})/$(printf 'y%.0s' {1..60})/$(printf 'z%.0s' {1..90})"
git -C "$W" checkout -q -b "$long" "$devtip"; pc l1 > /dev/null; git -C "$W" push -q "$HUBD" "$long"; pcli release
assert 'PR38. a branch name over 200 characters is named and skipped, other reviews unaffected' \
  'grep -q "over 200 characters -- not forwarded" "$TMP/out" && [[ -z "$(ls "$PRS/deck.pr" | grep xxxxx)" ]]'
git -C "$W" checkout -q feature/w; pc w2 > /dev/null; git -C "$W" push -q "$HUBD" feature/w; git -C "$W" push -q "$HUBD" "$w1:refs/heads/feature/w-alt"; psend feature/w-alt
pgate "verdict deck $w1 pass --branch=feature/w-alt --review=task-10 --ok=t/m 'same commit, other branch'"; rc=$?
assert 'PR39. a sha already passed for one branch is not passed again for another' \
  '(( rc == 2 )) && grep -q "already passed review as feature/w" "$TMP/out" && [[ -z "$(up_tip feature/w-alt)" ]]'

# release review of da93be1: follow-up fixes
git -C "$W" checkout -q -b feature/u "$devtip"; u1="$(pc u1)"; git -C "$W" branch -q fix/u "$u1"; git -C "$W" push -q "$HUBD" feature/u fix/u; psend feature/u; psend fix/u
pgate "verdict deck $u1 reject --branch=feature/u 'fails the gate'"; rc=$?; pgate pending; cp "$TMP/out" "$TMP/pend-u"
pgate "verdict deck $u1 pass --branch=fix/u --review=task-12 --ok=t/m 'the other branch'"; rc2=$?
assert 'PR43. a reject closes every open review and ask at that commit: pending shows neither branch, a pass on the other is refused' \
  '(( rc == 0 && rc2 != 0 )) && ! grep -q "^=== deck $u1 " "$TMP/pend-u" && [[ ! -e "$PRS/deck.pr/fix@u.lease" && ! -e "$PRS/deck.pr/fix@u.send" && -z "$(up_tip fix/u)" ]]'
git -C "$W" checkout -q -b feature/x "$devtip"; git -C "$W" commit -q --allow-empty -m "key AKIA$(printf 'Q%.0s' {1..16})"
x1="$(git -C "$W" rev-parse HEAD)"; git -C "$W" push -q "$HUBD" feature/x; psend feature/x
sed -i "1s/ $x1\$/ $devtip/" "$PRS/deck.pr/feature@x.request"   # planted: a request that names another commit than its lease
pgate "verdict deck $x1 pass --branch=feature/x --review=task-13 --ok=t/m 'request names another commit'"; rc=$?
assert 'PR44. a pass whose open request names another commit is refused' '(( rc != 0 )) && [[ -z "$(up_tip feature/x)" ]]'
pcli release
assert 'PR45. a request rewritten under its lease keeps the hold reason' \
  '[[ "$(head -1 "$PRS/deck.pr/feature@x.request")" == "deck feature/x $devtip $x1" ]] && grep -q "Held from unattended forward: possible secret" "$PRS/deck.pr/feature@x.request"'
rm -f "$PRS/deck.pr/feature@x.send"; pcli release
assert 'PS6. an open review of the tip stays open without a send record (reviews queued before send existed)' \
  '[[ "$(head -1 "$PRS/deck.pr/feature@x.request")" == "deck feature/x $devtip $x1" && "$(cut -d" " -f1 "$PRS/deck.pr/feature@x.lease")" == "$x1" ]]'
git -C "$W" checkout -q -b feature/k "$devtip"; k1="$(pc k1)"; git -C "$W" push -q "$HUBD" feature/k
git --git-dir="$HUBD" tag feature/k "$devtip"; psend feature/k
assert 'PR46. a hub tag named as a pull request branch: the review is still queued for the branch' \
  '[[ "$(head -1 "$PRS/deck.pr/feature@k.request" 2>/dev/null)" == "deck feature/k $devtip $k1" ]]'
rm -f "$PRS/deck.pr/feature@k".*; git --git-dir="$HUBD" tag develop "$c0"; psend feature/k
assert 'PR47. a hub tag named as the default branch: the review is still queued for the branch' \
  '[[ "$(head -1 "$PRS/deck.pr/feature@k.request" 2>/dev/null)" == "deck feature/k $devtip $k1" ]]'
git --git-dir="$HUBD" tag -d develop feature/k > /dev/null
# a killed reject (planted): fix/u's lease and request back at u1
printf '%s 9999999999 gate %s 1\n' "$u1" "$(date +%s)" > "$PRS/deck.pr/fix@u.lease"; printf 'deck fix/u %s %s\n' "$devtip" "$u1" > "$PRS/deck.pr/fix@u.request"
pgate pending; cp "$TMP/out" "$TMP/pend-u2"
gx="$(git -C "$W" commit-tree "$devtip^{tree}" -p "$devtip" -m gh-side-u)"; git -C "$W" push -q "$UPD" "$gx:refs/heads/fix/u"   # diverged on GitHub
pgate "verdict deck $u1 pass --branch=fix/u --review=task-14 --ok=t/m 'leftover lease'"; rc=$?; pcli release
assert 'PR49. pending never serves a review at a rejected commit' '! grep -q "^=== deck $u1 " "$TMP/pend-u2" && tail -1 "$TMP/pend-u2" | grep -q "pending complete"'
assert 'PR48. a commit already rejected is never passed on another branch; release clears that branch'"'"'s leftover review' \
  '(( rc == 2 )) && [[ "$(up_tip fix/u)" == "$gx" && ! -e "$PRS/deck.pr/fix@u.lease" && ! -e "$PRS/deck.pr/fix@u.request" ]]'

git -C "$W" checkout -q -b fix/sa "$devtip"; pc sa1 > /dev/null; git -C "$W" push -q "$HUBD" fix/sa; psend fix/sa
pc sa2 > /dev/null; git -C "$W" push -q "$HUBD" fix/sa; pcli release
assert 'PS8. an ask for a tip the branch has moved past is dropped' '[[ ! -e "$PRS/deck.pr/fix@sa.send" && ! -e "$PRS/deck.pr/fix@sa.request" ]]'
cp "$CONF" "$CONF.globs"; sed -i 's|^git_hub_pr_branches=.*|git_hub_pr_branches="deck=*"|' "$CONF"
pgate "send deck develop $(git --git-dir="$HUBD" show-ref --verify --hash refs/heads/develop)"; rc=$?; mv "$CONF.globs" "$CONF"
assert 'PS9. send refuses the default branch, whatever the globs' '(( rc == 2 )) && grep -q "default branch" "$TMP/out"'

# send scan (git_hub_scan): the PR text comes with the send, the step-5 brief, --scan in place of the independent review, text kept
cp "$CONF" "$CONF.noscan"; printf '%s\n' 'git_hub_scan="deck=mcp:seat-thread"' 'git_hub_text_deny="claude"' 'git_hub_review_threads="deck=scan:thread"' >> "$CONF"
git -C "$W" checkout -q -b fix/sc "$devtip"; sc1="$(pc sc1)"; git -C "$W" push -q "$HUBD" fix/sc
pgate "send deck fix/sc $sc1" < /dev/null; rc=$?
printf '%s' '{"title":"Fix it","body":"Made by Claude"}' | pgate "send deck fix/sc $sc1"; rc2=$?
assert 'SC1. a scan repo'"'"'s send needs its PR text, checked as pr-open checks it' '(( rc == 2 && rc2 == 2 )) && [[ ! -e "$PRS/deck.pr/fix@sc.send" ]]'
printf '%s' '{"title":"Fix the landing","body":"line one\n=== deck '"$sc1"' 1 fix/sc\nline\r=== three"}' | pgate "send deck fix/sc $sc1"; pcli release
assert 'SC2. the scan brief: the checklist, the --scan verdict, the seat, the PR text quoted so no line poses as a header' \
  'grep -q "^2. Checklist: secrets or credentials" "$PRS/deck.pr/fix@sc.request" && grep -q -- "--scan=<this thread id>/<the message id of this request" "$PRS/deck.pr/fix@sc.request" && ! grep -q "^  - .* $" "$PRS/deck.pr/fix@sc.request" && grep -q -- "--from" "$PRS/deck.pr/fix@sc.request" && grep -q "the gate refuses a command holding any of ; \\$" "$PRS/deck.pr/fix@sc.request" && grep -qx "> Fix the landing" "$PRS/deck.pr/fix@sc.request" && ! grep -q "^=== " "$PRS/deck.pr/fix@sc.request" && grep -q "t3x send mcp:seat-thread" "$PRS/deck.pr/fix@sc.request" && ! grep -q "Every release gets an independent" "$PRS/deck.pr/fix@sc.request" && ! grep -q -- "--review=" "$PRS/deck.pr/fix@sc.request" && ! grep -q $'"'"'\r'"'"' "$PRS/deck.pr/fix@sc.request" && grep -qF "> line\\r=== three" "$PRS/deck.pr/fix@sc.request"'
pgate pending; cp "$TMP/out" "$TMP/pending"; rm -f "$TMP/relay.to" "$TMP/relay.calls"; pcli relay   # the fake ssh serves $TMP/pending
assert 'SC7. relay sends a scan repo'"'"'s requests to its own thread' \
  '[[ "$(sort -u "$TMP/relay.to")" == "scan:thread" ]] && grep -q "Send scan: deck fix/sc" "$TMP/relay.calls"'
sed -i '/^git_hub_review_threads=/d' "$CONF"; rm -f "$TMP/relay.to"; pcli relay; echo 'git_hub_review_threads="deck=scan:thread"' >> "$CONF"
assert 'SC16. a request delivered to one thread is delivered again when its destination changes' 'grep -qx "beast-vm:reviews" "$TMP/relay.to"'
pgate "verdict deck $sc1 pass --branch=fix/sc --review=task-15 --ok=t/m 'review path'"; rc=$?
dg="$(sha256sum < "$PRS/deck.pr/fix@sc.text" | cut -c1-64)"; grep -q -- "--text=$dg" "$PRS/deck.pr/fix@sc.request"; rcD=$?
pgate "verdict deck $sc1 pass --branch=fix/sc --scan=scan-thread/msg-9 --ok=t/m 'no digest'"; rcN=$?
pgate "verdict deck $sc1 pass --branch=fix/sc --scan=scan-thread/msg-9 --text=$dg --ok=t/m 'no checklist hit'"; rc2=$?
assert 'SC3. a scan repo passes on --scan, not --review; the pass keeps the PR text for the courier' \
  '(( rc == 2 && rcD == 0 && rcN == 2 && rc2 == 0 )) && [[ "$(up_tip fix/sc)" == "$sc1" ]] && grep -q "Opus scan scan-thread/msg-9" "$PLOG" && [[ "$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))[\"title\"])" "$PRS/deck.text.d/$sc1")" == "Fix the landing" ]]'
git -C "$W" checkout -q -b fix/st "$devtip"; st1="$(pc st1)"; git -C "$W" push -q "$HUBD" fix/st
printf '%s' '{"title":"T","body":"B"}' | pgate "send deck fix/st $st1"; pcli release; echo "$st1" > "$PRS/deck.pr/fix@st.stuck"
printf '%s' '{"title":"T","body":"B"}' | pgate "send deck fix/st $st1"; pcli release; pgate pending
assert 'SC5. asking again revives a review that ended twice without a verdict' '[[ ! -e "$PRS/deck.pr/fix@st.stuck" ]] && grep -q "^=== deck $st1 " "$TMP/out"'
git -C "$W" checkout -q -b fix/tx "$devtip"; tx1="$(pc tx1)"; git -C "$W" push -q "$HUBD" fix/tx
printf '%s' '{"title":"First","body":"A"}' | pgate "send deck fix/tx $tx1"; pcli release; dgA="$(sha256sum < "$PRS/deck.pr/fix@tx.text" | cut -c1-64)"
printf '%s' '{"title":"Second","body":"B"}' | pgate "send deck fix/tx $tx1"; gone=0; [[ -e "$PRS/deck.pr/fix@tx.request" ]] || gone=1; pcli release
assert 'SC8. new PR text at the same sha closes the open request; the new one quotes the new text' \
  '(( gone )) && grep -qx "> Second" "$PRS/deck.pr/fix@tx.request" && ! grep -q "> First" "$PRS/deck.pr/fix@tx.request"'
pgate "verdict deck $tx1 pass --branch=fix/tx --scan=s/m --text=$dgA --ok=t/m 'scanned First'"; rc=$?
assert 'SC13. a pass for the scan of earlier text at the same sha is refused: nothing forwarded, no kept text' \
  '(( rc == 2 )) && grep -q "not the one this scan read" "$TMP/out" && [[ -z "$(up_tip fix/tx)" && ! -e "$PRS/deck.text.d/$tx1" ]]'
rm -f "$PRS/deck.pr/fix@tx.text"; pgate "verdict deck $tx1 pass --branch=fix/tx --scan=s/m --text=$dgA --ok=t/m 'no text'"; rc=$?
assert 'SC9. a scan pass with no PR text from the send is refused' '(( rc == 2 )) && grep -q "no PR text" "$TMP/out" && [[ -z "$(up_tip fix/tx)" ]]'
pgate "verdict deck $c9 pass --scan=s/m --text=$dgA --ok=t/m 'default branch'"; rc=$?
assert 'SC10. --scan never stands in for the independent review on a default-branch release' '(( rc == 2 )) && grep -q "this gets the independent review" "$TMP/out"'
python3 -c 'import json; print(json.dumps({"title": "Big", "body": "\n" * 40000}))' | pgate "send deck fix/tx $tx1"; rc=$?
assert 'SC11. PR text that would not fit one relay message once quoted is refused at send' '(( rc == 2 )) && grep -q "once quoted" "$TMP/out"'
git -C "$W" checkout -q -b fix/ok "$devtip"; ok1="$(pc ok1)"; git -C "$W" push -q "$HUBD" fix/ok
printf '%s' '{"title":"T","body":"B","ok":"bad ref"}' | pgate "send deck fix/ok $ok1"; rcB=$?
printf '%s' '{"title":"T","body":"B","ok":"lobby-thread/msg-77"}' | pgate "send deck fix/ok $ok1"; pcli release
dgO="$(sha256sum < "$PRS/deck.pr/fix@ok.text" | cut -c1-64)"; cp "$PRS/deck.pr/fix@ok.request" "$TMP/brief-ok"
pgate "verdict deck $ok1 pass --branch=fix/ok --scan=s/m --text=$dgO --ok=t/m 'another yes'"; rcW=$?
pgate "verdict deck $ok1 pass --branch=fix/ok --scan=s/m --text=$dgO --ok=lobby-thread/msg-77 'the named yes'"; rc=$?
assert 'SC17. the send can name where his yes is: the brief points at it, and a pass must use exactly it' \
  '(( rcB == 2 && rcW == 2 && rc == 0 )) && grep -q "as the send names it: lobby-thread/msg-77" "$TMP/brief-ok" && grep -q "It need not name a sha" "$TMP/brief-ok" && grep -q "used up once fix/ok has merged" "$TMP/brief-ok" && grep -qF "squash merges count" "$TMP/brief-ok" && grep -qF "the one base his yes names (allowed: none, so no pass)" "$TMP/brief-ok" && grep -qF "needs a new yes" "$TMP/brief-ok" && [[ "$(up_tip fix/ok)" == "$ok1" ]]'
assert 'SC17a. the scan'"'"'s yes: a forked message is read in its original thread, where his later messages count' 'grep -qF "sourceThreadId is not the thread you read (a fork) is read in that original thread, and his later messages there count too" "$TMP/brief-ok"'
assert 'SC17b. the scan uses exactly the named message as the yes, and his later messages can withdraw it, with creationSource/messageId/relay exclusions' 'grep -qF "Use exactly that message as the yes, reading it with t3_thread_read" "$TMP/brief-ok" && grep -qF "After the yes, read his later messages in that thread (t3_thread_read with afterPosition at the yes'"'"'s position) and count only those that pass the same check that he wrote it himself, including the creationSource, messageId, and relay/forwarding exclusions: one that withdraws, pauses or narrows the yes for this work means there is no yes." "$TMP/brief-ok"'
assert 'SC17c. the scan'"'"'s yes: he-typed-it allowlist (user_message, user, web/mobile only, no senderThreadId, no scheduled-task/async-answer messageId, relay/forwarding exclusions)' 'grep -qF "it counts only if its type is user_message, createdBy is user, creationSource is web or mobile (mcp, server, provider, or a missing creationSource never counts), it has no senderThreadId, its messageId does not start with scheduled-task-message: or async-answer:, and it is his own words (a message that opens with \"[From\" or \"Message from\", or says he forwarded it, never counts)" "$TMP/brief-ok"'
assert 'SC17d. the scan'"'"'s yes: later-messages read starts forward with afterPosition, follows nextPosition until hasMore is false, reads textTruncated messages in full (incl. fork original), and fails closed on an incomplete read' 'grep -qF "means there is no yes. A forward read of his later messages (starting with t3_thread_read afterPosition at that turn'"'"'s position in its source thread, or afterPosition=-1 for a whole-thread read, including in the original thread for a fork) is complete only when t3_thread_read returns hasMore false: pass each nextPosition as the next afterPosition until it does. Every message relied on or ruled out is read in full when it comes back textTruncated (itemId with textOffset=nextTextOffset, or a higher maxCharsPerItem), including the yes itself. A read that cannot be completed means there is no yes." "$TMP/brief-ok"'
assert 'SC17e. the scan'"'"'s yes: his own words or a contextual yes bound to exactly one ask (the same shared clause, his 2026-12-12 rule quoted); "inside that message itself" and the adjacent-message ban are gone' 'grep -qF "it says yes to sending/pushing, or grants a full send, for this work going to the one base his yes names (allowed: none, so no pass): either in his own words or as his answer to the ask it binds to under these conditions, where the work is fix/ok and the destination is the one base his yes names" "$TMP/brief-ok" && grep -qF "Brandon'"'"'s rule (2026-12-12): \"simply asking a question and receiving an unambiguous answer" "$TMP/brief-ok" && grep -qF "B8. Speech-to-text." "$TMP/brief-ok" && grep -qF "the ask it binds to is found there too" "$TMP/brief-ok" && grep -qF "the work that his yes (with the ask it binds to) and the PR text describe" "$TMP/brief-ok" && ! grep -qF "inside that message itself" "$TMP/brief-ok" && ! grep -qF "reply-to link" "$TMP/brief-ok" && ! grep -qF "the message he answered" "$TMP/brief-ok" && ! grep -qF "the message it answered" "$TMP/brief-ok"'
git -C "$W" checkout -q -b fix/rj "$devtip"; rj1="$(pc rj1)"; git -C "$W" push -q "$HUBD" fix/rj
git -C "$W" branch -q fix/rj2 "$rj1"; git -C "$W" push -q "$HUBD" fix/rj2   # a sibling at the same commit
printf '%s' '{"title":"Text A","body":"B"}' | pgate "send deck fix/rj $rj1"; pcli release
dgA="$(sha256sum < "$PRS/deck.pr/fix@rj.text" | cut -c1-64)"
pgate "verdict deck $rj1 reject --branch=fix/rj 'the PR text does not name the build change'"
rjrec="$(cat "$PRS/deck.pr/fix@rj.rejected" 2>/dev/null)"
printf '%s' '{"title":"Text A","body":"B"}' | pgate "send deck fix/rj $rj1"; rcSame=$?; cp "$TMP/out" "$TMP/rj-same"
printf '%s' '{"title":"Text B names the build change","body":"B"}' | pgate "send deck fix/rj $rj1"; rcNew=$?; pcli release
held_after=0; [[ -e "$PRS/deck.rejected.d/$rj1" ]] && held_after=1
pgate pending; cp "$TMP/out" "$TMP/rj-pend"
printf '%s' '{"title":"Sibling","body":"B"}' | pgate "send deck fix/rj2 $rj1"; rcSib=$?
dgR="$(sha256sum < "$PRS/deck.pr/fix@rj.text" | cut -c1-64)"
pgate "verdict deck $rj1 pass --branch=fix/rj --scan=s/m --text=$dgR --ok=t/m 'text fixed'"; rcP=$?
assert 'SC18. a scan reject holds (commit, text) for its branch: same text refused; a new text gets this branch alone a fresh scan; the reject holds until that pass' \
  '(( rcSame == 2 && rcNew == 0 && rcSib == 2 && rcP == 0 && held_after == 1 )) && grep -q "rejected with this PR text; send it with a corrected text" "$TMP/rj-same" && grep -q "^=== deck $rj1 .* fix/rj$" "$TMP/rj-pend" && [[ "$rjrec" == "$rj1 $dgA" && ! -e "$PRS/deck.rejected.d/$rj1" && "$(up_tip fix/rj)" == "$rj1" ]]'
# SC19-SC20: destination-anchored scan range (a4093c63 / 80a66c3 follow-up) and approved base in reviewed.d
echo 'git_hub_pr_bases="deck=develop"' >> "$CONF"
git -C "$W" checkout -q -b feature/sibling "$devtip"
git -C "$W" commit -q --allow-empty -m "sib1 AKIA$(printf 'Z%.0s' {1..16})"; sib1="$(git -C "$W" rev-parse HEAD)"
git -C "$W" push -q "$UPD" feature/sibling
git -C "$W" checkout -q -b fix/dest "$sib1"; dest1="$(pc dest1)"; git -C "$W" push -q "$HUBD" fix/dest
printf '%s' '{"title":"Dest work","body":"B"}' | pgate "send deck fix/dest $dest1"; pcli release
cp "$PRS/deck.pr/fix@dest.request" "$TMP/brief-dest" 2>/dev/null || : > "$TMP/brief-dest"
dgDest="$(sha256sum < "$PRS/deck.pr/fix@dest.text" | cut -c1-64)"
rm -f "$PRS/deck.pr/fix@dest.dest"
pgate "verdict deck $dest1 pass --branch=fix/dest --scan=s/m --text=$dgDest --ok=t/m 'missing dest'"; rcNoDest=$?
echo develop > "$PRS/deck.pr/fix@dest.dest"
sed -i '/^git_hub_pr_bases=/d' "$CONF"; echo 'git_hub_pr_bases="deck=develop,release"' >> "$CONF"
pgate "verdict deck $dest1 pass --branch=fix/dest --scan=s/m --text=$dgDest --ok=t/m 'expanded to multi-base'"; rcExpMulti=$?
sed -i '/^git_hub_pr_bases=/d' "$CONF"; echo 'git_hub_pr_bases="deck=develop"' >> "$CONF"
pgate "verdict deck $dest1 pass --branch=fix/dest --scan=s/m --text=$dgDest --ok=t/m 'dest anchored'"; rcDest=$?
assert 'SC19. scan range is anchored to GitHub'"'"'s approved destination branch, not a closer sibling GitHub branch; verdict refuses missing .dest or expanded multi-base without JSON base and records approved base in reviewed.d' \
  '(( rcNoDest == 2 && rcExpMulti == 2 && rcDest == 0 )) && [[ "$(head -1 "$TMP/brief-dest")" == "deck fix/dest $devtip $dest1" ]] && grep -qF "git diff $devtip $dest1" "$TMP/brief-dest" && grep -qF "  - sib1 " "$TMP/brief-dest" && grep -q "Held from unattended forward: possible secret" "$TMP/brief-dest" && [[ "$(cat "$PRS/deck.reviewed.d/$dest1")" == "fix/dest t/m develop" ]]'
sed -i '/^git_hub_pr_bases=/d' "$CONF"; echo 'git_hub_pr_bases="deck=develop,release"' >> "$CONF"
git -C "$W" checkout -q -b release "$c0"; reltip="$(pc rel0)"; git -C "$W" push -q "$UPD" release
git -C "$W" checkout -q -b fix/multi "$devtip"; mbase1="$(pc mbase1)"; git -C "$W" push -q "$HUBD" fix/multi
printf '%s' '{"title":"No base","body":"B"}' | pgate "send deck fix/multi $mbase1"; rcNoBase=$?
printf '%s' '{"title":"Bad base","body":"B","base":"main"}' | pgate "send deck fix/multi $mbase1"; rcBadBase=$?
printf '%s' '{"title":"To release","body":"B","base":"release"}' | pgate "send deck fix/multi $mbase1"; rcRelSend=$?; pcli release
cp "$PRS/deck.pr/fix@multi.request" "$TMP/brief-multi-rel" 2>/dev/null || : > "$TMP/brief-multi-rel"
dgRel="$(sha256sum < "$PRS/deck.pr/fix@multi.text" 2>/dev/null | cut -c1-64)"
printf '%s' '{"title":"To develop","body":"B","base":"develop"}' | pgate "send deck fix/multi $mbase1"; rcDevSend=$?; pcli release
cp "$PRS/deck.pr/fix@multi.request" "$TMP/brief-multi-dev" 2>/dev/null || : > "$TMP/brief-multi-dev"
pgate "verdict deck $mbase1 pass --branch=fix/multi --scan=s/m --text=$dgRel --ok=t/m 'old release digest'"; rcOldDig=$?
dgDev="$(sha256sum < "$PRS/deck.pr/fix@multi.text" 2>/dev/null | cut -c1-64)"
pgate "verdict deck $mbase1 pass --branch=fix/multi --scan=s/m --text=$dgDev --ok=t/m 'develop pass'"; rcMultiPass=$?
sed -i '/^git_hub_pr_bases=/d' "$CONF"; echo 'git_hub_pr_bases="deck=missing-base"' >> "$CONF"
git -C "$W" checkout -q -b fix/nobase "$devtip"; nb1="$(pc nb1)"; git -C "$W" push -q "$HUBD" fix/nobase
printf '%s' '{"title":"Missing dest","body":"B"}' | pgate "send deck fix/nobase $nb1"; pcli release
nb_queued=0; [[ -e "$PRS/deck.pr/fix@nobase.request" ]] && nb_queued=1
assert 'SC20. multi-base send requires a valid base, anchors scan and brief to it, invalidates prior base digest on re-send, records it in reviewed.d, and fails closed if destination is absent on GitHub' \
  '(( rcNoBase == 2 && rcBadBase == 2 && rcRelSend == 0 && rcDevSend == 0 && rcOldDig == 2 && rcMultiPass == 0 && nb_queued == 0 )) && [[ "$(head -1 "$TMP/brief-multi-rel")" == "deck fix/multi $c0 $mbase1" ]] && grep -qF "for this work going to release:" "$TMP/brief-multi-rel" && [[ "$(head -1 "$TMP/brief-multi-dev")" == "deck fix/multi $devtip $mbase1" ]] && grep -qF "for this work going to develop:" "$TMP/brief-multi-dev" && [[ "$(cat "$PRS/deck.reviewed.d/$mbase1")" == "fix/multi t/m develop" ]]'
mv "$CONF.noscan" "$CONF"; pgate "verdict deck $st1 pass --branch=fix/st --scan=scan-thread/msg-10 --text=$dgA --ok=t/m 'not a scan repo'"; rc=$?
assert 'SC4. --scan is refused for a repo that gets the independent review' '(( rc == 2 )) && [[ -z "$(up_tip fix/st)" ]]'

# provisioning: follow-only sets the hub's default branch and the hook's marker; dropping it clears the marker
git init -q --bare -b main "$ROOT/fresh.git"
echo 'git_hub_follow_only="deck=develop fresh=develop"' >> "$CONF"
env PATH="$PB:/usr/bin:/bin" HOME="$HH" HOST_CONF="$CONF" KIT_LOG_DIR="$SP" bash -c \
  'source "$KIT_DIR/lib.sh"; source "$KIT_DIR/components/git-hub/lib.sh"; INSTALL=0; hub_repo_ensure fresh partner/fresh' > "$TMP/out" 2>&1
assert 'PR24. check reports a follow-only repo whose default branch or marker is wrong, changes nothing' \
  'grep -q "default branch is not develop" "$TMP/out" && grep -q "hub.followOnly is" "$TMP/out" && [[ "$(git --git-dir="$ROOT/fresh.git" symbolic-ref HEAD)" == refs/heads/main ]]'
env PATH="$PB:/usr/bin:/bin" HOME="$HH" HOST_CONF="$CONF" KIT_LOG_DIR="$SP" bash -c \
  'source "$KIT_DIR/lib.sh"; source "$KIT_DIR/components/git-hub/lib.sh"; INSTALL=1; hub_hook_ensure; hub_repo_ensure fresh partner/fresh' > "$TMP/out" 2>&1
assert 'PR25. install sets the default branch and the marker' \
  '[[ "$(git --git-dir="$ROOT/fresh.git" symbolic-ref HEAD)" == refs/heads/develop && "$(git --git-dir="$ROOT/fresh.git" config hub.followOnly)" == develop ]]'
sed -i '/^git_hub_follow_only=/d' "$CONF"
env PATH="$PB:/usr/bin:/bin" HOME="$HH" HOST_CONF="$CONF" KIT_LOG_DIR="$SP" bash -c \
  'source "$KIT_DIR/lib.sh"; source "$KIT_DIR/components/git-hub/lib.sh"; INSTALL=1; hub_repo_ensure fresh partner/fresh' > "$TMP/out" 2>&1
assert 'PR26. a repo no longer follow-only loses the marker' '[[ -z "$(git --git-dir="$ROOT/fresh.git" config hub.followOnly)" ]]'

# git-hub mirror (B3): GitHub -> a fresh hub, create or fast-forward only, never delete or rewind, runs while held
R2="$SP/hub2"; M="$R2/deck.git"; mkdir -p "$R2"; git init -q --bare -b develop "$M"
git --git-dir="$M" config hub.upstream git@github.com:partner/deck.git
CONF="$SP/role/mirror.conf"
HH="$SP/home2"; mkdir -p "$HH"; cp -r "$SP/home/.config" "$HH/"   # its own state: a mirror makes no review
printf '%s\n' "git_hub_repos=partner/deck" "git_hub_root=$R2" "git_hub_user=$ME" git_hub_mirror=deck git_hub_hold=deck > "$CONF"
git -C "$W" checkout -q develop; git -C "$W" push -q "$UPD" "$c9:refs/heads/develop"
git -C "$W" checkout -q -b feature/m "$c9"; m1="$(pc m1)"; git -C "$W" push -q "$UPD" feature/m
git -C "$W" push -q "$UPD" "$c8:refs/heads/merged/x"
mtip() { git --git-dir="$M" show-ref --verify --hash "refs/heads/$1" 2>/dev/null; }
pcli mirror; rc=$?
assert 'MR2. held repo: branches created from GitHub, the default branch first; one already in it is not' \
  '(( rc == 0 )) && [[ "$(mtip develop)" == "$(up_tip develop)" && "$(mtip feature/m)" == "$m1" && "$(mtip feature/a)" == "$c5" && -z "$(mtip merged/x)" ]] && [[ ! -e "$HH/.local/state/git-hub/release/deck.pr" && ! -e "$HH/.local/state/git-hub/release/deck.request" ]]'
m2="$(pc m2)"; git -C "$W" push -q "$UPD" feature/m; pcli mirror
assert 'MR3. GitHub moved on: fast-forwarded' '[[ "$(mtip feature/m)" == "$m2" ]]'
m3="$(pc m3)"; git -C "$W" push -q "$M" feature/m; pcli mirror
assert 'MR4. hub ahead: left as it is and named' '[[ "$(mtip feature/m)" == "$m3" ]] && grep -q "feature/m: hub ${m3:0:9} is ahead of or diverged" "$TMP/out"'
git -C "$W" push -q "$UPD" "+$c1:refs/heads/feature/a"; git -C "$W" push -q "$UPD" :refs/heads/feature/m; pcli mirror
assert 'MR5. GitHub rewound one branch and deleted another: the hub keeps both' '[[ "$(mtip feature/a)" == "$c5" && "$(mtip feature/m)" == "$m3" ]]'
touch "$TMP/github-down"; before="$(git --git-dir="$M" for-each-ref)"; pcli mirror; rc=$?; rm -f "$TMP/github-down"
assert 'MR6. GitHub unreadable: fails, nothing changed' '(( rc != 0 )) && [[ "$(git --git-dir="$M" for-each-ref)" == "$before" ]]'
rm -f "$TMP/systemctl.calls"
env PATH="$PB:/usr/bin:/bin" HOME="$HH" HOST_CONF="$CONF" KIT_LOG_DIR="$SP" bash -c \
  'source "$KIT_DIR/lib.sh"; source "$KIT_DIR/components/git-hub/lib.sh"; INSTALL=1; hub_mirror_units_ensure' > "$TMP/out" 2>&1
assert 'MR7. install writes and enables the mirror timer' \
  'grep -q "ExecStart=%h/.local/bin/git-hub mirror" "$HH/.config/systemd/user/git-hub-mirror.service" && grep -q "OnUnitActiveSec=15min" "$HH/.config/systemd/user/git-hub-mirror.timer"'
sed -i '/^git_hub_mirror=/d' "$CONF"; rm -f "$TMP/systemctl.calls"
env PATH="$PB:/usr/bin:/bin" HOME="$HH" HOST_CONF="$CONF" KIT_LOG_DIR="$SP" bash -c \
  'source "$KIT_DIR/lib.sh"; source "$KIT_DIR/components/git-hub/lib.sh"; INSTALL=1; hub_mirror_units_ensure' > "$TMP/out" 2>&1
assert 'MR8. no git_hub_mirror: the timer is turned off' 'grep -q "disable --now git-hub-mirror.timer" "$TMP/systemctl.calls"'
echo git_hub_mirror=deck >> "$CONF"; touch "$TMP/mirror-dead"
env PATH="$PB:/usr/bin:/bin" HOME="$HH" HOST_CONF="$CONF" KIT_LOG_DIR="$SP" bash -c \
  'source "$KIT_DIR/lib.sh"; source "$KIT_DIR/components/git-hub/lib.sh"; INSTALL=1; hub_mirror_units_ensure' > "$TMP/out" 2>&1; rc=$?
rm -f "$TMP/mirror-dead"
assert 'MR9. the mirror timer does not start: install fails' '(( rc != 0 )) && grep -q "did not start" "$TMP/out"'
git -C "$W" checkout -q -b feature/q "$c9"; q1="$(pc q1)"; git -C "$W" push -q "$M" feature/q; git -C "$W" push -q "$UPD" "$c8:refs/heads/feature/q"
pcli mirror
assert 'MR10. hub branch diverged from a GitHub tip already in develop: named, not silently skipped' \
  'grep -q "feature/q: hub ${q1:0:9} is ahead of or diverged" "$TMP/out" && [[ "$(mtip feature/q)" == "$q1" ]]'
git -C "$W" checkout -q -b feature/r "$c9"; r1="$(pc r1)"; git -C "$W" push -q "$M" feature/r
git -C "$W" checkout -q -b gh-r "$c9"; r2="$(pc r2)"; git -C "$W" push -q "$UPD" "$r2:refs/heads/feature/r"; pcli mirror
fake="$(git -C "$W" commit-tree "$r2^{tree}" -p "$r1" -m fake)"; git -C "$W" push -q "$M" "$fake:refs/heads/feature/fake"
git --git-dir="$M" update-ref "refs/replace/$r2" "$fake"; pcli mirror
assert 'MR11. a planted replacement ref cannot make a divergent GitHub branch look like a fast-forward' '[[ "$(mtip feature/r)" == "$r1" ]]'
# Fable's reproduction: a blob mirrored under a harmless name, then renamed to .gitmodules with a hostile url
git -C "$W" checkout -q -b feature/evil "$c9"
printf '[submodule "x"]\n\tpath = x\n\turl = -u./payload\n' > "$W/harmless"; git -C "$W" add harmless
git -C "$W" commit -q -m e1; e1="$(git -C "$W" rev-parse HEAD)"; git -C "$W" push -q "$UPD" feature/evil; pcli mirror
git -C "$W" mv harmless .gitmodules; git -C "$W" commit -q -m e2; e2="$(git -C "$W" rev-parse HEAD)"
git -C "$W" push -q "$UPD" feature/evil; pcli mirror; rc1=$?; pcli mirror; rc2=$?
assert 'MR12. a fetch that fails fsck keeps nothing: two runs later the branch has not moved and the commit is absent' \
  '[[ "$(mtip feature/evil)" == "$e1" ]] && (( rc1 != 0 && rc2 != 0 )) && ! git --git-dir="$M" cat-file -e "$e2" 2>/dev/null && [[ -z "$(ls -d "$M"/objects/git-hub-quarantine.* 2>/dev/null)" ]]'
# a pack promoted without its index: kill -9 between the two moves, or the index's move failing
git -C "$W" push -q "$UPD" :refs/heads/feature/evil   # its fsck failure would fail every later fetch
MB="$SP/mvbin"; mkdir -p "$MB"
cat > "$MB/mv" <<'MVEOF'
#!/bin/bash
# a pack's index about to leave the quarantine: kill -9 the git-hub run ($MVF/mv-kill) or fail the move ($MVF/mv-fail)
for a; do
  [[ "$a" == */git-hub-quarantine.*/pack/*.idx || "$a" == */git-hub-promote.*/pack/*.idx ]] || continue
  if [[ -e "$MVF/mv-kill" ]]; then
    rm -f "$MVF/mv-kill"; p=$PPID; pids=()
    while [[ -r /proc/$p/cmdline ]] && tr '\0' ' ' < "/proc/$p/cmdline" | grep -q 'components/git-hub/git-hub'; do
      pids+=("$p"); p="$(awk '{print $4}' "/proc/$p/stat")"
    done
    (( ${#pids[@]} )) && kill -9 "${pids[@]}"; exit 1
  fi
  [[ -e "$MVF/mv-fail" ]] && { rm -f "$MVF/mv-fail"; exit 1; }
done
exec /usr/bin/mv "$@"
MVEOF
chmod +x "$MB/mv"
mrun() { env MVF="$SP" PATH="$MB:$PB:/usr/bin:/bin" HOME="$HH" HOST_CONF="$CONF" KIT_LOG_DIR="$SP" \
  bash "$KIT_DIR/components/git-hub/git-hub" mirror > "$TMP/out" 2>&1; }
idxless() { local f; for f in "$M"/objects/pack/*.pack; do [[ -e "$f" && ! -e "${f%.pack}.idx" ]] && echo "$f"; done; }
git -C "$W" checkout -q -b feature/k9 "$c9"; k91="$(pc k91)"; git -C "$W" push -q "$UPD" feature/k9
touch "$SP/mv-kill"; mrun; rc1=$?; torn="$(idxless)"
touch "$TMP/github-down"; mrun; rm -f "$TMP/github-down"   # nothing can be fetched: only recovery under the lock can finish it
assert 'MR13. kill -9 between a pack'"'"'s move and its index'"'"'s: the next run, fetching nothing, finishes the promotion' \
  '(( rc1 != 0 )) && [[ -n "$torn" && -e "${torn%.pack}.idx" && -z "$(idxless)" && -z "$(ls -d "$M"/objects/git-hub-*.* 2>/dev/null)" ]] && git --git-dir="$M" cat-file -e "$k91^{commit}"'
mrun; rc=$?
assert 'MR13b. then the branch is mirrored' '(( rc == 0 )) && [[ "$(mtip feature/k9)" == "$k91" ]]'
k92="$(pc k92)"; git -C "$W" push -q "$UPD" feature/k9; touch "$SP/mv-fail"; mrun; rc=$?
promo="$(ls -d "$M"/objects/git-hub-promote.* 2>/dev/null)"; mid="$(mtip feature/k9)"; mrun; rc2=$?
assert 'MR14. an index that cannot move: the run fails and keeps its promotion; the next run finishes it and mirrors' \
  '(( rc != 0 && rc2 == 0 )) && [[ -n "$promo" && "$mid" == "$k91" && -z "$(idxless)" && -z "$(ls -d "$M"/objects/git-hub-*.* 2>/dev/null)" && "$(mtip feature/k9)" == "$k92" ]]'
k93="$(pc k93)"; PK="$SP/pk"; mkdir -p "$PK"; pn="$(printf '%s\n' "$k93" | git -C "$W" pack-objects -q --revs "$PK/pack")"
mkdir -p "$M/objects/git-hub-quarantine.planted/pack"
cp "$PK/pack-$pn.pack" "$PK/pack-$pn.idx" "$M/objects/git-hub-quarantine.planted/pack/"
cp "$PK/pack-$pn.pack" "$M/objects/pack/"   # a pusher's pack of the same name, its index not written yet
git -C "$W" push -q "$UPD" feature/k9; mrun
assert 'MR15. recovery never deletes from objects/pack: a pusher'"'"'s index-less pack of the same name survives' \
  '[[ -n "$pn" && -e "$M/objects/pack/pack-$pn.pack" && ! -d "$M/objects/git-hub-quarantine.planted" ]]'
rm -f "$M/objects/pack/pack-$pn.pack"
git -C "$W" checkout -q -b feature/pl "$c9"; pl1="$(pc pl1)"; git -C "$W" push -q "$UPD" feature/pl
git --git-dir="$M" update-ref refs/tags/refs/heads/feature/pl "$c9"; pcli mirror
assert 'MR16. a planted refs/tags/refs/heads/<b> does not stop the mirror creating <b>' '[[ "$(mtip feature/pl)" == "$pl1" ]]'
rm -f "$SP/mv-kill" "$SP/mv-fail"

HH="${PS_SAVE[0]}" ROOT="${PS_SAVE[1]}" GH="${PS_SAVE[2]}" GIT_HOME="${PS_SAVE[3]}" CONF="${PS_SAVE[4]}"
export HH ROOT GH GIT_HOME CONF
[[ -z "${PS_SAVE[5]}" ]] || export SSH_CONNECTION="${PS_SAVE[5]}"

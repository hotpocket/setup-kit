# shellcheck shell=bash disable=SC2034
# Courier (components/git-hub.md, "Courier"): `github <name> <op>` through the gate posts agents' text to
# GitHub with a fixed set of calls. Real hub repo and release state; a fake GitHub API on 127.0.0.1
# (tests/git-hub-courier-fake.py) that records every request, checks Authorization and watches every
# process's argv for the token; a fake credential service.
CT="$TMP/courier"; mkdir -p "$CT/bin" "$CT/home" "$CT/hub"
CTOKEN=github_pat_synthetic_courier_test_value_0123
CTOK="$CT/home/.config/setup-kit/hub-forward-token"; CSTATE="$CT/home/.local/state/git-hub"
CRD="$CSTATE/release/coclient.reviewed.d"; CLOG="$CSTATE/release.log"
cat > "$CT/bin/systemd-creds" <<'S'
#!/bin/bash
# decrypt only, and only under the name sealed in
[[ "$1" == decrypt && "$2" == --user && "$3" == --name=* && "$5" == - ]] || exit 1
n="${3#--name=}"; v="$(cat "$4")" || exit 1; [[ "$v" == "sealed:$n:"* ]] || exit 1
printf '%s' "${v#"sealed:$n:"}" | base64 -d
S
chmod +x "$CT/bin/"*
mkdir -p "$(dirname "$CTOK")" "$CRD"
printf 'sealed:hub-forward-token:%s' "$(printf '%s' "$CTOKEN" | base64 -w0)" > "$CTOK.cred"
git init -q --bare -b main "$CT/hub/coclient.git"
git --git-dir="$CT/hub/coclient.git" config hub.upstream git@github.com:acme/coclient.git
FAKE_OWNER=$$ FAKE_TOKEN="$CTOKEN" FAKE_DIR="$CT" python3 "$KIT_DIR/tests/git-hub-courier-fake.py" &
for _ in $(seq 100); do [[ -s "$CT/port" ]] && break; sleep 0.05; done
CX=1111111111111111111111111111111111111111   # feature/x: reviewed
CU=2222222222222222222222222222222222222222   # feature/u: forwarded, never a reviewed pass
CD=3333333333333333333333333333333333333333   # develop: follow-only
CY=4444444444444444444444444444444444444444   # fix/y: reviewed
OK=beast-vm:thread-1/msg-1
echo "feature/x $OK" > "$CRD/$CX"; echo "fix/y $OK" > "$CRD/$CY"
cat > "$CT/host.conf" <<EOF
git_hub_repos=acme/coclient
git_hub_root=$CT/hub
git_hub_user=$ME
git_hub_courier=coclient
git_hub_api_url=http://127.0.0.1:$(cat "$CT/port")
git_hub_pr_branches=coclient=feature/*,fix/*
git_hub_follow_only=coclient=develop
git_hub_pr_bases=coclient=develop
git_hub_status_prefix=review/
git_hub_workflows=coclient=ci.yml,deploy.yml
git_hub_project=coclient=PVT_project1
git_hub_text_deny="claude, t3 code"
EOF
cstate() {  # baseline GitHub state, then python statements on s
  python3 - "$CT/state.json" "${1:-pass}" "$CX" "$CU" "$CD" "$CY" <<'PY'
import json, sys
path, stmt, x, u, d, y = sys.argv[1:]
mine = {'full_name': 'acme/coclient'}
s = {'branches': {'feature/x': x, 'feature/u': u, 'develop': d, 'fix/y': y},
     'pulls': {'7': {'number': 7, 'state': 'open', 'node_id': 'PR_node7',
                     'head': {'ref': 'feature/x', 'sha': x, 'repo': dict(mine)},
                     'base': {'ref': 'develop', 'repo': dict(mine)}}},
     'runs': {'11': {'id': 11, 'event': 'pull_request', 'head_sha': x}, '12': {'id': 12, 'event': 'push', 'head_sha': d}}}
pr = s['pulls']['7']
exec(stmt)
json.dump(s, open(path + '.tmp', 'w')); __import__('os').rename(path + '.tmp', path)
PY
}
cg() {  # cg <op> <payload> [name]: one courier call through the forced command; fresh request log
  cstate "${CSTATE_STMT:-pass}"; : > "$CT/requests.jsonl"
  printf '%s' "$2" | env PATH="$CT/bin:/usr/bin:/bin" HOME="$CT/home" HOST_CONF="$CT/host.conf" KIT_LOG_DIR="$CT" \
    SSH_ORIGINAL_COMMAND="github ${3:-coclient} $1" bash "$KIT_DIR/components/git-hub/git-hub" gate > "$CT/stdout" 2> "$CT/stderr"
  CRC=$?; cat "$CT/stdout" "$CT/stderr" > "$TMP/out"
}
creq() {  # creq <python expression over r, the requests this call made>
  python3 - "$CT/requests.jsonl" "$1" <<'PY'
import json, sys
r = [json.loads(l) for l in open(sys.argv[1])]
sys.exit(0 if eval(sys.argv[2]) else 1)
PY
}
cout() {  # cout <python expression over o, the JSON the caller got>
  python3 - "$CT/stdout" "$1" <<'PY'
import json, sys
try:
    o = json.load(open(sys.argv[1]))
except ValueError:
    sys.exit(1)
sys.exit(0 if eval(sys.argv[2]) else 1)
PY
}
writes() { creq "any(x['method'] != 'GET' for x in r)"; }
refused() {  # refused <stderr pattern>: exit 2, one stderr line naming why, no write reached GitHub
  (( CRC == 2 )) && [[ "$(wc -l < "$CT/stderr")" == 1 ]] && grep -q "refused.*$1" "$CT/stderr" && ! writes
}
logged() { tail -1 "$CLOG" | grep -q "coclient courier $1"; }
R='/repos/acme/coclient'

# ---- each op's happy path
cg pr-open '{"head":"feature/x","base":"develop","title":"Add the parser","body":"Body text here","draft":true,"ok":"'$OK'"}'
assert 'CO01. pr-open: reviewed head, allowed base -> POST pulls, logged first with sha and ok, never the text' \
  '(( CRC == 0 )) && cout "o == {\"number\": 7, \"html_url\": \"https://github.example/acme/coclient/pull/7\", \"state\": \"open\"}" \
   && creq "r[-1][\"method\"] == \"POST\" and r[-1][\"path\"] == \"$R/pulls\" and r[-1][\"body\"] == {\"title\": \"Add the parser\", \"head\": \"feature/x\", \"base\": \"develop\", \"body\": \"Body text here\", \"draft\": True}" \
   && logged "pr-open head=feature/x base=develop sha=$CX ok=$OK" && ! grep -q "Add the parser\|Body text" "$CLOG"'
CTD="$CSTATE/release/coclient.text.d"; mkdir -p "$CTD"; printf '%s' '{"title":"Sent title","body":"Sent body"}' > "$CTD/$CX"
cg pr-open '{"head":"feature/x","base":"develop","title":"Other title","body":"Other body","draft":false,"ok":"'$OK'"}'; rcT=$CRC
cg pr-open '{"head":"feature/x","base":"develop","draft":false,"ok":"'$OK'"}'
assert 'SC6. a sha sent with its PR text: pr-open posts that text verbatim and refuses other text' \
  '(( rcT == 2 && CRC == 0 )) && creq "r[-1][\"method\"] == \"POST\" and r[-1][\"body\"][\"title\"] == \"Sent title\" and r[-1][\"body\"][\"body\"] == \"Sent body\""'
cg pr-edit '{"number":7,"title":"Swapped after the scan","ok":"'$OK'"}'
assert 'SC12. pr-edit cannot replace the scanned title or body of a pull request' '(( CRC == 2 )) && refused "new send"'
cg issue-edit '{"number":7,"body":"Swapped through the issue endpoint","ok":"'$OK'"}'; rcI=$CRC
cg issue-edit '{"number":9,"title":"A plain issue","ok":"'$OK'"}'
assert 'SC14. issue-edit cannot replace a scanned pull request'"'"'s text either; a plain issue still edits' \
  '(( rcI == 2 && CRC == 0 )) && creq "r[-1][\"method\"] == \"PATCH\" and r[-1][\"path\"] == \"$R/issues/9\""'
cg pr-text '{"number":7,"ok":"'$OK'"}'
assert 'SC15. pr-text posts exactly the kept text to the open pull request at its reviewed head' \
  '(( CRC == 0 )) && creq "r[-1][\"method\"] == \"PATCH\" and r[-1][\"path\"] == \"$R/pulls/7\" and r[-1][\"body\"] == {\"title\": \"Sent title\", \"body\": \"Sent body\"}" && logged "pr-text #7 sha=$CX ok=$OK"'
rm -f "$CTD/$CX"
cg pr-edit '{"number":7,"title":"Better title","state":"closed","ok":"'$OK'"}'
assert 'CO02. pr-edit: PATCH pulls/7 with only the given fields (a title or body edit reads the pull request first)' \
  '(( CRC == 0 )) && cout "o[\"state\"] == \"closed\"" && creq "[x[\"method\"] for x in r if x[\"method\"] != \"GET\"] == [\"PATCH\"] and r[-1][\"path\"] == \"$R/pulls/7\" and r[-1][\"body\"] == {\"title\": \"Better title\", \"state\": \"closed\"}" && logged "pr-edit #7 sha=- ok=$OK"'
cg pr-ready '{"number":7,"ok":"'$OK'"}'
assert 'CO03. pr-ready: node id from GET, fixed markPullRequestReadyForReview mutation' \
  '(( CRC == 0 )) && cout "o[\"draft\"] is False" && creq "r[-1][\"path\"] == \"/graphql\" and \"markPullRequestReadyForReview\" in r[-1][\"body\"][\"query\"] and r[-1][\"body\"][\"variables\"] == {\"id\": \"PR_node7\"}"'
cg pr-merge '{"number":7,"sha":"'$CX'","method":"squash","title":"Squash title","message":"Squash message","ok":"'$OK'"}'
assert 'CO04. pr-merge: checks the pull request, PUT merge with the expected sha' \
  '(( CRC == 0 )) && cout "o[\"merged\"] is True" && creq "r[-1][\"method\"] == \"PUT\" and r[-1][\"path\"] == \"$R/pulls/7/merge\" and r[-1][\"body\"] == {\"sha\": \"$CX\", \"merge_method\": \"squash\", \"commit_title\": \"Squash title\", \"commit_message\": \"Squash message\"}" \
   && logged "pr-merge #7 feature/x method=squash sha=$CX ok=$OK"'
cg comment '{"number":7,"body":"A comment","ok":"'$OK'"}'
assert 'CO05. comment: POST issues/7/comments' \
  '(( CRC == 0 )) && creq "r == [r[0]] and r[0][\"method\"] == \"POST\" and r[0][\"path\"] == \"$R/issues/7/comments\" and r[0][\"body\"] == {\"body\": \"A comment\"}"'
cg pr-review-comment '{"number":7,"body":"Review notes","ok":"'$OK'"}'
assert 'CO06. pr-review-comment: event COMMENT only' \
  '(( CRC == 0 )) && creq "r[0][\"path\"] == \"$R/pulls/7/reviews\" and r[0][\"body\"] == {\"body\": \"Review notes\", \"event\": \"COMMENT\"}"'
cg issue-open '{"title":"A bug","body":"Steps","labels":["bug","p2"],"ok":"'$OK'"}'
assert 'CO07. issue-open: POST issues with labels' \
  '(( CRC == 0 )) && cout "o[\"number\"] == 9" && creq "r[0][\"path\"] == \"$R/issues\" and r[0][\"body\"] == {\"title\": \"A bug\", \"body\": \"Steps\", \"labels\": [\"bug\", \"p2\"]}"'
cg issue-edit '{"number":9,"state":"closed","labels":[],"ok":"'$OK'"}'
assert 'CO08. issue-edit: PATCH issues/9' \
  '(( CRC == 0 )) && creq "r[0][\"method\"] == \"PATCH\" and r[0][\"path\"] == \"$R/issues/9\" and r[0][\"body\"] == {\"state\": \"closed\", \"labels\": []}"'
cg status '{"sha":"'$CX'","state":"success","context":"review/independent","description":"Passed","target_url":"https://example.org/r/1","ok":"'$OK'"}'
assert 'CO09. status: reviewed sha, prefixed context -> POST statuses/<sha>' \
  '(( CRC == 0 )) && creq "r[0][\"path\"] == \"$R/statuses/$CX\" and r[0][\"body\"][\"context\"] == \"review/independent\"" && logged "status context=review/independent state=success sha=$CX"'
cg project-add '{"content_id":"I_issue9","ok":"'$OK'"}'
assert 'CO10. project-add: fixed addProjectV2ItemById, project id from config' \
  '(( CRC == 0 )) && cout "o == {\"item_id\": \"PVTI_new\"}" && creq "\"addProjectV2ItemById\" in r[-1][\"body\"][\"query\"] and r[-1][\"body\"][\"variables\"] == {\"p\": \"PVT_project1\", \"c\": \"I_issue9\"}"'
cg project-add '{"content_id":"I_elsewhere","ok":"'$OK'"}'
assert 'CO62. project-add refused for an issue in another repository (only the read query reached GitHub)' \
  '(( CRC == 2 )) && grep -q "not an issue or pull request in" "$CT/stderr" && ! creq "any(\"addProjectV2ItemById\" in str(x[\"body\"]) for x in r)"'
cg project-set '{"item_id":"PVTI_1","field_id":"PVTSSF_2","option_id":"f75ad846","ok":"'$OK'"}'
assert 'CO11. project-set: fixed single-select updateProjectV2ItemFieldValue' \
  '(( CRC == 0 )) && creq "\"singleSelectOptionId\" in r[-1][\"body\"][\"query\"] and r[-1][\"body\"][\"variables\"] == {\"p\": \"PVT_project1\", \"i\": \"PVTI_1\", \"f\": \"PVTSSF_2\", \"o\": \"f75ad846\"}"'
for item in PVTI_other PVTI_draft PVTI_board2; do
  cg project-set '{"item_id":"'$item'","field_id":"PVTSSF_2","option_id":"f75ad846","ok":"'$OK'"}'
  assert "CO63. project-set refused for $item (another repo, a draft, another board): nothing sent" \
    '(( CRC == 2 )) && grep -q "is not an issue or pull request of" "$CT/stderr" && ! creq "any(\"updateProjectV2ItemFieldValue\" in str(x[\"body\"]) for x in r)"'
done
cg workflow-run '{"workflow":"ci.yml","ref":"develop","inputs":{"level":"full"},"ok":"'$OK'"}'
assert 'CO12. workflow-run on the follow-only branch: dispatch' \
  '(( CRC == 0 )) && creq "r[-1][\"path\"] == \"$R/actions/workflows/ci.yml/dispatches\" and r[-1][\"body\"] == {\"ref\": \"develop\", \"inputs\": {\"level\": \"full\"}}" && logged "workflow-run ci.yml ref=develop sha=$CD"'
cg workflow-run '{"workflow":"deploy.yml","ref":"fix/y","ok":"'$OK'"}'
assert 'CO13. workflow-run on a branch whose GitHub head is a reviewed pass of it' \
  '(( CRC == 0 )) && creq "r[-1][\"path\"] == \"$R/actions/workflows/deploy.yml/dispatches\""'
cg run-rerun '{"run_id":11,"ok":"'$OK'"}'
assert 'CO14. run-rerun of a pull_request run' \
  '(( CRC == 0 )) && creq "r[0][\"method\"] == \"GET\" and r[-1][\"method\"] == \"POST\" and r[-1][\"path\"] == \"$R/actions/runs/11/rerun\""'
cg get '{"path":"/repos/acme/coclient/pulls/7?per_page=5"}'
assert 'CO15. get: prints the body, path anchored at the upstream, no log line' \
  '(( CRC == 0 )) && cout "o[\"number\"] == 7" && creq "r == [r[0]] and r[0][\"method\"] == \"GET\" and r[0][\"path\"] == \"$R/pulls/7?per_page=5\"" && ! logged get'
assert 'CO16. the sealed token reaches GitHub in Authorization (the fake answers 401 otherwise)' 'creq "r and all(x[\"auth\"] for x in r)"'

# ---- refusals
echo 'git_hub_hold=coclient' >> "$CT/host.conf"
cg comment '{"number":7,"body":"x","ok":"'$OK'"}'; hold_rc=$CRC; hold_writes=0; writes && hold_writes=1
cg get '{"path":"/repos/acme/coclient"}'
sed -i '/^git_hub_hold=/d' "$CT/host.conf"
assert 'CO17. held: writes refused, reads still served' '(( hold_rc == 1 && hold_writes == 0 && CRC == 0 )) && cout "o[\"full_name\"] == \"acme/coclient\""'
cg comment '{"number":7,"body":"x"}'
assert 'CO18. write without ok refused' 'refused "comment needs ok"'
cg comment '{"number":7,"body":"x","ok":"no slash here"}'
assert 'CO19. ok not a <thread>/<message> reference refused' 'refused "ok must name"'
mv "$CLOG" "$CLOG.keep"; mkdir "$CLOG"
cg comment '{"number":7,"body":"x","ok":"'$OK'"}'
rmdir "$CLOG"; mv "$CLOG.keep" "$CLOG"
assert 'CO20. release.log unwritable: refused before any API call' \
  '(( CRC != 0 )) && grep -q "cannot write release.log" "$CT/stderr" && [[ ! -s "$CT/requests.jsonl" ]]'
CSTATE_STMT='pr["head"]["repo"]["full_name"] = "evil/coclient"' cg pr-merge '{"number":7,"sha":"'$CX'","method":"merge","ok":"'$OK'"}'
assert 'CO21. merge refused for a fork head' 'refused "fork"'
CSTATE_STMT='pr["head"]["ref"] = "fix/y"' cg pr-merge '{"number":7,"sha":"'$CX'","method":"merge","ok":"'$OK'"}'
assert 'CO22. merge refused when the head branch is not the one reviewed.d names' 'refused "head branch is not feature/x"'
CSTATE_STMT='pr["head"]["sha"] = "'$CU'"' cg pr-merge '{"number":7,"sha":"'$CU'","method":"merge","ok":"'$OK'"}'
assert 'CO23. merge refused for a head sha not in reviewed.d' 'refused "no reviewed pass"'
CSTATE_STMT='pr["head"]["sha"] = "'$CY'"' cg pr-merge '{"number":7,"sha":"'$CX'","method":"merge","ok":"'$OK'"}'
assert 'CO24. merge refused when the pull request head moved off the expected sha' 'refused "head is not"'
CSTATE_STMT='pr["base"]["ref"] = "main"' cg pr-merge '{"number":7,"sha":"'$CX'","method":"merge","ok":"'$OK'"}'
assert 'CO25. merge refused for a base outside git_hub_pr_bases' 'refused "base main is not"'
cg pr-merge '{"number":7,"sha":"'$CX'","method":"rebase","ok":"'$OK'"}'
assert 'CO26. merge refused for the rebase method' 'refused "never rebase"'
cg pr-merge '{"number":7,"sha":"'$CX'","method":"squash","ok":"'$OK'"}'
assert 'CO60. merge refused without title and message (GitHub would write unchecked text)' 'refused "needs title and message"'
cg get '{"path":"/repos/acme/coclient/pulls/7?head=acme:feature/x"}'
assert 'CO61. get: a query value may hold a literal slash' '(( CRC == 0 )) && creq "r[0][\"path\"] == \"$R/pulls/7?head=acme:feature/x\""'
cg pr-open '{"head":"feature/u","base":"develop","title":"t","body":"b","draft":false,"ok":"'$OK'"}'
assert 'CO27. pr-open refused when the head sha is not a reviewed pass' 'refused "no reviewed pass"'
cg pr-open '{"head":"develop","base":"develop","title":"t","body":"b","draft":false,"ok":"'$OK'"}'
assert 'CO28. pr-open refused for a head outside git_hub_pr_branches' 'refused "not a pull request branch"'
cg pr-open '{"head":"feature/x","base":"main","title":"t","body":"b","draft":false,"ok":"'$OK'"}'
assert 'CO29. pr-open refused for a base outside git_hub_pr_bases' 'refused "base main is not"'
cg pr-edit '{"number":7,"base":"main","ok":"'$OK'"}'
assert 'CO30. pr-edit refused for a base outside git_hub_pr_bases' 'refused "base main is not"'
cg status '{"sha":"'$CU'","state":"success","context":"review/independent","ok":"'$OK'"}'
assert 'CO31. status refused at an unreviewed sha' 'refused "no reviewed pass"'
cg status '{"sha":"'$CX'","state":"success","context":"ci/build","ok":"'$OK'"}'
assert 'CO32. status refused for a context without git_hub_status_prefix' 'refused "git_hub_status_prefix"'
cg workflow-run '{"workflow":"evil.yml","ref":"develop","ok":"'$OK'"}'
assert 'CO33. workflow not in git_hub_workflows refused' 'refused "not in git_hub_workflows"'
cg workflow-run '{"workflow":"ci.yml","ref":"feature/u","ok":"'$OK'"}'
assert 'CO34. workflow-run refused on a branch that is not a reviewed pass' 'refused "no reviewed pass"'
cg run-rerun '{"run_id":12,"ok":"'$OK'"}'
assert 'CO35. rerun of a push-event run refused' 'refused "not a pull_request run"'
cg pr-review-comment '{"number":7,"body":"ok","event":"APPROVE","ok":"'$OK'"}'
assert 'CO36. a review cannot approve: event is an unknown key' 'refused "unknown key"'
cg get '{"path":"/repos/acme/coclient/../../user"}'
assert 'CO37. get refused for ".."' '(( CRC == 2 )) && grep -q "refused.*\.\." "$CT/stderr" && [[ ! -s "$CT/requests.jsonl" ]]'
cg get '{"path":"/repos/acme/coclient/pulls%2F7"}'
assert 'CO38. get refused for "%"' '(( CRC == 2 )) && grep -q "refused.*%" "$CT/stderr" && [[ ! -s "$CT/requests.jsonl" ]]'
cg get '{"path":"/repos/acme/coclient-private/pulls"}'
assert 'CO39. get refused for another repo' '(( CRC == 2 )) && grep -q "refused.*not under" "$CT/stderr" && [[ ! -s "$CT/requests.jsonl" ]]'
cg get '{"path":"/repos/acme/coclient/redirect"}'
assert 'CO40. get: a redirect is not followed with the token' \
  '(( CRC == 1 )) && grep -q "redirect" "$CT/stderr" && creq "len(r) == 1 and r[0][\"path\"] == \"$R/redirect\""'
cg get '{"path":"/repos/acme/coclient/big"}'
assert 'CO41. get: a response over 1 MB is refused, not printed' '(( CRC == 1 )) && grep -q "over 1 MB" "$CT/stderr" && [[ ! -s "$CT/stdout" ]]'
cg pr-open '{"head":"feature/x","base":"develop","title":"Written with CLAUDE","body":"b","draft":false,"ok":"'$OK'"}'
assert 'CO42. text deny: a denied term in any case is refused' 'refused "title names \"claude\""'
cg comment '{"number":7,"body":"Thanks: claudette and st3 codes","ok":"'$OK'"}'
assert 'CO43. text deny matches whole words and phrases only' '(( CRC == 0 ))'
cg comment '{"number":7,"body":"via T3\n  Code","ok":"'$OK'"}'
assert 'CO44. text deny: a multi-word term is refused' 'refused "body names \"t3 code\""'
cg comment '{"number":7,"body":"x","ok":"'$OK'","extra":1}'
assert 'CO45. unknown key refused' 'refused "unknown key"'
cg comment '{"number":"7","body":"x","ok":"'$OK'"}'
assert 'CO46. wrong type refused' 'refused "number must be a positive integer"'
cg issue-open '{"title":"'"$(printf 'a%.0s' $(seq 257))"'","body":"b","ok":"'$OK'"}'
assert 'CO47. over-long title refused' 'refused "title is over 256"'
cg comment '{"number":7,"body":"'"$(head -c 65537 /dev/zero | tr '\0' a)"'","ok":"'$OK'"}'
assert 'CO48. over-long body refused' 'refused "body is over 65536"'
cbig="$(head -c 60000 /dev/zero | tr '\0' a)"
cg workflow-run '{"workflow":"ci.yml","ref":"develop","inputs":{"a":"'$cbig'","b":"'$cbig'","c":"'$cbig'","d":"'$cbig'","e":"'$cbig'"},"ok":"'$OK'"}'
assert 'CO49. payload over 256 KB refused' 'refused "over 256 KB"'
cg comment '{"number":7,"body":"x","body":"y","ok":"'$OK'"}'
assert 'CO50. a repeated key refused' 'refused "repeats a key"'
cg comment '{"number":7,"body":"x","ok":"'$OK'"}' books
assert 'CO51. a repo outside git_hub_repos refused at the gate' '(( CRC == 2 )) && grep -q "gate: refused" "$CT/stderr"'
sed -i 's/^git_hub_courier=.*/git_hub_courier=/' "$CT/host.conf"
cg comment '{"number":7,"body":"x","ok":"'$OK'"}'
sed -i 's/^git_hub_courier=.*/git_hub_courier=coclient/' "$CT/host.conf"
assert 'CO52. a repo outside git_hub_courier refused' '(( CRC == 2 )) && grep -q "not served" "$CT/stderr" && [[ ! -s "$CT/requests.jsonl" ]]'
cg tag-create '{"ok":"'$OK'"}'
assert 'CO53. an op outside the list refused' '(( CRC == 2 )) && grep -q "gate: refused" "$CT/stderr" && [[ ! -s "$CT/requests.jsonl" ]]'
echo garbage > "$CTOK.acme.cred"
cg get '{"path":"/repos/acme/coclient"}'
rm "$CTOK.acme.cred"
assert 'CO54. an owner token that will not decrypt fails closed, never the default token' \
  '(( CRC == 1 )) && grep -q "token-set acme" "$CT/stderr" && [[ ! -s "$CT/requests.jsonl" ]]'
cg issue-open '{"title":"Echo this title","body":"b","ok":"'$OK'"}'
assert 'CO55. a GitHub error is one line that never echoes the payload text' \
  '(( CRC == 1 )) && [[ "$(wc -l < "$CT/stderr")" == 1 ]] && grep -q "GitHub 422" "$CT/stderr" && ! grep -q "Echo this title" "$CT/stderr"'
cg issue-open '{"title":"Refuse this","body":"b","ok":"'$OK'"}'
assert 'CO70. a 4xx prints the permission and SSO reply headers, one line, no other header' \
  '(( CRC == 1 )) && [[ "$(wc -l < "$CT/stderr")" == 1 ]] && grep -qF "GitHub 403 on POST [x-accepted-github-permissions: issues=write] [x-github-sso: partial-results; organizations=1]: Resource not accessible by personal access token" "$CT/stderr" && ! grep -q "never-shown" "$CT/stderr"'
cg issue-open '{"title":"Reflect this","body":"b","ok":"'$OK'"}'
assert 'CO71. a reply header echoing the token: scrubbed before the clip, and a long message never crowds out the reasons' \
  '(( CRC == 1 )) && ! grep -qF "${CTOKEN:0:10}" "$CT/stderr" && grep -qF "[x-github-sso: required]" "$CT/stderr"'
sed -i 's/^git_hub_text_deny=.*/git_hub_text_deny=/' "$CT/host.conf"
cg comment '{"number":7,"body":"x","ok":"'$OK'"}'
sed -i 's/^git_hub_text_deny=.*/git_hub_text_deny="claude, t3 code"/' "$CT/host.conf"
assert 'CO56. no git_hub_text_deny: text is never posted' 'refused "git_hub_text_deny is unset"'
CZ=5555555555555555555555555555555555555555; echo "feature/x $OK" > "$CRD/$CZ"
CSTATE_STMT="s['flip'] = {'feature/x': '$CZ'}" cg pr-open '{"head":"feature/x","base":"develop","title":"t","body":"b","draft":false,"ok":"'$OK'"}'
rm "$CRD/$CZ"
assert 'CO59. the head moved between the logged line and the write: refused, nothing sent' 'refused "changed after it was logged"'

# ---- approved destination base binding in reviewed.d (a4093c63 follow-up)
sed -i 's/^git_hub_pr_bases=.*/git_hub_pr_bases=coclient=develop,release/' "$CT/host.conf"
echo "feature/x $OK develop" > "$CRD/$CX"
cg pr-open '{"head":"feature/x","base":"release","title":"t","body":"b","draft":false,"ok":"'$OK'"}'; rcO1=$CRC; cp "$CT/stderr" "$CT/err-o1"
cg pr-open '{"head":"feature/x","base":"develop","title":"t","body":"b","draft":false,"ok":"'$OK'"}'; rcO2=$CRC
assert 'CO72. multi-base pr-open enforces the approved base in reviewed.d, refusing another allowed base' \
  '(( rcO1 == 2 && rcO2 == 0 )) && grep -q "approved base for" "$CT/err-o1"'
cg pr-edit '{"number":7,"base":"release","ok":"'$OK'"}'; rcE1=$CRC; cp "$CT/stderr" "$CT/err-e1"
cg pr-edit '{"number":7,"base":"develop","ok":"'$OK'"}'; rcE2=$CRC
assert 'CO73. multi-base pr-edit base enforces the approved base in reviewed.d and binds head sha in release.log' \
  '(( rcE1 == 2 && rcE2 == 0 )) && grep -q "approved base for" "$CT/err-e1" && logged "pr-edit #7 base=develop sha=$CX ok=$OK"'
CSTATE_STMT='pr["head"]["sha"] = "'$CU'"' cg pr-edit '{"number":7,"base":"develop","ok":"'$OK'"}'; rcEu=$CRC
CSTATE_STMT='pr["head"]["repo"]["full_name"] = "evil/coclient"' cg pr-edit '{"number":7,"base":"develop","ok":"'$OK'"}'; rcEf=$CRC
CSTATE_STMT='pr["head"]["ref"] = "fix/y"' cg pr-edit '{"number":7,"base":"develop","ok":"'$OK'"}'; rcEb=$CRC
assert 'CO74. pr-edit base refuses unreviewed head, fork head, or mismatched head branch' \
  '(( rcEu == 2 && rcEf == 2 && rcEb == 2 ))'
CSTATE_STMT='pr["base"]["ref"] = "release"' cg pr-merge '{"number":7,"sha":"'$CX'","method":"squash","title":"T","message":"M","ok":"'$OK'"}'
assert 'CO75. multi-base pr-merge refuses a PR targeting another allowed base than reviewed.d recorded' \
  'refused "approved base for"'
mkdir -p "$CTD"; printf '%s' '{"title":"Sent title","body":"Sent body","base":"develop"}' > "$CTD/$CX"
CSTATE_STMT='pr["base"]["ref"] = "release"' cg pr-text '{"number":7,"ok":"'$OK'"}'
rm -f "$CTD/$CX"
assert 'CO76. multi-base pr-text refuses a PR targeting another allowed base than reviewed.d recorded' \
  'refused "approved base for"'
echo "feature/x $OK" > "$CRD/$CX"   # legacy 2-field reviewed.d record (no approved base)
cg pr-open '{"head":"feature/x","base":"develop","title":"t","body":"b","draft":false,"ok":"'$OK'"}'; rcLo=$CRC
cg pr-edit '{"number":7,"base":"develop","ok":"'$OK'"}'; rcLe=$CRC
cg pr-merge '{"number":7,"sha":"'$CX'","method":"squash","title":"T","message":"M","ok":"'$OK'"}'; rcLm=$CRC
echo "feature/x $OK" > "$CRD/$CX"; sed -i 's/^git_hub_pr_bases=.*/git_hub_pr_bases=coclient=develop/' "$CT/host.conf"
assert 'CO77. under multi-base config, a legacy 2-field reviewed.d record with no approved base fails closed on pr-open, pr-edit base, and pr-merge' \
  '(( rcLo == 2 && rcLe == 2 && rcLm == 2 ))'

# ---- the token: never in argv, output or logs
cg get '{"path":"/repos/acme/coclient"}'; argv_clean=0; creq 'r and not any(x["leak"] for x in r)' && argv_clean=1
python3 -c 'import time; time.sleep(5)' "$CTOKEN" & planted=$!
cg get '{"path":"/repos/acme/coclient"}'; argv_seen=0; creq 'r and all(x["leak"] for x in r)' && argv_seen=1
kill "$planted" 2>/dev/null; wait "$planted" 2>/dev/null
assert 'CO57. the token is in no process argv while GitHub is called (the watch sees a planted one)' '(( argv_clean && argv_seen ))'
assert 'CO58. the token is in no output, log or state file' '! grep -rqF "$CTOKEN" "$CT/stdout" "$CT/stderr" "$CSTATE" && ! grep -qF "$CTOKEN" "$CT/requests.jsonl"'

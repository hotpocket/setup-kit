#!/usr/bin/python3
"""Fake GitHub API for tests/git-hub-courier.inc.sh: 127.0.0.1, a random port written to $FAKE_DIR/port.

Every request is one JSON line in $FAKE_DIR/requests.jsonl: method, path, whether Authorization carried
the expected token (FAKE_TOKEN, from the environment), the JSON body, and whether any process's argv held
the token while the request was served. Answers come from $FAKE_DIR/state.json, read per request.
Exits when the test shell (FAKE_OWNER) is gone.
"""
import json
import os
import re
from http.server import BaseHTTPRequestHandler, HTTPServer

D = os.environ['FAKE_DIR']
TOKEN = os.environ['FAKE_TOKEN'].encode()
OWNER = int(os.environ['FAKE_OWNER'])
REPO = '/repos/acme/coclient'
REPO_NAME = 'acme/coclient'


def argv_leak():
    for pid in os.listdir('/proc'):
        if pid.isdigit():
            try:
                with open(f'/proc/{pid}/cmdline', 'rb') as f:
                    if TOKEN in f.read():
                        return True
            except OSError:
                pass
    return False


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def answer(self, code, obj=None, raw=None, headers=()):
        data = raw if raw is not None else (b'' if obj is None else json.dumps(obj).encode())
        self.send_response(code)
        for k, v in headers:
            self.send_header(k, v)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def handle_any(self):
        n = int(self.headers.get('Content-Length') or 0)
        raw = self.rfile.read(n) if n else b''
        try:
            body = json.loads(raw) if raw else None
        except ValueError:
            body = 'not json'
        auth = self.headers.get('Authorization') == 'Bearer ' + TOKEN.decode()
        with open(os.path.join(D, 'requests.jsonl'), 'a') as f:
            f.write(json.dumps({'method': self.command, 'path': self.path, 'auth': auth, 'body': body,
                                'leak': argv_leak()}) + '\n')
        if not auth:
            return self.answer(401, {'message': 'Bad credentials'})
        with open(os.path.join(D, 'state.json')) as f:
            st = json.load(f)
        m, p = self.command, self.path.split('?')[0]
        url = 'https://github.example/acme/coclient'
        if m == 'GET' and p == REPO:
            return self.answer(200, {'full_name': 'acme/coclient'})
        if m == 'GET' and p == REPO + '/redirect':
            return self.answer(302, headers=[('Location', f'http://127.0.0.1:{self.server.server_port}/elsewhere')])
        if p == '/elsewhere':
            return self.answer(200, {'followed': True})
        if m == 'GET' and p == REPO + '/big':
            return self.answer(200, raw=b'x' * (1 << 20 + 1))
        if m == 'GET' and p.startswith(REPO + '/git/ref/heads/'):
            b = p[len(REPO + '/git/ref/heads/'):]
            sha = st['branches'].get(b)
            if b in st.get('flip', {}):   # the branch moves on GitHub right after this read
                st['branches'][b] = st['flip'].pop(b)
                with open(os.path.join(D, 'state.json.tmp'), 'w') as f:
                    json.dump(st, f)
                os.rename(os.path.join(D, 'state.json.tmp'), os.path.join(D, 'state.json'))
            return self.answer(200, {'object': {'sha': sha, 'type': 'commit'}}) if sha else self.answer(404, {'message': 'Not Found'})
        if m == 'POST' and p == REPO + '/pulls':
            return self.answer(201, {'number': 7, 'html_url': url + '/pull/7', 'state': 'open'})
        g = re.fullmatch(re.escape(REPO) + r'/pulls/(\d+)', p)
        if g and m == 'GET':
            pr = st['pulls'].get(g.group(1))
            return self.answer(200, pr) if pr else self.answer(404, {'message': 'Not Found'})
        if g and m == 'PATCH':
            return self.answer(200, {'number': int(g.group(1)), 'html_url': url + '/pull/' + g.group(1),
                                     'state': body.get('state', 'open')})
        if m == 'PUT' and re.fullmatch(re.escape(REPO) + r'/pulls/\d+/merge', p):
            return self.answer(200, {'merged': True, 'sha': 'f' * 40, 'message': 'merged'})
        if m == 'POST' and re.fullmatch(re.escape(REPO) + r'/issues/\d+/comments', p):
            return self.answer(201, {'id': 1, 'html_url': url + '/pull/7#issuecomment-1'})
        if m == 'POST' and re.fullmatch(re.escape(REPO) + r'/pulls/\d+/reviews', p):
            return self.answer(200, {'id': 2, 'html_url': url + '/pull/7#review-2', 'state': 'COMMENTED'})
        if m == 'POST' and p == REPO + '/issues':
            if 'Reflect' in body.get('title', ''):   # a header echoing the token across the 150-character clip
                return self.answer(403, {'message': 'm' * 400}, headers=[
                    ('X-Accepted-GitHub-Permissions', 'p' * 140 + TOKEN.decode()), ('X-GitHub-SSO', 'required')])
            if 'Refuse' in body.get('title', ''):   # a 403 that names why, plus a header that is never printed
                return self.answer(403, {'message': 'Resource not accessible by personal access token'}, headers=[
                    ('X-Accepted-GitHub-Permissions', 'issues=write'), ('X-GitHub-SSO', 'partial-results; organizations=1'),
                    ('X-Other', 'never-shown')])
            if 'Echo' in body.get('title', ''):
                return self.answer(422, {'message': 'Validation Failed',
                                         'errors': [{'message': 'title ' + body['title'] + ' rejected'}]})
            return self.answer(201, {'number': 9, 'html_url': url + '/issues/9', 'state': 'open'})
        g = re.fullmatch(re.escape(REPO) + r'/issues/(\d+)', p)
        if g and m == 'GET':   # GitHub's issue view of a pull request carries pull_request
            d = {'number': int(g.group(1))}
            if g.group(1) in st['pulls']:
                d['pull_request'] = {'url': url + '/pull/' + g.group(1)}
            return self.answer(200, d)
        if g and m == 'PATCH':
            return self.answer(200, {'number': int(g.group(1)), 'html_url': url + '/issues/' + g.group(1),
                                     'state': body.get('state', 'open')})
        if m == 'POST' and p.startswith(REPO + '/statuses/'):
            return self.answer(201, {'state': body['state'], 'context': body['context']})
        if m == 'POST' and p == '/graphql':
            q, v = body['query'], body['variables']
            if 'markPullRequestReadyForReview' in q:
                return self.answer(200, {'data': {'markPullRequestReadyForReview': {'pullRequest': {
                    'number': 7, 'isDraft': False, 'url': url + '/pull/7'}}}})
            if 'node(id: $i)' in q:
                items = {'PVTI_1': ('PVT_project1', 'Issue', REPO_NAME), 'PVTI_other': ('PVT_project1', 'Issue', 'acme/other'),
                         'PVTI_draft': ('PVT_project1', 'DraftIssue', None), 'PVTI_board2': ('PVT_board2', 'Issue', REPO_NAME)}
                it = items.get(v['i'])
                node = it and {'__typename': 'ProjectV2Item', 'project': {'id': it[0]},
                               'content': {'__typename': it[1], **({'repository': {'nameWithOwner': it[2]}} if it[2] else {})}}
                return self.answer(200, {'data': {'node': node}})
            if 'node(id: $c)' in q:
                home = {'I_issue9': ('Issue', REPO_NAME), 'I_elsewhere': ('Issue', 'acme/other')}.get(v['c'])
                return self.answer(200, {'data': {'node': home and {'__typename': home[0],
                                                                  'repository': {'nameWithOwner': home[1]}}}})
            if 'addProjectV2ItemById' in q:
                return self.answer(200, {'data': {'addProjectV2ItemById': {'item': {'id': 'PVTI_new'}}}})
            if 'updateProjectV2ItemFieldValue' in q:
                return self.answer(200, {'data': {'updateProjectV2ItemFieldValue': {'projectV2Item': {'id': v['i']}}}})
            return self.answer(200, {'errors': [{'message': 'unknown query'}]})
        if m == 'POST' and re.fullmatch(re.escape(REPO) + r'/actions/workflows/[^/]+/dispatches', p):
            return self.answer(204)
        g = re.fullmatch(re.escape(REPO) + r'/actions/runs/(\d+)', p)
        if g and m == 'GET':
            run = st['runs'].get(g.group(1))
            return self.answer(200, run) if run else self.answer(404, {'message': 'Not Found'})
        if m == 'POST' and re.fullmatch(re.escape(REPO) + r'/actions/runs/\d+/rerun', p):
            return self.answer(201, {})
        return self.answer(404, {'message': 'Not Found'})

    do_GET = do_POST = do_PATCH = do_PUT = do_DELETE = handle_any


srv = HTTPServer(('127.0.0.1', 0), H)
srv.timeout = 0.5
with open(os.path.join(D, 'port.tmp'), 'w') as f:
    f.write(str(srv.server_port))
os.rename(os.path.join(D, 'port.tmp'), os.path.join(D, 'port'))
while True:
    try:
        os.kill(OWNER, 0)
    except OSError:
        break
    if not os.path.isdir(D):
        break
    srv.handle_request()

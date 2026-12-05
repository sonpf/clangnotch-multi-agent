"""Isolated tests for agy_notch.py (no notch, no agy). Run: python3 agy_notch_test.py"""
import contextlib
import http.server
import io
import json
import os
import socketserver
import tempfile
import sys
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import agy_notch as an  # noqa: E402


class Server:
    def __init__(self, redirect_to=None):
        got = self.got = []

        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                n = int(self.headers['Content-Length'])
                got.append((self.path, json.loads(self.rfile.read(n))))
                if redirect_to:
                    self.send_response(307)
                    self.send_header('Location', redirect_to)
                else:
                    self.send_response(200)
                self.send_header('Content-Length', '0')
                self.end_headers()

            def log_message(self, *a):
                pass
        self.directory = tempfile.TemporaryDirectory(prefix='agy-')
        self.path = Path(self.directory.name) / 'hook.sock'
        self.srv = socketserver.UnixStreamServer(str(self.path), H)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()

    def close(self):
        self.srv.shutdown()
        self.srv.server_close()
        self.directory.cleanup()


def run(data, path=None, *, raw=False, **environment):
    output = io.StringIO()
    source = io.StringIO(data if raw else json.dumps(data))
    with patch.object(an, 'hook_socket_path', return_value=path), \
            patch.object(an, 'agy_pid', return_value=42), patch.object(an, '_is_subagent', return_value=False), \
            patch.dict(os.environ, environment), patch.object(sys, 'stdin', source), contextlib.redirect_stdout(output):
        an.main()
    return output.getvalue()


EVENT = {'hookEventName': 'PreInvocation', 'conversationId': 'c1', 'cwd': '/w', 'lastUserInput': '비밀 문장',
         'transcriptPath': '/x/transcript.jsonl', 'error': 'exit status 1 secret',
         'toolCall': {'id': 't', 'name': 'run_command', 'args': {'CommandLine': 'cat secret'}}}


class Bridge(unittest.TestCase):
    def test_only_local_socket_path_and_long_home_fallback(self):
        self.assertEqual(an.hook_socket_path('/Users/fixture'),
                         Path('/Users/fixture/Library/Application Support/ClangNotch/hook.sock'))
        self.assertEqual(an.hook_socket_path('/' + 'long' * 40),
                         Path('/private/tmp') / f'clangnotch-{os.getuid()}' / 'hook.sock')

    def test_no_user_text_and_tool_args(self):
        out = an.payload(EVENT, 42)
        text = json.dumps(out, ensure_ascii=False)
        for secret in ('비밀 문장', 'cat secret', 'transcript', 'exit status'):
            self.assertNotIn(secret, text)
        self.assertEqual(len(out['turnKey']), 16)
        self.assertEqual(out['turnKey'], an.payload(dict(EVENT), 1)['turnKey'])
        self.assertTrue(out['failed'])
        self.assertEqual(out['toolCall'], {'id': 't', 'name': 'run_command', 'args': {}})

    def test_process_start_travels_as_two_ints(self):
        # U1-3 P1-1: the sender's generation, so a later process with the same pid is told apart.
        out = an.payload(EVENT, os.getpid())
        self.assertIs(type(out['clangnotch_pid_start_s']), int)
        self.assertIs(type(out['clangnotch_pid_start_us']), int)
        import proc_util
        self.assertEqual((out['clangnotch_pid_start_s'], out['clangnotch_pid_start_us']), proc_util.process_generation(os.getpid()))
        gone = an.payload(EVENT, 999_999)
        self.assertEqual(gone['clangnotch_pid'], 999_999)
        self.assertNotIn('clangnotch_pid_start_s', gone)  # unreadable: left out, as before
        self.assertNotIn('clangnotch_pid_start_us', gone)

    def test_approved_session_title_and_model_metadata(self):
        cid = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory).resolve()
            annotations = home / 'annotations'
            annotations.mkdir()
            file = annotations / (cid + '.pbtxt')
            file.write_text('title: "작업 이름"\\n', encoding='utf-8')
            data = dict(EVENT, conversationId=cid, modelName='Gemini 4 Neon (High)')
            with patch.dict(os.environ, {'SESSION_SYNC_AGY': str(home)}):
                result = an.payload(data, 42)
                self.assertEqual(result['sessionTitle'], '작업 이름')
                self.assertEqual(result['modelName'], 'Gemini 4 Neon (High)')
                self.assertNotIn('비밀 문장', json.dumps(result, ensure_ascii=False))
                self.assertEqual(an.payload(dict(data, conversationTitle='새 제목'), 42)['sessionTitle'], '새 제목')
                file.unlink()
                file.symlink_to(annotations)
                self.assertNotIn('sessionTitle', an.payload(data, 42))
                self.assertNotIn('sessionTitle', an.payload(dict(data, conversationId='../outside'), 42))

    def test_proxy_and_old_url_do_not_change_destination(self):
        local = Server()
        self.addCleanup(local.close)
        self.assertEqual(run(EVENT, local.path, CLANGNOTCH_AGY_URL='http://127.0.0.1:9/agy-hook',
                             http_proxy='http://127.0.0.1:9', HTTP_PROXY='http://127.0.0.1:9'), '{}')
        route, payload = local.got[0]
        self.assertEqual(route, '/agy-hook')
        self.assertEqual(payload['clangnotch_pid'], 42)

    def test_redirect_not_followed(self):
        local = Server(redirect_to='http://localhost/redirected')
        self.addCleanup(local.close)
        self.assertEqual(run(EVENT, local.path), '{}')
        self.assertEqual([route for route, _ in local.got], ['/agy-hook'])

    def test_no_send_for_nonprivate_or_symlink(self):
        local = Server()
        self.addCleanup(local.close)
        local.path.parent.chmod(0o755)
        self.assertEqual(run(EVENT, local.path), '{}')
        local.path.parent.chmod(0o700)
        symlink = local.path.with_name('remote-hook.sock')
        symlink.symlink_to(local.path)
        self.assertEqual(run(EVENT, symlink), '{}')
        self.assertEqual(local.got, [])

    def test_stop_requires_final_reply_and_keeps_identity(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'transcript_full.jsonl'
            data = dict(EVENT, conversationId='a' * 32, hookEventName='Stop', transcriptPath=str(path))
            final = dict(type='PLANNER_RESPONSE', content='final', status='DONE', step_index=8, created_at='now')
            for later in (dict(final, status='RUNNING'), dict(final, tool_calls=[{'status': 'RUNNING'}]),
                          {'type': 'USER_INPUT'}, {'type': 'GENERIC', 'status': 'RUNNING'}):
                path.write_text(json.dumps(final) + '\n' + json.dumps(later) + '\n')
                out = an.payload(data, 42)
                self.assertTrue(out['responseInProgress'])
                self.assertNotIn('lastAssistantMessage', out)
            path.write_text(json.dumps(final) + '\n')
            out = an.payload(data, 42)
            self.assertEqual(out['lastAssistantMessage'], 'final')
            self.assertEqual(out['completionStep'], '8:now')

    def test_always_empty_json(self):
        for data in ({}, {'x': 1}):
            self.assertEqual(run(data), '{}')
        self.assertEqual(run('not json', raw=True), '{}')


if __name__ == '__main__':
    unittest.main(verbosity=1)

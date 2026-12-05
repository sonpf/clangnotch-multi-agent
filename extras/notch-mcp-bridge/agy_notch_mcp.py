#!/usr/bin/env python3
"""Read-only MCP bridge from a live cmux agy session to the local notch."""
from contextlib import contextmanager
from dataclasses import dataclass
import fcntl
import http.client
from clangnotch_socket import HookConnection, hook_socket_path
import json
import os
from pathlib import Path
import re
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
from unicodedata import normalize
from uuid import UUID, uuid4

import agy_cmux_hook
from agy_team import _agy_identity

HERE = Path(__file__).resolve().parent
HOME = Path.home()
AGY = HOME / '.local/bin/agy'
REGISTRY = HOME / '.cmuxterm/antigravity-hook-sessions.json'
WAIT_STATE = HOME / '.claude/session-sync/state'  # markers go in its agy/ folder (2026-11-27 state/ split)


def _wait_dir(root):
    """<root>/agy, made when missing (0755 like state/); OSError when a link or a file is in its place."""
    folder = root / 'agy'
    try:
        folder.mkdir(mode=0o755)
    except FileExistsError:
        pass
    info = os.lstat(folder)
    if not stat.S_ISDIR(info.st_mode):
        raise OSError('state/agy is not a plain folder')
    return folder
WAIT_MARKER_LIMIT = 4096
CMUX_SOCKET = HOME / '.local/state/cmux/cmux.sock'
NOTCH = Path('/Applications/ClangNotch.app/Contents/MacOS/ClangNotch')
ROUTE = '/agy-question-hook'
# Same as Claude's hook (curl --max-time 600); the notch itself gives a question up after 590 s (U1 P1-1).
WAIT = 600
MAX_QUESTIONS = 10  # AgyQuestionAnswers.parse in the notch takes up to 10 (U1 P2-5).
LIVE_LIFECYCLES = ('running', 'idle', 'backgroundWorkPending')  # U1 P1-7
MAX_RESPONSE = 256 * 1024
# Ten questions at full length in four-byte characters, ASCII-escaped, run to about 600 KB on one line (U1-2 P2-2).
MAX_LINE = 1024 * 1024
TOOL = 'ask_user_via_notch'
PROTOCOLS = ('2024-11-05', '2025-03-26', '2025-06-18', '2025-11-25')
QUESTION_ID = re.compile(r'[A-Za-z0-9_.-]{1,64}\Z')
TOOL_SCHEMA = {
    'name': TOOL,
    'description': ('Ask the human through the local notch. Use native ask_question if the result '
                    'has status fallback. Answers are provided only by the human.'),
    'inputSchema': {
        'type': 'object', 'additionalProperties': False, 'required': ['questions'],
        'properties': {'questions': {
            'type': 'array', 'minItems': 1, 'maxItems': MAX_QUESTIONS,
            'items': {
                'type': 'object', 'additionalProperties': False, 'required': ['id', 'question'],
                'properties': {
                    'id': {'type': 'string', 'pattern': '^[A-Za-z0-9_.-]{1,64}$'},
                    'question': {'type': 'string', 'minLength': 1, 'maxLength': 1024},
                    'options': {'type': 'array', 'maxItems': 6, 'uniqueItems': True,
                                'items': {'anyOf': [
                                    {'type': 'string', 'minLength': 1, 'maxLength': 160},
                                    {'type': 'object', 'additionalProperties': False, 'required': ['label'],
                                     'properties': {
                                         'label': {'type': 'string', 'minLength': 1, 'maxLength': 160},
                                         'description': {'type': 'string', 'maxLength': 512}}},
                                ]}},
                    'multiSelect': {'type': 'boolean', 'default': False},
                },
            },
        }},
    },
}


class Unavailable(Exception):
    """A short fallback reason suitable for the model."""


def identity_helpers():
    directory = str(HERE.parent / 'codex-hooks')
    if directory not in sys.path:
        sys.path.insert(0, directory)
    from codex_message_wake import Runtime, read_json
    return Runtime, read_json


def canonical(value):
    try:
        return str(UUID(value)) if isinstance(value, str) else None
    except ValueError:
        return None


@dataclass(frozen=True)
class Origin:
    conversation: str
    workspace: str
    surface: str
    pid: int
    start_seconds: int
    start_microseconds: int


def generation(process):
    return process.pid, process.start_seconds, process.start_microseconds


def registry_origin(rows, process, workspace, surface, active_cids=None):
    # cmux retains conversations across /clear, even for the same process.
    # An open presence lock can distinguish them; ambiguous evidence cannot.
    if (not isinstance(rows, dict) or not isinstance(active_cids, (set, frozenset)) or len(active_cids) != 1
            or any(not isinstance(cid, str) or canonical(cid) != cid for cid in active_cids)):
        raise Unavailable('unverified_session')
    matches = [
        (sid, row) for sid, row in rows.items() if isinstance(row, dict)
        and canonical(sid) in active_cids
        and (row.get('pid'), row.get('pidStartSeconds'), row.get('pidStartMicroseconds')) == generation(process)
        and all(type(row.get(k)) is int for k in ('pid', 'pidStartSeconds', 'pidStartMicroseconds'))
    ]
    if len(matches) != 1:
        raise Unavailable('unverified_session')
    key, row = matches[0]
    sid = canonical(key)
    if (not sid or canonical(row.get('sessionId')) != sid
            or canonical(row.get('workspaceId')) != workspace
            or canonical(row.get('surfaceId')) != surface):
        raise Unavailable('unverified_session')
    return Origin(sid, workspace, surface, *generation(process))


def _resolved_or_none(path):
    try:
        return path.resolve(strict=True)
    except (OSError, RuntimeError):
        return None


def _notch_agy_executable(executable):
    if not isinstance(executable, str) or not executable:
        return False
    path = Path(executable)
    if not path.is_absolute() or '..' in path.parts or '\x00' in executable:
        return False
    parents = {AGY.parent}
    resolved_parent = _resolved_or_none(AGY.parent)
    if resolved_parent is not None:
        parents.add(resolved_parent)
    installed = _resolved_or_none(AGY)
    if installed is not None:
        parents.add(installed.parent)
    # Accept the real target of the installed link, not a new alias back to it.
    try:
        if path.parent not in parents or path.is_symlink():
            return False
        return agy_cmux_hook.is_agy_executable_path(executable, AGY)
    except (OSError, RuntimeError):
        return False


def restored_terminal(check, origin, live):
    # SessionStart restores cmux's resume binding before its in-memory activity
    # map exists. An exact, current Antigravity binding is the fallback proof.
    if (live.get('agent') is not False or live.get('lifecycle') != 'unknown'
            or live.get('waiting_on_human') is not False or live.get('blocks_typing') is not False
            or live.get('state') not in ('empty', 'unknown')):
        return False
    response = check.rpc('surface.list', {'workspace_id': origin.workspace})
    if canonical(response.get('workspace_id')) != origin.workspace:
        return False
    rows = response.get('surfaces')
    if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
        return False
    matches = [row for row in rows if canonical(row.get('id')) == origin.surface]
    if len(matches) != 1 or matches[0].get('type') != 'terminal':
        return False
    binding = matches[0].get('resume_binding')
    if (not isinstance(binding, dict) or binding.get('kind') != 'antigravity'
            or canonical(binding.get('checkpoint_id')) != origin.conversation):
        return False
    return (agy_cmux_hook.pid_is_noninteractive(origin.pid) is False
            and agy_cmux_hook.pid_presence_cids(origin.pid) == {origin.conversation})


def resolve_origin():
    workspace, surface = (canonical(os.getenv(k)) for k in ('CMUX_WORKSPACE_ID', 'CMUX_SURFACE_ID'))
    if (not workspace or not surface
            or os.getenv('CMUX_SOCKET_PATH') != str(CMUX_SOCKET)):
        raise Unavailable('unverified_session')
    try:
        runtime, read_registry = identity_helpers()
        check = runtime(SimpleNamespace(socket_path=str(CMUX_SOCKET)))
        pid = os.getppid()
        for _ in range(8):
            if pid <= 1:
                break
            process = _agy_identity(check, pid)
            if process.pid != pid or process.uid != os.getuid():
                break
            if _notch_agy_executable(process.executable):
                registry = read_registry(REGISTRY)
                active_cids = agy_cmux_hook.pid_presence_cids(process.pid)
                origin = registry_origin(registry.get('sessions'), process, workspace, surface, active_cids)
                live = check.rpc('surface.input_state', {'surface_id': surface})
                if (canonical(live.get('surface_id')) != surface
                        or canonical(live.get('workspace_id')) != workspace
                        or live.get('terminal') is not True):
                    break
                if (live.get('agent') is True and live.get('lifecycle') in LIVE_LIFECYCLES
                        or restored_terminal(check, origin, live)):
                    return origin
                break
            pid = process.ppid
    except Exception:
        raise Unavailable('unverified_session') from None
    raise Unavailable('unverified_session')


def notch_owner(pid):
    """Verify the connected peer is the installed ClangNotch process."""
    runtime, _ = identity_helpers()
    try:
        process = runtime(None).identity(pid)
        if process.pid == pid and process.uid == os.getuid() and Path(process.executable) == NOTCH.resolve(strict=True):
            return generation(process)
    except Exception:
        pass
    raise Unavailable('notch_unavailable')


def clean(value, limit):
    if not isinstance(value, str) or len(value) > limit or not value.strip():
        raise ValueError('invalid text')
    value.encode('utf-8')  # Reject unpaired surrogate code points.
    return value.strip()


def questions_from(arguments):
    if not isinstance(arguments, dict) or set(arguments) != {'questions'}:
        raise ValueError('unexpected arguments')
    rows = arguments['questions']
    if not isinstance(rows, list) or not 1 <= len(rows) <= MAX_QUESTIONS:
        raise ValueError('invalid question count')
    # Answers go back by question id, so two questions may share their wording, as the notch allows
    # (AgyQuestionAnswers.parse). Ids and the labels within one question stay unique (U1-1 P1-1).
    seen_ids, questions = set(), []
    for row in rows:
        if not isinstance(row, dict) or set(row) - {'id', 'question', 'options', 'multiSelect'}:
            raise ValueError('unexpected question fields')
        key = row.get('id')
        if not isinstance(key, str) or not QUESTION_ID.fullmatch(key) or key in seen_ids:
            raise ValueError('invalid question id')
        seen_ids.add(key)
        text = clean(row.get('question'), 1024)
        options, multi = row.get('options', []), row.get('multiSelect', False)
        if not isinstance(options, list) or len(options) > 6 or type(multi) is not bool:
            raise ValueError('invalid options')
        labels, notes = [], []
        for option in options:
            if isinstance(option, dict):
                if set(option) - {'label', 'description'} or 'label' not in option:
                    raise ValueError('unexpected option fields')
                labels.append(clean(option['label'], 160))
                note = option.get('description', '')
                if not isinstance(note, str) or len(note) > 512:
                    raise ValueError('invalid option description')
                note.encode('utf-8')
                notes.append(note.strip())
            else:
                labels.append(clean(option, 160))
                notes.append('')
        if len({normalize('NFC', label) for label in labels}) != len(labels) or (multi and not labels):
            raise ValueError('ambiguous options')
        question = {'id': key, 'question': text, 'options': labels, 'multiSelect': multi}
        if any(notes):
            # A parallel list keeps `options` plain labels, which an older notch still reads (U1 P2-5).
            question['optionDescriptions'] = notes
        questions.append(question)
    return questions


def answers_from(response, request):
    if (not isinstance(response, dict) or set(response) != {'requestId', 'conversationId', 'answers'}
            or canonical(response.get('requestId')) != request['requestId']
            or canonical(response.get('conversationId')) != request['conversationId']):
        raise Unavailable('invalid_notch_reply')
    rows = response['answers']
    if rows == []:
        raise Unavailable('notch_cancelled')
    if not isinstance(rows, list) or len(rows) != len(request['questions']):
        raise Unavailable('invalid_notch_reply')
    answers = {}
    questions = {q['id']: q for q in request['questions']}
    for row in rows:
        if not isinstance(row, dict) or set(row) != {'id', 'answer'}:
            raise Unavailable('invalid_notch_reply')
        key, value = row['id'], row['answer']
        if not isinstance(key, str) or key not in questions or key in answers:
            raise Unavailable('invalid_notch_reply')
        question = questions[key]
        if isinstance(value, list):
            options = question['options']
            if (not question['multiSelect'] or not 1 <= len(value) <= len(options)
                    or any(not isinstance(v, str) or v not in options for v in value)
                    or len(set(value)) != len(value)):
                raise Unavailable('invalid_notch_reply')
        else:
            try:
                clean(value, 4096)
            except ValueError:
                raise Unavailable('invalid_notch_reply') from None
        answers[key] = {'id': key, 'answer': value}
    return [answers[q['id']] for q in request['questions']]


class Pending:
    def __init__(self, request_id=None):
        self.request_id = request_id
        self.lock = threading.Lock()
        self.connection = None
        self.reason = None

    def attach(self, peer):
        with self.lock:
            if self.reason:
                raise Unavailable(self.reason)
            self.connection = peer

    def detach(self):
        with self.lock:
            self.connection = None

    def interrupt(self, reason):
        with self.lock:
            # Client cancellation takes precedence over timeout.
            if self.reason is None or reason == 'client_cancelled':
                self.reason = reason
            if self.connection is not None:
                try:
                    self.connection.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass


def post_notch(payload, pending, owner=notch_owner):
    conn = HookConnection(hook_socket_path(), timeout=1)
    timer = threading.Timer(WAIT, pending.interrupt, args=('notch_timeout',))
    timer.daemon = True
    try:
        conn.connect()
        pid = conn.peer_pid()
        expected = owner(pid)
        pending.attach(conn.sock)
        conn.sock.settimeout(WAIT)
        timer.start()
        conn.request('POST', ROUTE, body=json.dumps(payload, ensure_ascii=False).encode('utf-8'),
                     headers={'Content-Type': 'application/json', 'Connection': 'close'})
        with conn.getresponse() as response:
            if response.status != 200:
                raise Unavailable('notch_unavailable')
            content = response.read(MAX_RESPONSE + 1)
        if pending.reason:
            raise Unavailable(pending.reason)
        if len(content) > MAX_RESPONSE:
            raise Unavailable('invalid_notch_reply')
        try:
            decoded = json.loads(content)
        except (ValueError, UnicodeError):
            raise Unavailable('invalid_notch_reply') from None
        if owner(pid) != expected:
            raise Unavailable('notch_unavailable')
        return decoded
    except (socket.timeout, TimeoutError):
        raise Unavailable(pending.reason or 'notch_timeout') from None
    except (OSError, http.client.HTTPException):
        raise Unavailable(pending.reason or 'notch_unavailable') from None
    finally:
        timer.cancel()
        pending.detach()
        conn.close()


def fallback(reason):
    return {'status': 'fallback', 'reason': reason, 'fallbackTool': 'ask_question'}


def read_wait_marker(path):
    """Read one private regular marker without following links or blocking on a FIFO."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, 'rb') as file:
            info = os.fstat(file.fileno())
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                    or stat.S_IMODE(info.st_mode) != 0o600 or info.st_size > WAIT_MARKER_LIMIT):
                return None
            data = file.read(WAIT_MARKER_LIMIT + 1)
        if len(data) > WAIT_MARKER_LIMIT:
            return None
        value = json.loads(data)
        return value if isinstance(value, dict) else None
    except (OSError, ValueError, RecursionError):
        return None


def _write_wait_marker(path, marker):
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix='.agy-wait-', suffix='.tmp')
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as file:
            os.fchmod(file.fileno(), 0o600)
            json.dump(marker, file)
        os.replace(tmp, path)
    finally:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def _refresh_wait_snapshot(workspace):
    def update():
        try:
            subprocess.run(['/usr/bin/python3', '-B', str(HERE / 'sidebar-fix.py'), '--agy-wait', workspace],
                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           timeout=6)
        except (OSError, subprocess.SubprocessError):
            pass

    try:
        threading.Thread(target=update, daemon=True).start()
    except RuntimeError:
        pass  # The next sidebar sweep can refresh the snapshot.


@contextmanager
def question_wait(origin, request_id):
    """Publish this question only for the lifetime of its transport."""
    surface = canonical(origin.surface)
    if surface is None:
        yield
        return
    lock = None
    marker = None
    path = WAIT_STATE / 'agy' / ('agy-wait-' + surface.upper() + '.json')
    try:
        from tick_context import process_start

        _wait_dir(WAIT_STATE)

        mcp_pid = os.getpid()
        mcp_start = process_start(mcp_pid)
        if mcp_start is not None:
            # The lock survives atomic marker replacement and serializes the
            # lifetime of markers for the same surface. It never delays another call.
            lock_path = path.with_suffix('.lock')
            lock = os.open(lock_path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
            info = os.fstat(lock)
            if (stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                    and stat.S_IMODE(info.st_mode) == 0o600):
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                active = {'active': True, 'surfaceId': surface.upper(), 'workspaceId': origin.workspace,
                          'conversationId': origin.conversation, 'pid': origin.pid,
                          'pidStart': [origin.start_seconds, origin.start_microseconds], 'mcpPid': mcp_pid,
                          'mcpStart': list(mcp_start[:2]), 'requestId': request_id, 'startedAt': time.time()}
                _write_wait_marker(path, active)
                marker = active
                _refresh_wait_snapshot(origin.workspace)
    except (ImportError, OSError, ValueError):
        pass  # Marker I/O must not change the question result.
    try:
        yield
    finally:
        try:
            if marker is not None and read_wait_marker(path) == marker:
                try:
                    _write_wait_marker(path, {**marker, 'active': False})
                except OSError:
                    # A full disk need not leave an active question behind.
                    # Only remove our still-verified marker under its lock.
                    if read_wait_marker(path) == marker:
                        path.unlink()
                _refresh_wait_snapshot(origin.workspace)
        except (OSError, ValueError):
            pass
        finally:
            if lock is not None:
                os.close(lock)


def ask(arguments, pending, resolve=resolve_origin, transport=post_notch):
    try:
        questions = questions_from(arguments)
    except ValueError:
        return fallback('invalid_questions')
    try:
        origin = resolve()
        payload = {'conversationId': origin.conversation, 'requestId': str(uuid4()),
                   'pid': origin.pid, 'workspaceId': origin.workspace, 'surfaceId': origin.surface,
                   'questions': questions}
        with question_wait(origin, payload['requestId']):
            reply = transport(payload, pending)
        if pending.reason:
            raise Unavailable(pending.reason)
        # Never return an answer to a now different active session.
        if resolve() != origin:
            raise Unavailable('unverified_session')
        return {'status': 'answered', 'answers': answers_from(reply, payload)}
    except Unavailable as failure:
        return fallback(str(failure))


class Server:
    def __init__(self, out, ask_user):
        self.out, self.ask_user = out, ask_user
        self.active = None
        self.lock = threading.Lock()
        self.output_lock = threading.Lock()

    def send(self, request_id, **fields):
        with self.output_lock:
            self.out.write(json.dumps({'jsonrpc': '2.0', 'id': request_id, **fields},
                                      ensure_ascii=False).encode('utf-8') + b'\n')
            self.out.flush()

    def error(self, request_id, code, message):
        self.send(request_id, error={'code': code, 'message': message})

    def answer(self, request_id, result):
        self.send(request_id, result={'content': [{'type': 'text',
                                                  'text': json.dumps(result, ensure_ascii=False)}]})

    def execute(self, pending, arguments):
        try:
            value = self.ask_user(arguments, pending)
        except Exception:
            value = fallback('notch_unavailable')
        with self.lock:
            self.active = None
            # The client already stopped awaiting this JSON-RPC id.
            if pending.reason != 'client_cancelled':
                self.answer(pending.request_id, value)

    def cancel(self, request_id=None):
        with self.lock:
            if self.active is not None and (request_id is None or (
                    type(request_id) is type(self.active.request_id) and request_id == self.active.request_id)):
                self.active.interrupt('client_cancelled')

    def dispatch(self, req):
        if not isinstance(req, dict) or req.get('jsonrpc') != '2.0' or not isinstance(req.get('method'), str):
            self.error(None, -32600, 'Invalid Request')
            return
        method, request_id = req['method'], req.get('id')
        params = req.get('params', {})
        if 'id' not in req:
            if method == 'notifications/cancelled' and isinstance(params, dict):
                target = params.get('requestId')
                if type(target) in (str, int):
                    self.cancel(target)
            return
        if type(request_id) not in (str, int):
            self.error(None, -32600, 'Invalid Request')
        elif not isinstance(params, dict):
            self.error(request_id, -32602, 'Invalid params')
        elif method == 'initialize':
            version = params.get('protocolVersion')
            self.send(request_id, result={
                'protocolVersion': version if version in PROTOCOLS else PROTOCOLS[-1],
                'capabilities': {'tools': {}},
                'serverInfo': {'name': 'agy-notch-question', 'version': '1.0.0'},
            })
        elif method == 'ping':
            self.send(request_id, result={})
        elif method == 'tools/list':
            self.send(request_id, result={'tools': [TOOL_SCHEMA]})
        elif method == 'tools/call':
            if params.get('name') != TOOL:
                self.error(request_id, -32602, 'Unknown tool')
                return
            with self.lock:
                if self.active is not None:
                    self.answer(request_id, fallback('notch_busy'))
                    return
                pending = Pending(request_id)
                self.active = pending
                threading.Thread(target=self.execute, args=(pending, params.get('arguments')),
                                 daemon=True).start()
        else:
            self.error(request_id, -32601, 'Method not found')

    def serve(self, source):
        try:
            while True:
                wire = source.readline(MAX_LINE + 1)
                if not wire:
                    return
                if len(wire) > MAX_LINE:
                    while wire and not wire.endswith(b'\n'):
                        wire = source.readline(MAX_LINE + 1)
                    self.error(None, -32700, 'Message too long')
                    continue
                try:
                    request = json.loads(wire)
                except (ValueError, UnicodeError):
                    self.error(None, -32700, 'Parse error')
                    continue
                self.dispatch(request)
        except (BrokenPipeError, KeyboardInterrupt):
            pass
        finally:
            self.cancel()


if __name__ == '__main__':
    Server(sys.stdout.buffer, ask).serve(sys.stdin.buffer)

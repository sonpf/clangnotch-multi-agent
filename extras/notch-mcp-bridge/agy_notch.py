#!/usr/bin/env python3
"""agy (Antigravity CLI, Gemini) hook -> ClangNotch (2026-11-21 형: 노치에서 agy 질문·완료도 Claude·Codex처럼).

Registered in ~/.gemini/config/hooks.json (the main merges it) for SessionStart, PreInvocation, Stop and, with the
matcher "ask_question", PreToolUse / PostToolUse. Reads agy's hook JSON on stdin, keeps only what the notch needs, adds
agy's pid (`clangnotch_pid`, the nearest `agy` ancestor) and posts it to /agy-hook on ClangNotch's private Unix socket (local
only, no proxy, no redirect; user text only as a hash) without
waiting for an answer beyond 1 s. Prints `{}` for non-PreToolUse hooks; for PreToolUse (where agy 1.5.16+
requires a `decision` field or denies the tool call), outputs `{"decision": "allow"}` only when
~/.gemini/antigravity-cli/settings.json has `toolPermission == "always-proceed"` and the agy session has no
permission-changing launch flag (same check as the workdir guard), else `{"decision": "ask"}`.
Never fails the hook.
"""
import hashlib
import http.client
from clangnotch_socket import HookConnection, hook_socket_path
import json
import os
import re
import stat
import subprocess
import sys
import threading
import time

# no user text leaves agy: the turn is told apart by a hash of the last user input, never the input itself
KEEP = ('hookEventName', 'conversationId', 'cwd', 'workspacePaths', 'terminationReason')
TEXT_MAX = 2000
# hooks.json gives this hook 3 s. One monotonic deadline for the whole run (2026-11-25 F1-2nd): the ancestor
# lookup, the notch POST and the session-permission check each get only what is left, and a PreToolUse keeps
# PRETOOL_RESERVE of it for its decision. Below MIN_STEP a slow step is skipped (PreToolUse then asks).
TOTAL_BUDGET = 2.4
PRETOOL_RESERVE = 0.7
MIN_STEP = 0.05
_DEADLINE = [None]


def _left():
    if _DEADLINE[0] is None:
        return TOTAL_BUDGET
    return _DEADLINE[0] - time.monotonic()


_AGY_KERNEL_NAME = re.compile(r'(?:agy|antigravity)(?:\.\d+(?:\.o(?:ld?)?)?)?')


def _is_agy_comm(name):
    return isinstance(name, str) and _AGY_KERNEL_NAME.fullmatch(name) is not None


def agy_pid(start=None, reserve=0.0):
    """The pid of the agy process this hook runs under (hooks run as `sh -c` children), or 0."""
    pid = start or os.getppid()
    for _ in range(6):
        if pid <= 1:
            return 0
        budget = min(1.0, _left() - reserve)
        if budget <= MIN_STEP:
            return 0
        try:
            out = subprocess.run(['/bin/ps', '-o', 'ppid=,comm=', '-p', str(pid)], capture_output=True, text=True,
                                 timeout=budget, env={'LC_ALL': 'C', 'PATH': '/bin:/usr/bin'}).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            return 0
        parent, _, comm = out.partition(' ')
        if _is_agy_comm(os.path.basename(comm.strip())):
            return pid
        try:
            pid = int(parent)
        except ValueError:
            return 0
    return 0


def _clip(v):
    if isinstance(v, str):
        return v if len(v) <= TEXT_MAX else v[:TEXT_MAX] + '…'
    if isinstance(v, list):
        return [_clip(x) for x in v[:50]]
    if isinstance(v, dict):
        return {k: _clip(x) for k, x in list(v.items())[:50]}
    return v


def _stop_response(data):
    """Return (final preview, stable step identity, unfinished response) for this turn."""
    cid = str(data.get('conversationId') or '')
    if not re.fullmatch(r'[0-9A-Za-z-]{8,64}', cid):
        return '', '', False
    candidates = []
    tp = data.get('transcriptPath')
    if isinstance(tp, str) and tp:
        full = os.path.join(os.path.dirname(tp), 'transcript_full.jsonl')
        candidates.extend([full, tp])
    base = os.path.expanduser('~/.gemini/antigravity-cli/brain/%s/.system_generated/logs' % cid)
    candidates.extend([os.path.join(base, 'transcript_full.jsonl'), os.path.join(base, 'transcript.jsonl')])
    seen = set()
    for path in candidates:
        if path in seen:
            continue
        seen.add(path)
        try:
            fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_CLOEXEC)
            with os.fdopen(fd, 'rb') as f:
                info = os.fstat(fd)
                if not stat.S_ISREG(info.st_mode):
                    continue
                start = max(0, info.st_size - 131072)
                f.seek(start)
                chunk = f.read(131072)
        except OSError:
            continue
        lines = chunk.splitlines()
        for line in reversed(lines[1:] if start else lines):
            try:
                step = json.loads(line)
            except (ValueError, UnicodeError):
                continue
            if not isinstance(step, dict):
                continue
            kind = step.get('type')
            if kind == 'PLANNER_RESPONSE':
                content = step.get('content')
                if (step.get('status') != 'DONE' or step.get('tool_calls') or step.get('toolCalls')
                        or not isinstance(content, str) or not content.strip()):
                    return '', '', True
                index, created = step.get('step_index'), step.get('created_at')
                key = f'{index}:{created}' if type(index) is int and isinstance(created, str) else ''
                return _clip(content.strip()), key, False
            if kind in ('USER_INPUT', 'GENERIC') or step.get('status') not in (None, 'DONE'):
                return '', '', True
    return '', '', False


def _display_metadata(value):
    if not isinstance(value, str):
        return ''
    return ' '.join(''.join(c for c in value if c.isprintable() or c.isspace()).split())[:160]


def _session_title(data):
    title = _display_metadata(data.get('conversationTitle'))
    if title:
        return title
    cid = data.get('conversationId')
    if not isinstance(cid, str) or not re.fullmatch(r'[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}', cid):
        return ''
    path = os.path.join(os.path.dirname(_settings_path()), 'annotations', cid + '.pbtxt')
    raw = _read_regular_no_symlinks(path, max_bytes=4096)
    if raw is None:
        return ''
    raw = raw.decode('utf-8', 'replace')
    title = re.search(r'^\s*title:\s*"((?:[^"\\]|\\.)*)"', raw, re.M)
    return _display_metadata(re.sub(r'\\(.)', r'\1', title[1])) if title else ''


def _process_start(pid):
    """(start seconds, start microseconds) of `pid` as two ints, or None."""
    try:
        here = os.path.dirname(os.path.abspath(__file__))
        if here not in sys.path:
            sys.path.insert(0, here)
        from proc_util import process_generation
        start = process_generation(pid) if type(pid) is int and pid > 1 else None
    except Exception:
        return None
    if (not isinstance(start, tuple) or len(start) != 2
            or not all(type(v) is int and v >= 0 for v in start)):
        return None
    return start


def payload(data, pid):
    out = {k: _clip(data[k]) for k in KEEP if k in data}
    title = _session_title(data)
    if title:
        out['sessionTitle'] = title
    model = _display_metadata(data.get('modelName'))
    if model:
        out['modelName'] = model
    if isinstance(data.get('lastUserInput'), str):
        out['turnKey'] = hashlib.sha256(data['lastUserInput'].encode('utf-8')).hexdigest()[:16]
    if data.get('hookEventName') == 'Stop':
        msg, step_id, unfinished = _stop_response(data)
        if unfinished:
            out['responseInProgress'] = True
        if step_id:
            out['completionStep'] = step_id
        if msg:
            out['lastAssistantMessage'] = msg
    if 'error' in data:
        out['failed'] = bool(data.get('error'))  # whether the tool failed, not its message
    call = data.get('toolCall')
    if isinstance(call, dict):
        name = call.get('name')
        out['toolCall'] = {'id': call.get('id'), 'name': name,
                           # only a question's arguments are shown; other tools by name only
                           'args': _clip(call.get('args')) if name == 'ask_question' else {}}
    out['clangnotch_pid'] = pid
    # The process's start time tells it from a later process that got the same pid (U1-2/U1-3 P1-1); left out when it
    # cannot be read, as before.
    start = _process_start(pid)
    if start is not None:
        out['clangnotch_pid_start_s'], out['clangnotch_pid_start_us'] = start
    # the cmux tab agy runs in (hooks inherit agy's environment): the notch's go-to button lands on that tab
    for key, env in (('cmuxSurfaceId', 'CMUX_SURFACE_ID'), ('cmuxWorkspaceId', 'CMUX_WORKSPACE_ID')):
        value = os.environ.get(env, '')
        if re.fullmatch(r'[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}', value):
            out[key] = value
    return out


_MACOS_ROOT_PRIVATE_LINKS = frozenset({'var', 'tmp', 'etc'})


def _settings_path(settings_path=None):
    if settings_path:
        return settings_path
    agy_home = os.environ.get('SESSION_SYNC_AGY') or os.path.expanduser('~/.gemini/antigravity-cli')
    return os.path.join(agy_home, 'settings.json')


def _read_regular_no_symlinks(path, max_bytes=1 << 20):
    """Read a regular file by walking every directory component with O_NOFOLLOW.

    Permits only macOS's root-level system symlinks (`/var -> private/var`, `/tmp -> private/tmp`,
    `/etc -> private/etc`) so legitimate paths under `/var/folders/...` work while any user or
    intermediate directory symlink (or leaf symlink, `..` traversal, FIFO, or oversized file) fails.
    """
    if not isinstance(path, str) or not path or '\x00' in path or not os.path.isabs(path):
        return None
    parts = [p for p in path.split('/') if p and p != '.']
    if not parts or '..' in parts:
        return None
    dir_fd = None
    fd = None
    try:
        dir_fd = os.open('/', os.O_RDONLY | os.O_DIRECTORY)
        for idx, comp in enumerate(parts[:-1]):
            if idx == 0 and comp in _MACOS_ROOT_PRIVATE_LINKS:
                top_path = '/' + comp
                try:
                    if os.path.islink(top_path) and os.readlink(top_path) in ('private/' + comp, '/private/' + comp):
                        priv_fd = os.open('private', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=dir_fd)
                        os.close(dir_fd)
                        dir_fd = priv_fd
                except OSError:
                    return None
            next_fd = os.open(comp, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=dir_fd)
            os.close(dir_fd)
            dir_fd = next_fd
        fd = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size > max_bytes:
            return None
        chunks, total = [], 0
        while total <= max_bytes:
            block = os.read(fd, 65536)
            if not block:
                break
            total += len(block)
            if total > max_bytes:
                return None
            chunks.append(block)
        return b''.join(chunks)
    except OSError:
        return None
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass
        if dir_fd is not None:
            try:
                os.close(dir_fd)
            except OSError:
                pass


# The workdir guard (agy-new-file-workdir / agy-shared-start) decides "allow" only when this agy session was
# also started without permission-changing flags (--settings, --mode, --sandbox, --agent, --hub, ...) or
# ANTIGRAVITY_PERM_GRANTS. The notch PreToolUse must not say "allow" where that guard would say "ask"
# (2026-11-25 F1-3), so it asks the same code instead of keeping a second copy of the flag rules.
SHARED_GUARD = os.path.expanduser('~/.gemini/config/scripts/shared-start-and-workdir.py')
_GUARD_MOD = []


def _shared_guard():
    if not _GUARD_MOD:
        import importlib.util
        spec = importlib.util.spec_from_file_location('agy_shared_start_guard', SHARED_GUARD)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        _GUARD_MOD.append(mod)
    return _GUARD_MOD[0]


def session_restricted():
    """True unless this agy session's command line was read and has no permission-changing flag."""
    try:
        if _left() <= MIN_STEP:
            return True  # no time left to read the command line: keep agy's own prompt
        mod = _shared_guard()
        budget = _left()  # loading the guard took time too
        if budget <= MIN_STEP:
            return True
        prev = mod._RUN_CTX
        mod._RUN_CTX = mod._RunContext(budget=min(budget, mod.HOOK_BUDGET))
        try:
            return bool(mod.session_overridden(mod.agy_ancestor()))
        finally:
            mod._RUN_CTX = prev
    except Exception:  # noqa: BLE001 - guard missing, unreadable ancestry, timeout: stay with agy's own prompt
        return True


def _skip_string(raw, i, n):
    """Index just past the JSON string starting at raw[i] (a quote), or -1 when it never closes."""
    j = i + 1
    while j < n:
        c = raw[j]
        if c == 0x5C:  # backslash escapes the next byte
            j += 2
            continue
        if c == 0x22:
            return j + 1
        j += 1
    return -1


def _scan_top_level_event(raw):
    """Fallback scanner: the string value of the root object's "hookEventName", else None.

    Iterative with an explicit stack (no recursion), so 200,000 levels are fine. The whole input must be one
    complete JSON object: every bracket closed by its own kind, and only whitespace after the root closes.
    Strings are skipped with their escapes, so a "PreToolUse" below the root or inside a value never counts.
    A missing, repeated or non-string root key is undecidable (None).
    """
    if not isinstance(raw, (bytes, bytearray)):
        return None
    n = len(raw)
    ws = b' \t\r\n'
    i = 3 if raw.startswith(b'\xef\xbb\xbf') else 0
    while i < n and raw[i] in ws:
        i += 1
    if i >= n or raw[i] != 0x7B:  # '{'
        return None
    closer = {0x7B: 0x7D, 0x5B: 0x5D}  # '{' -> '}', '[' -> ']'
    stack = []
    expect_key = False
    found = []
    while i < n:
        ch = raw[i]
        if ch == 0x22:  # '"'
            end = _skip_string(raw, i, n)
            if end < 0:
                return None
            token = raw[i:end]
            i = end
            if len(stack) == 1 and expect_key:
                expect_key = False
                k = i
                while k < n and raw[k] in ws:
                    k += 1
                if k >= n or raw[k] != 0x3A:  # ':'
                    return None
                try:
                    key = json.loads(token.decode('utf-8', 'strict'))
                except (ValueError, UnicodeDecodeError):
                    return None
                i = k + 1
                if key == 'hookEventName':
                    while i < n and raw[i] in ws:
                        i += 1
                    if i < n and raw[i] == 0x22:
                        end = _skip_string(raw, i, n)
                        if end < 0:
                            return None
                        try:
                            found.append(json.loads(raw[i:end].decode('utf-8', 'strict')))
                        except (ValueError, UnicodeDecodeError):
                            return None
                        i = end
                    else:
                        found.append(None)  # non-string value; the loop goes on through it
            continue
        if ch in closer:
            stack.append(closer[ch])
            expect_key = ch == 0x7B and len(stack) == 1
        elif ch in (0x7D, 0x5D):
            if not stack or stack.pop() != ch:
                return None  # closes nothing, or the wrong kind
            if not stack:
                i += 1
                break
        elif ch == 0x2C and len(stack) == 1:  # ',' in the root object: a key comes next
            expect_key = True
        i += 1
    else:
        return None  # ran out of input with containers still open
    if stack:
        return None
    while i < n and raw[i] in ws:
        i += 1
    if i != n:
        return None  # anything after the root object (a second object, garbage)
    if len(found) != 1 or not isinstance(found[0], str):
        return None
    return found[0]


def top_level_event(raw):
    """hookEventName of JSON that json.loads could not parse (deep nesting etc.), or None when undecidable."""
    try:
        return _shared_guard()._top_level_hook_event(raw)
    except Exception:  # noqa: BLE001 - guard missing or broken: same top-level-only rule, local scanner
        try:
            return _scan_top_level_event(raw)
        except Exception:  # noqa: BLE001
            return None


def pretool_decision(settings_path=None):
    """Return PreToolUse decision matching agy's saved toolPermission; fail closed to 'ask' on any error."""
    path = _settings_path(settings_path)
    try:
        raw = _read_regular_no_symlinks(path)
        if raw is None:
            return {'decision': 'ask'}
        cfg = json.loads(raw.decode('utf-8'))
        if isinstance(cfg, dict) and cfg.get('toolPermission') == 'always-proceed':
            if session_restricted():
                return {'decision': 'ask'}
            return {'decision': 'allow'}
    except Exception:  # noqa: BLE001 - missing, symlink, FIFO, corrupt JSON, RecursionError, etc.
        return {'decision': 'ask'}
    return {'decision': 'ask'}


BODY_LIMIT = 4096


def _response_socket(resp):
    try:
        return resp.fp.raw._sock
    except AttributeError:
        return None


def _drain(resp, deadline):
    """Read at most BODY_LIMIT bytes of a real HTTP response, never past `deadline` (each recv gets what is left)."""
    if not isinstance(resp, http.client.HTTPResponse):
        read = getattr(resp, 'read', None)  # a stand-in object (tests): one plain read
        if callable(read):
            read()
        return
    sock = _response_socket(resp)
    got = 0
    while got < BODY_LIMIT:
        rem = deadline - time.monotonic()
        if rem <= MIN_STEP:
            return
        if sock is not None:
            sock.settimeout(rem)
        chunk = resp.read(1)
        if not chunk:
            return
        got += len(chunk)


def _post(body, deadline):
    conn = None
    resp = None
    try:
        rem = deadline - time.monotonic()
        if rem <= MIN_STEP:
            return
        conn = HookConnection(hook_socket_path(), timeout=rem)
        conn.request('POST', '/agy-hook', body=body,
                     headers={'Content-Type': 'application/json', 'Connection': 'close'})
        resp = conn.getresponse()
        _drain(resp, deadline)
    except Exception:  # noqa: BLE001 - notch being closed or slow must never touch agy
        pass
    finally:
        close = getattr(resp, 'close', None)
        if callable(close):
            try:
                close()
            except Exception:  # noqa: BLE001
                pass
        if conn is not None:
            conn.close()


def post_to_notch(body, timeout, reserve=0.0):
    """POST within min(timeout, what the whole hook has left minus `reserve`). The request runs in a daemon
    thread that is waited for only until that deadline, so a server that answers byte by byte (each recv just
    under the socket timeout) or stalls in the headers cannot hold the hook past it."""
    deadline = min(time.monotonic() + timeout, time.monotonic() + _left() - reserve)
    if deadline - time.monotonic() <= MIN_STEP:
        return False
    worker = threading.Thread(target=_post, args=(body, deadline), daemon=True)
    worker.start()
    worker.join(max(0.0, deadline - time.monotonic()))
    return not worker.is_alive()


def _is_subagent(data, pid):
    try:
        here = os.path.dirname(os.path.abspath(__file__))
        if here not in sys.path:
            sys.path.insert(0, here)
        import agy_cmux_hook
        return agy_cmux_hook.is_subagent_invocation(data, pid=pid)
    except Exception:
        return False


def main():
    _DEADLINE[0] = time.monotonic() + TOTAL_BUDGET
    try:
        _main()
    finally:
        _DEADLINE[0] = None


def _main():
    is_pretool = False
    hook_error = False
    raw = b''
    try:
        try:
            buf = getattr(sys.stdin, 'buffer', None)
            raw = buf.read() if buf is not None else sys.stdin.read().encode('utf-8')
            data = json.loads(raw.decode('utf-8', 'replace') or '{}')
        except Exception:  # noqa: BLE001 - ValueError, RecursionError from deep nesting, read errors
            # Same rule as the workdir guard: a PreToolUse that cannot be parsed keeps agy's own prompt.
            is_pretool = top_level_event(raw) == 'PreToolUse'
            raise
        if isinstance(data, dict):
            is_pretool = data.get('hookEventName') == 'PreToolUse'
            reserve = PRETOOL_RESERVE if is_pretool else 0.0
            if data.get('conversationId') and data.get('hookEventName'):
                pid = agy_pid(reserve=reserve)
                if _left() - reserve > MIN_STEP and not _is_subagent(data, pid):
                    body = json.dumps(payload(data, pid), ensure_ascii=False).encode('utf-8')
                    post_to_notch(body, 1.0, reserve=reserve)
    except Exception:  # noqa: BLE001 - never touch agy on unexpected hook error
        hook_error = True
    if is_pretool:
        if hook_error:
            out = {'decision': 'ask'}
        else:
            try:
                out = pretool_decision()
            except Exception:  # noqa: BLE001
                out = {'decision': 'ask'}
        sys.stdout.write(json.dumps(out, ensure_ascii=False))
    else:
        sys.stdout.write('{}')


if __name__ == '__main__':
    main()

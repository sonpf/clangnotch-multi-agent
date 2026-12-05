"""HTTP framing on ClangNotch's local user-only Unix socket."""
import http.client
import os
from pathlib import Path
import socket
import stat


def hook_socket_path(home=None):
    # Match HookSocket.swift, including Darwin's 104-byte Unix address limit.
    path = Path.home() if home is None else Path(home)
    path = path / 'Library/Application Support/ClangNotch/hook.sock'
    if len(os.fsencode(path)) >= 104:
        return Path('/private/tmp') / f'clangnotch-{os.getuid()}' / 'hook.sock'
    return path


class HookConnection(http.client.HTTPConnection):
    def __init__(self, path, timeout):
        super().__init__('localhost', timeout=timeout)
        self.path = Path(path)

    def connect(self):
        uid = os.getuid()
        folder = self.path.parent.lstat()
        endpoint = self.path.lstat()
        if not (stat.S_ISDIR(folder.st_mode) and folder.st_uid == uid and not folder.st_mode & 0o077
                and stat.S_ISSOCK(endpoint.st_mode) and endpoint.st_uid == uid):
            raise PermissionError('ClangNotch socket is not private')
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            sock.settimeout(self.timeout)
            sock.connect(os.fspath(self.path))
        except Exception:
            sock.close()
            raise
        self.sock = sock

    def peer_pid(self):
        # Darwin's SOL_LOCAL and LOCAL_PEERPID. This is the peer of this
        # connection, not a PID found by checking a path before connecting.
        pid = self.sock.getsockopt(0, 2)
        if pid <= 1:
            raise PermissionError('ClangNotch peer PID missing')
        return pid

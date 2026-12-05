# Notch MCP & Hook Bridge

Python bridge components connecting external CLI coding agents to the local ClangNotch macOS app over its owner-verified UNIX domain socket (`~/Library/Application Support/ClangNotch/hook.sock`).

## Files

- `clangnotch_socket.py` — Zero-dependency HTTP-over-UNIX-socket client (`HookConnection`) that verifies socket ownership (`uid == os.getuid()`), file mode (`0600`), and non-symlink directory safety before connecting.
- `agy_notch.py` — Hook event forwarder translating CLI lifecycle events (session start, tool invocation, turn completion, model/title updates) into ClangNotch hook payloads.
- `agy_notch_mcp.py` — Stdio JSON-RPC MCP server exposing `ask_user_via_notch`, allowing any MCP-compatible coding agent to present structured multiple-choice or free-text questions directly in the MacBook notch and receive human answers back cleanly (with graceful `fallback` status when the notch is unavailable).
- `agy_notch_test.py` — Unit tests covering hook forwarding and edge cases.

> **Note:** `agy_notch_mcp.py` optionally imports local cmux process-verification helpers (`agy_cmux_hook`, `agy_team._agy_identity`) to bind notch prompts strictly to the active terminal tab and prevent spoofed or background processes from taking over the notch.

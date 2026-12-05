# Notch MCP & Hook Bridge

Python bridge components connecting external CLI coding agents to the local ClangNotch macOS app over its owner-verified UNIX domain socket (`~/Library/Application Support/ClangNotch/hook.sock`).

## Files

- `clangnotch_socket.py` — Zero-dependency HTTP-over-UNIX-socket client (`HookConnection`) that verifies socket ownership (`uid == os.getuid()`), file mode (`0600`), and non-symlink directory safety before connecting.
- `agy_notch.py` — Hook event forwarder translating CLI lifecycle events (session start, tool invocation, turn completion, model/title updates) into ClangNotch hook payloads.
- `agy_notch_mcp.py` — Stdio JSON-RPC MCP server exposing `ask_user_via_notch`, allowing any MCP-compatible coding agent to present structured multiple-choice or free-text questions directly in the MacBook notch and receive human answers back cleanly (with graceful `fallback` status when the notch is unavailable).
- `agy_notch_test.py` — Unit tests covering hook forwarding and edge cases.
- `mcp-config.example.json` — Example MCP client configuration for connecting `ask_user_via_notch` to any stdio-MCP coding agent (Gemini CLI, Claude Code, Codex, or **Grok Build**).

## Connecting Any MCP Coding Agent (Including Grok Build)

Register the stdio MCP server in your agent's MCP configuration (see [mcp-config.example.json](mcp-config.example.json)):

```json
{
  "mcpServers": {
    "notch_question": {
      "command": "python3",
      "args": ["/path/to/clangnotch-multi-agent/extras/notch-mcp-bridge/agy_notch_mcp.py"]
    }
  }
}
```

Once connected, the agent can call `ask_user_via_notch` to surface structured multiple-choice or free-text prompts in the MacBook notch without stealing terminal focus. If ClangNotch is not running or the session is outside a verified terminal tab, the server returns `{"status": "fallback"}` so the agent falls back cleanly to standard CLI prompts.

> **Note:** `agy_notch_mcp.py` optionally imports local cmux process-verification helpers (`agy_cmux_hook`, `agy_team._agy_identity`) to bind notch prompts strictly to the active terminal tab and prevent spoofed or background processes from taking over the notch.

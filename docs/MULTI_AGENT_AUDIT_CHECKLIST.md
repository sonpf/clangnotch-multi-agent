# Multi-Agent CLI & Hook Audit Checklist

A 6-point operational audit standard distilled from running multiple coding agents (Claude Code, Codex, Gemini CLI) in parallel alongside macOS UI surfaces (notch monitor, terminal sidebar, and session automation hooks).

## Why This Standard Exists

Traditional file-by-file or diff-only audits broke down in two recurring ways when maintaining a multi-agent hook environment:

1. **Consumer state drift:** Multiple consumers (Swift notch UI, JS/Python sidebar, status indicators, and idle automation) independently inferred session state from overlapping logs and hooks, so fixing one consumer routinely desynchronized the others.
2. **AI reviewer defect-invention bias:** Unbounded multi-round AI code reviews repeatedly rejected patches over synthetic edge cases (such as contrived local file corruption or artificial double-mock races), bloating code without fixing real runtime bugs.

This checklist replaces static diff reviews with **live-environment parity checks** and a **bounded severity gate**.

---

## The 6-Point Audit Standard

### 1. Live-Environment Parity & Silent-Stall Forensics First
- Before reading source code, dump and cross-check every open terminal session across all live surfaces (terminal session state, agent hook logs, sidebar computed state, and notch in-memory state) to isolate **tabs where consumers disagree**.
- Inspect runtime logs not only for tracebacks, but also for **error-free silent stalls**: long-lived unfinished `PreInvocation` hooks (30+ minutes), repeated lifecycle ping-pong (`working` / `idle` oscillation on the same tab), or repeated title overwrites.
- **Definition of done:** Not "unit tests pass," but **zero live-state mismatches immediately after deployment and 24 hours later**.

### 2. Three-Tier Artifact Consistency & Loop Resource Budgets
- Verify that **(a) source tree**, **(b) built artifacts** (signed app bundle, generated sidebar script, hook symlinks), and **(c) long-running processes** (old MCP helpers or wrapper scripts still held by open tabs) all match the same revision.
- Apply runtime file updates atomically (write temp file + rename) so periodic polling loops never observe half-written JSON or scripts.
- Measure the total serial execution time of periodic background loops (for example, a 20-second sync tick) and payload size budgets (such as IPC socket or metadata string limits) on every audit.

### 3. Single Truth Table Across Consumers Before Editing
- Before modifying any state-detection heuristic (waiting markers, exited rows, grace periods, session bindings, or worker threads), lock down a **single truth table** confirming that all consumers (notch, sidebar, tab indicators, and idle automation) produce the exact same classification for each input state.
- Search across Swift, JavaScript, and Python consumers to ensure rules are not silently duplicated or diverged; prefer unifying shared classifiers over adding one-off exceptions.

### 4. Replay-Based Automated Regression Over Manual Matrices
- Instead of manually inspecting dozens of state combinations, replay real captured hook and session logs in automated regression suites covering high-risk sequences:
  1. `Esc` cancellation followed by consecutive `/clear` or `/new` resets and a subsequent normal completion badge.
  2. `/resume` restoration and switching between different agent CLIs inside the same terminal tab.
  3. Interactive selection prompts vs. non-interactive status banners.
  4. Parent session exit while child/background subagents are still active.
  5. Clock jumps across macOS sleep/wake cycles.
  6. Canary checks when upstream CLIs or terminal hosts update.

### 5. Risk-Tier Separation: Passive Display vs. Side-Effectful Actions
- Separate **passive UI display** (notch, sidebar, status badges) from **external side-effect actions** (injecting terminal input for idle compaction or message wake-up, deleting/archiving files, or modifying external state).
- Passive display layers should use **leases and eventual convergence** so orphaned or stalled sessions never stay permanently stuck in a `working` state.
- Side-effectful automation must stay behind explicit feature flags and re-verify the originally proven process generation, session binding, empty input buffer, and absence of waiting prompts **immediately before the write/send boundary** (without silently re-querying and overwriting baseline invariants mid-flight).

### 6. End-to-End Contract Checks & 2-Round Review Severity Gate
- Whenever a shared IPC or JSON contract changes, feed the **real producer output** directly into the **real consumer** (Swift checks, JS runtime evaluation, or downstream Python modules) rather than testing against hand-written mocks alone.
- **Blocking criteria (P1/P2 only):**
  1. State misdisplay or stuck UI reproducible in real user workflows.
  2. Erroneous terminal input, data loss, or unintended external side effects.
  3. Measured live-environment mismatch across consumers.
- Non-reproducible synthetic corruption of owner-only (`0600`) local state files or artificial mock-only races are logged as non-blocking notes. **Reviews cap at 2 rounds** (initial review + one verification pass).

---

## Next Architectural Steps (Minimal-Surgery Roadmap)

1. **Single State Truth File (`session-truth.json`):** Compute canonical per-tab state (`working`, `needs_input`, `unread_done`, `idle`, `uncertain`), process generation, compaction eligibility, and exited-session status once at the front of the sync loop, and let all UI consumers read that single file instead of re-deriving state independently.
2. **Read-Only State Dump & 1-Second Live Doctor (`doctor.py`):** Expose a read-only in-memory state dump command over the notch UNIX socket so a single diagnostic script can diff all live surfaces in under a second and log only persistent (> 5 minute) mismatches.

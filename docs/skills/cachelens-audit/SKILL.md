---
name: cachelens-audit
description: Strictly read-only macOS AI IDE & coding agent disk/risk audit using the CacheLens CLI (`cachelens scan --json` and `cachelens rules verify --json`). Summarizes footprint, risk levels, runaway writers, layout drift, and deletion cost/recovery paths without ever deleting or modifying files.
---

# CacheLens Read-Only Audit Skill

Use this skill when a user asks to inspect disk usage, caches, runaway writers, or rule health across AI IDEs and coding agents on macOS (Cursor, Claude Code, Codex, Antigravity, Windsurf, Trae, Ollama, LM Studio, Hugging Face, OpenCode, Roo Code, Cline, Continue, Zed, Aider, Xcode).

## Hard Safety Contract (Read-Only)

1. **NEVER run `cachelens clean`** (not even with `--dry-run` unless the user explicitly asks to preview a specific `--path` dry-run; even then, never omit `--dry-run`).
2. **NEVER delete, move, trash, or modify any user cache/state files** (`rm`, `trash`, `mv`, `unlink`, `osascript` Trash calls, etc.).
3. **NEVER read or echo secret file contents** (`.env`, `auth.json`, `.credentials*`, `mcp.json`, `mcp_config.json`). Only report metadata returned by `cachelens` (`toolId`, `path`, `bytes`, `classification`).
4. **Human-in-the-loop cleanup only**: After presenting the audit, direct the user to inspect and confirm items themselves in `CacheLens.app` (or run their own manual `cachelens clean --path ...` after quitting the owning tool).

## Step 1: Locate the `cachelens` CLI

Check for `cachelens` in the following order (macOS):

1. `command -v cachelens`
2. `/Applications/CacheLens.app/Contents/MacOS/cachelens`
3. Inside a CacheLens source checkout: `swift run cachelens`

If none is available, stop and tell the user how to install CacheLens:
- Homebrew Cask: `brew tap ggxx39/cachelens && brew install --cask cachelens`
- Or download the notarized DMG from `https://github.com/ggxx39/cachelens-releases/releases/latest`

## Step 2: Run Read-Only Scan & Rule Verification

Execute both read-only JSON commands (do not pass any mutating flags):

```bash
cachelens scan --json
cachelens rules verify --json
```

Notes:
- `cachelens rules verify --json` exits with status `0` when clean, or exit code `5` when blocking catalog issues or local layout drift items are found. Exit code `5` still prints the full JSON `RuleHealthReport` to stdout — parse it even on exit code `5`!
- To inspect a custom home directory (e.g. a test fixture), pass `--home <PATH>` to both commands.

## Step 3: Analyze the JSON Output

From `cachelens scan --json`:
- **`summary`**: `toolCount`, `itemCount`, `totalBytes`, `safeBytes`, `reviewBytes`, `protectBytes`, `selectableCount`.
- **`buckets`**: per-tool breakdown (`toolId`, `displayNameEN`/`displayNameZH`, `totalBytes`, `safeBytes`, `reviewBytes`, `protectBytes`, `itemCount`).
- **`items`**: sorted largest-first (`toolId`, `category`, `path`, `bytes`, `classification`):
  - `classification.risk`: `"safe"` | `"review"` | `"protect"`
  - `classification.type`: `"disposableCache"` | `"logs"` | `"indexesHistory"` | `"modelWeights"` | `"settingsConfig"` | `"authCredentials"` | `"unknown"`
  - `classification.mayRecreate`: `true` indicates the owning tool often refills the directory after relaunch (not permanently reclaimable space).
  - `classification.verificationStatus`: `"matched"` | `"unverified"` | `"layoutMismatch"` | `"unmatched"`. Any `"unverified"` or `"layoutMismatch"` item was **fail-closed downgraded from Safe to Review**.
  - `classification.deletionCostEN` / `deletionCostZH` and `recoveryHintEN` / `recoveryHintZH`: exact deletion cost and recovery path.

From `cachelens rules verify --json`:
- `safePatternCount`, `scannedItemCount`
- `catalogIssues`: Safe patterns missing `verifiedAgainst`, invalid/expired `verifiedAt` (>180 days), or missing `layoutMarkers`.
- `itemIssues`: local paths downgraded to `.unverified` or `.layoutMismatch`.
- `hasBlockingFindings`: boolean.

## Step 4: Present the Read-Only Audit Report

Structure your response concisely using these sections:

1. **Footprint Overview**
   - Total space across active tools, split into **Safe** (reclaimable caches/logs), **Review** (high-cost history, models, VM bundles, or fail-closed items), and **Protect** (credentials, configs, skills, rules, memories — never selectable).
   - Per-tool table ordered by `totalBytes` descending.

2. **Runaway Writers & Largest Space Consumers**
   - List the top 5–10 largest items with exact size, `risk`, `type`, and whether `mayRecreate` is `true` (e.g., Cursor `snapshots/` / `*.pack`, `DerivedData`, Claude `vm_bundles`, Ollama/LM Studio models).
   - Explicitly warn when a large item is `Review` or `mayRecreate: true` so the user does not expect permanent savings or blindly delete history.

3. **Deletion Cost & Recovery Path (Top Safe & Review Candidates)**
   - For the largest `Safe` and `Review` items, always pair size + path with:
     - **Deletion Cost** (`deletionCostEN` / `deletionCostZH`)
     - **Recovery Path** (`recoveryHintEN` / `recoveryHintZH`)
     - **Process Warning**: remind the user to quit the owning IDE/agent before trashing active caches or snapshots.

4. **Rule Health & Fail-Closed Drift**
   - Summarize `rules verify --json` (`safePatternCount`, `catalogIssues`, `itemIssues`).
   - If any items were downgraded (`unverified` or `layoutMismatch`), flag them explicitly as protected by CacheLens's fail-closed guard.

5. **Safe Next Steps (User Action Only)**
   - Recommend opening `CacheLens.app` to inspect items visually and move selected items to Trash with automatic JSONL receipts and Put-Back recovery.
   - Do **not** offer to run `cachelens clean` or delete files on the user's behalf.

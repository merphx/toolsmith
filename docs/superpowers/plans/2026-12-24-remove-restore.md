# toolsmith-repo remove and restore: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add `toolsmith-repo remove` and `restore`, so a tool can be retired (leaving a sign-post stub) and brought back, and let the toolsmith agent run both.

**Architecture:** `remove` and `restore` follow `move`'s shape in `bin/toolsmith-repo`: take the lock, run every refusal before any write, snapshot, write, rewrite the catalogue, adopt stray `bin/` files, commit once. A removed tool is an executable `sh` stub whose first lines are data headers (`toolsmith-removed:`, `toolsmith-restore:`). `write_catalog` lists stubs under `## Removed`. Re-running a command is the crash recovery.

**Tech stack:** bash 3.2 (macOS `/bin/bash`), git, the existing `tests/lib.sh` harness.

**Spec:** `docs/superpowers/specs/2026-12-24-remove-restore-design.md`. Read it first; this plan only records what the spec leaves to the implementer, plus the order of work.

## Global constraints

- `bin/toolsmith-repo` runs under `/bin/bash` 3.2: no `mapfile`, `${var,,}`, associative arrays, or `&>>`.
- Exit codes keep their current meanings. New refusals reuse: 1 (no such tool, bad usage, not removed), 2 (operation failed, no real version found, uncommitted tool), 5 (mid-rebase), 7 (no `toolsmith-v1:` header), 9 (target occupied). The stub itself exits **127**.
- `-m <message>` is required for `remove`: non-empty, one line (no newline).
- `remove` and `restore` take `--project <dir>` and `--lock-tries <n>` (parsed like `install`). `move` does not accept `--lock-tries`; leave it.
- Re-running prints the same keys as a first run, plus the "nothing changed" note from `commit_paths`.
- Headings in docs are sentence case; NZ English; GFM.
- Do not hand-edit `.opencode/agent/toolsmith.md`: regenerate with `everyharness generate` (Task 5).
- Commit through the `creative-commits` skill after each task. Push after each commit. Branch: `feat/remove-restore-subcommands`, in this worktree.

## Baseline

`bash tests/run` on this machine already fails `test-repo-path.sh` and `test-test-repo.sh` (macOS `/var` vs `/private/var` canonicalisation, and `/private` not writable). They are unrelated to this work. "All tests pass" below means every other file passes and those two fail with the same assertions as before.

## Review focus

Input classes the spec implies but no single task's happy path exercises. Each has its test in the owning task.

1. A message containing `$(touch x)`, backticks, quotes, `%s`, backslashes, a leading `-`, and ` -- ` inside it: the stub prints it literally and the catalogue/re-run matching still parses it (Task 2).
2. A project root with a space in its path: the restore hint in the stub and output is shell-quoted so it can be pasted (Task 2).
3. Remove, install over the stub, remove again, then restore: `restore` brings back the *newest* real version, not the first (Task 3).
4. `move` on a stub would leave a wrong restore hint: refuse it (Task 2, my call; not in the spec, so flag it in the PR).
5. A run killed after the stub is written but before the commit, with a stale lock left behind: the next `remove` takes the lock and finishes (Task 2).

---

### Task 1: Stub detection and the catalogue's Removed section

**Files:**
- Modify: `bin/toolsmith-repo` (`header_purpose` ~400, `write_catalog` ~410, `catalog_line` ~423)
- Test: `tests/test-catalog.sh`

**Interfaces:**
- Produces:
  - `stub_header <file>`: prints `<date> -- <message>` from a `# toolsmith-removed:` line in the first five lines (stubs always use `#`). Split on the first ` -- ` only; the date never contains one. Exit 0 if a stub, 1 if not.
  - `catalog_entry <tool path>`: the catalogue line for a tool: `catalog_line` for a real tool, `- <path> -- removed <date>: <message>` for a stub.
  - `write_catalog <scope_dir>` (existing signature): live tools first (as today), then, only if there is at least one stub, a `## Removed` heading and the stubs. Both groups sorted with `LC_ALL=C`.

- [ ] **Step 1: Write the failing tests in `tests/test-catalog.sh`**
  - `test_removed_section`: a scope with live tool `a` and stub `b` (write the stub bytes with `add_tool`; header `# toolsmith-removed: 2026-12-01 -- replaced by x`). `toolsmith-repo catalog` gives:
    ```
    $CATALOG_HEADER
    - $REPO/bin/a -- Purpose A
    ## Removed
    - $REPO/bin/b -- removed 2026-12-01: replaced by x
    ```
  - `test_no_removed_heading_without_stubs`: only live tools, no `## Removed` line.
  - `test_message_with_separator`: message `a -- b` round-trips into the catalogue line whole.
- [ ] **Step 2: Run** `bash tests/run tests/test-catalog.sh`. Expected: the three new tests FAIL.
- [ ] **Step 3: Implement** `stub_header` beside `header_purpose` (same `sed` style, `LC_ALL=C`, first five lines, first match), `catalog_entry`, and the two-group `write_catalog`. Switch `install_locked`/`move_locked` `catalog=` output to `catalog_entry`.
- [ ] **Step 4: Run** `bash tests/run tests/test-catalog.sh tests/test-install.sh tests/test-move.sh`. Expected: PASS.
- [ ] **Step 5: Commit and push.**

---

### Task 2: `remove`

**Files:**
- Modify: `bin/toolsmith-repo` (new `cmd_remove`, `remove_locked`, `write_stub`; `main`; `usage`; `move_locked` stub refusal)
- Modify: `tests/tools-repo-helpers.sh` (move `dead_pid`, `hold_lock`, `drop_lock` here from `tests/test-install.sh`, which sources it)
- Create: `tests/test-remove.sh`

**Interfaces:**
- Consumes: Task 1's `stub_header`, `catalog_entry`, `write_catalog`; existing `check_name`, `ensure_repo`, `resolve_scope`, `with_lock`, `refuse_mid_rebase`, `snapshot_writes`, `note_new_dirs`, `scope_prefix`, `write_project_file`, `adopt_uncommitted`, `commit_paths`, `header_purpose`.
- Produces:
  - `toolsmith-repo remove <name> -m <message> [--project <dir>] [--lock-tries <n>]`. Output keys: `note=`, `removed=<abs path>`, `catalog=`, `commit=`, `adopted=`.
  - `write_stub <dest> <name> <date> <message> <restore command>`: writes an executable stub to `$LOCK_DIR/tool`, then the caller renames it into place.
  - Commit message: `Remove <name>: <message>`.

Stub format (pin it; Task 3 and the tests rely on it):

```
#!/bin/sh
# toolsmith-removed: <date> -- <message>
# toolsmith-restore: toolsmith-repo restore <name> [--project '<SCOPE_ROOT>']
```

then a body that prints the tool name, both header values, and a hint that a caller without `toolsmith-repo` on its `PATH` can ask the toolsmith agent to restore it, all to stderr, then `exit 127`. The body reads the values back from its own comment lines (`sed -n ... "$0"`), so no user text is ever interpolated into shell code. `--project` appears only for a project-scoped tool, and the path is single-quoted, with each embedded `'` written as `'\''`.

- [ ] **Step 1: Move the lock helpers** (`dead_pid`, `hold_lock`, `drop_lock`) into `tests/tools-repo-helpers.sh`. Run `bash tests/run tests/test-install.sh`: PASS.
- [ ] **Step 2: Write the failing tests in `tests/test-remove.sh`** (copy the file header and `new_project` helper from `tests/test-move.sh`). Each test is its own `test_*` function:
  - `test_remove_global`: after `install_new x "Does x"`, `tr_run remove x -m "replaced by y"` → rc 0; `bin/x` is executable and `stub_header`-style first lines match; catalogue has `## Removed` and `- $REPO/bin/x -- removed <date>: replaced by y`; `removed=$REPO/bin/x`; one new commit with subject `Remove x: replaced by y`; work tree clean; lock released.
  - `test_remove_project`: same with `--project "$PROJ"`; the stub's restore line contains `--project '<canonical root>'` (the root has a space).
  - `test_stub_runs`: running the stub exits 127, stdout empty, stderr contains the message, the removal date, and the restore line, and the toolsmith-agent hint.
  - `test_message_is_literal` (Review focus 1): message `$(touch $T_HOME/pwned) `id` "q" 'q' %s \n -x -- y`: stub stderr contains it verbatim, `pwned` does not exist, the catalogue line holds it whole.
  - `test_refusals`: no `-m` (rc 1); `-m ""` (1); message with a newline (1); unknown tool (1); uncommitted tool (2; nothing changed on disk, `repo_state` equal before and after); committed tool with no `toolsmith-v1:` header (7); mid-rebase (5, make `.git/rebase-merge`).
  - `test_rerun_same_message`: after a first `remove`, run it again with the same message → rc 0, same keys, note `nothing changed`, no new commit.
  - `test_rerun_different_message`: rc 9, nothing changed.
  - `test_crash_recovery` (Review focus 5): install `x`; write the stub by hand (via the `remove` output of a throwaway repo, or `printf` of the pinned format) without committing, `hold_lock "$(dead_pid)"`; `remove x -m <same>` → rc 0, one commit, clean tree, lock released.
  - `test_adopts_other_uncommitted`: another uncommitted file in `bin/` is committed with it and reported as `adopted=`.
  - `test_failed_commit_rolls_back`: `fail_commits`; `remove` exits 2 and `repo_state` is unchanged (the tool is back to its real content).
  - `test_move_refuses_stub` (Review focus 4): `move x --project "$PROJ" --to project` on a stub exits 1, stderr says it was removed and to restore it first.
- [ ] **Step 3: Run** `bash tests/run tests/test-remove.sh`. Expected: FAIL (unknown subcommand `remove`).
- [ ] **Step 4: Implement** `cmd_remove` (parse args like `cmd_install`: `-m`, `--project`, `--lock-tries`, one `<name>`; validate before the lock) and `remove_locked` with the check order in the spec's "`remove`" section: mid-rebase, exists, stub re-run (same message → finish; different → exit 9), committed, header. Reuse `move_locked`'s write order. Write the stub to `$LOCK_DIR/tool`, `chmod +x`, `mv -f` into place. Add the stub refusal to `move_locked` before its writes. Add `remove` to `main` and to `usage` (subcommand text, `removed=` key, exit 9's new meaning).
- [ ] **Step 5: Run** `bash tests/run tests/test-remove.sh tests/test-move.sh tests/test-install.sh tests/test-catalog.sh`. Expected: PASS.
- [ ] **Step 6: Commit and push.**

---

### Task 3: `restore`

**Files:**
- Modify: `bin/toolsmith-repo` (new `cmd_restore`, `restore_locked`, `last_real_version`; `main`; `usage`)
- Create: `tests/test-restore.sh`

**Interfaces:**
- Consumes: everything Task 2 consumes, plus `stub_header`, `blob_or_absent`.
- Produces:
  - `toolsmith-repo restore <name> [--project <dir>] [--lock-tries <n>]`. Output keys: `note=`, `restored_from=<commit>`, `catalog=`, `commit=`, `adopted=`.
  - `last_real_version <repo-relative path>`: prints `<commit> <blob>` for the newest commit on `HEAD` where the file's first five lines contain a `toolsmith-v1:` header, or nothing. Approach: `git log --format=%H -- <path>`, then `git show <commit>:<path>` per commit until a header matches. Skip commits where the path was deleted (`git show` fails there).
  - Commit message: `Restore <name>`.

- [ ] **Step 1: Write the failing tests in `tests/test-restore.sh`:**
  - Copy the file header and the `new_project` helper from `tests/test-move.sh`.
  - `test_round_trip`: install `x` (record bytes and the executable bit), `remove`, `restore` → bytes identical, `-x`, catalogue lists `x` live and has no `## Removed` heading, one commit `Restore x`, `restored_from=` is the commit that had the real tool, tree clean.
  - `test_round_trip_project`: same with `--project`.
  - `test_newest_version` (Review focus 3): install `x` v1, remove, install v2 over the stub (stage, write, install), remove again, restore → v2 content.
  - `test_refusals`: unknown tool (1); a live tool with uncommitted edits, so it differs from its newest real version (1, stderr says it is not removed); no real version in history (2; commit a hand-made stub with `t_git` that has no earlier real version); mid-rebase (5).
  - `test_restore_live_tool_is_noop`: `restore` on an installed tool that was never removed exits 0, notes `nothing changed`, and makes no commit. The spec's check order causes this; mention it in the PR.
  - `test_rerun_after_commit`: restore twice → second rc 0, note `nothing changed`, no new commit.
  - `test_crash_recovery`: after `remove`, copy the real bytes back by hand (uncommitted, `chmod +x`) and `hold_lock "$(dead_pid)"`; `restore x` → rc 0, one commit, clean tree.
  - `test_failed_commit_rolls_back`: `fail_commits`; exit 2; `repo_state` unchanged (still the stub).
- [ ] **Step 2: Run** `bash tests/run tests/test-restore.sh`. Expected: FAIL.
- [ ] **Step 3: Implement** the four spec checks in order (mid-rebase, exists, version lookup exit 2, not-a-stub: matching-version re-run succeeds, otherwise exit 1). Write the restored bytes via `$LOCK_DIR/tool` (`git show <commit>:<path> >`), `chmod +x`, `mv -f`. Add to `main` and `usage`.
- [ ] **Step 4: Run** `bash tests/run tests/test-restore.sh tests/test-remove.sh`. Expected: PASS.
- [ ] **Step 5: Commit and push.**

---

### Task 4: `stage` and `install` over a stub

**Files:**
- Modify: `bin/toolsmith-repo` (`cmd_stage`)
- Test: `tests/test-install.sh`

**Interfaces:**
- Consumes: `stub_header`.
- Produces: `stage <name>` on a stub also prints `note=<name> was removed on <date> (<message>); installing a tool with this name will restore it with your new content`. `install` is unchanged.

- [ ] **Step 1: Write the failing tests in `tests/test-install.sh`:**
  - `test_stage_over_stub_notes_removal`: after `install_new x` + `remove x -m "gone"`, `stage x` prints the note (contains `gone`) and a `base=` equal to the stub's blob.
  - `test_install_over_stub_restores`: stage, `write_tool "$STAGED" "New x"`, install → rc 0, tool is real and executable, catalogue lists it live with no `## Removed`, tree clean.
  - `test_install_stub_as_tool_refused`: install a staged copy that is still the stub → rc 7.
- [ ] **Step 2: Run** `bash tests/run tests/test-install.sh`. Expected: the first test FAILs; the other two PASS (they pin existing behaviour).
- [ ] **Step 3: Implement** the note in `cmd_stage`, printed after `staged=`/`base=` as a `note=` line.
- [ ] **Step 4: Run** `bash tests/run tests/test-install.sh`. Expected: PASS.
- [ ] **Step 5: Commit and push.**

---

### Task 5: Agent, reply format, README, regenerated agent file

**Files:**
- Modify: `agents/toolsmith.md` (failure-rule list ~line 92; new "Removing or restoring a tool" section under the Procedure; step 2's decide list)
- Modify: `references/reply-format.md` (`status:`, `tool:`, `mutates:`)
- Modify: `README.md` (toolsmith-repo description ~line 25; recovery wording; a short "Removing and restoring tools" section)
- Regenerate: `.opencode/agent/toolsmith.md` and any other generated copy (`everyharness generate`; check `git status` for what changed)
- Test: `tests/test-layout.sh`

**Interfaces:**
- Consumes: the command shapes and output keys from Tasks 2–4.
- Produces: agent text that says:
  - run `remove` only when the brief asks, and with a message that names the replacement or says why there is none;
  - run `restore` only when the brief asks, never on its own initiative;
  - reply `status: removed` (`tool:` is the stub's path, `mutates: no`) or `status: restored` (`tool:` is the restored tool);
  - the failure rule's command list covers `remove` and `restore`.

- [ ] **Step 1: Write the failing tests in `tests/test-layout.sh`**, in the style of `test_agent_scope_rules` (using `flat` and `assert_contains`):
  - the agent text contains `toolsmith-repo remove`, `toolsmith-repo restore`, and the phrases "only when the brief asks" for each;
  - `references/reply-format.md` lists `removed` and `restored` in `status:`;
  - the failure rule's list names `remove` and `restore`.
- [ ] **Step 2: Run** `bash tests/run tests/test-layout.sh`. Expected: FAIL.
- [ ] **Step 3: Edit** `agents/toolsmith.md`, `references/reply-format.md` and `README.md` as above. The README documents: removing, the stub and its exit 127, `restore`, and "after a crash, run the same command again". Update `usage()` if Tasks 2–3 left anything out.
- [ ] **Step 4: Run** `everyharness generate`, then `git status`. Expected: `.opencode/agent/toolsmith.md` changed to match; nothing else unexpected. If `everyharness` isn't installed, stop and ask.
- [ ] **Step 5: Run the whole suite:** `bash tests/run`. Expected: every file PASS except the two baseline failures, with the same assertions failing as before.
- [ ] **Step 6: Commit and push.**

---

## Self-review

- **Spec coverage:**
  - Stub format and exit 127: Task 2.
  - Required `-m`: Task 2.
  - `remove` check order, exit 9 and exit 7: Task 2.
  - `restore` checks and re-run: Task 3.
  - Catalogue `## Removed` section: Task 1.
  - `stage`/`install` over a stub: Task 4.
  - Agent scope, reply format, failure rule: Task 5.
  - `usage()`: Tasks 2 and 3.
  - README: Task 5.
  - Re-run output: Tasks 2 and 3.
  - Crash recovery and stale locks: Tasks 2 and 3.
  - Delivery (stacked branches landing on `main`): handled outside the tasks, in the pull requests after Task 5.
  - Garbage collection: out of scope, per the spec.
- **Type consistency:** `stub_header`, `catalog_entry`, `write_stub` and `last_real_version` are defined once and used with the same names across tasks. The stub's two header lines are the same everywhere.
- **Not in the spec:** `move` refusing a stub (Task 2). Flag it in the PR.
- **Documentation:** `README.md`, `agents/toolsmith.md`, `references/reply-format.md` and `usage()` are covered by Tasks 2, 3 and 5. `hooks/inject` needs no change, because stub catalogue lines start with `removed <date>:`.

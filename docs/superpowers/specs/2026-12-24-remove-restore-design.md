# Design: `toolsmith-repo remove` and `restore`

## Intent

Tools in a toolsmith repo get replaced. The overlapping Atlassian tools are being replaced by `~/Dev/ee-tools`. `toolsmith-repo` has no way to retire a tool, and `agents/toolsmith.md` forbids changing the tools repo except through `toolsmith-repo`. So neither the toolsmith agent nor a caller agent can remove a tool cleanly. The only route today is a hand edit, which the next `install` or `move` adopts.

This design adds two subcommands:

- `remove` retires a tool and leaves a sign-post at its old path.
- `restore` brings a removed tool back.

Removal has to be cheap to undo. That's what makes it safe to give `remove` to the agent.

## Goals

- **Remove a tool in one command.** `remove` deletes a tool from either scope (global or project) and commits, using the same lock, rollback and commit plumbing as `install` and `move`.
- **Leave a sign-post.** An agent that runs a removed tool by its absolute path gets a plain message: what was removed, when, why or what replaces it, and how to restore it. It never gets "command not found", so it doesn't go hunting through its environment.
- **Show removed tools in the catalogue.** Each scope's `CATALOG.md` lists them separately, so nobody picks one for new work.
- **Restore a tool in one command.** `restore` brings back the last real version of a tool from git history.
- **Recover by re-running.** If the process is killed by a signal it can't trap (`SIGKILL`, power loss), the caller runs the same command again.
- **Let the agent remove and restore tools.** The toolsmith agent can run `remove` or `restore` when a brief asks for it.

## Non-goals

- **Garbage collection.** Stubs pile up. Each user has their own tools repo and removals should be rare, so we'll revisit this if it becomes a nuisance.
- **Finding callers.** `remove` doesn't search skills, AGENTS.md files or other tools for references. The stub is the safety net.
- **Rename and replace in one step.** A replacement is a separate `install`, or lives outside toolsmith altogether, as with ee-tools.
- **Graceful handling of `SIGKILL`.** Idempotent re-runs are enough.

## Anti-goals

- **A dead end without a sign-post.** Every stub carries a message, even if it only says "never worked and not worth fixing".
- **Removal that can't be undone.** If `restore` can't find a real version, that's a bug.
- **Stubs mistaken for live tools.** No catalogue line, `stage` output or agent reply may present a stub as a usable tool.

## Constraints

- `bin/toolsmith-repo` must keep running under macOS's `/bin/bash` 3.2.
- **Same plumbing as `move`.** That means:
  - `check_name`
  - `ensure_repo`
  - `resolve_scope`
  - `with_lock`
  - `refuse_mid_rebase`
  - `snapshot_writes` and `rollback_writes`
  - `write_catalog`
  - `adopt_uncommitted`
  - `commit_paths`
  - key=value output on stdout
  - errors on stderr
  - every refusal comes before any write
- **Existing exit codes keep their meanings.** New refusals reuse a code where its meaning fits.
- **Tests follow the existing style.** There's one `tests/test-<subcommand>.sh` per subcommand, run by `tests/run`, using `tests/lib.sh` and `tests/tools-repo-helpers.sh`.
- **The generated agent file isn't edited by hand.** `.opencode/agent/toolsmith.md` is generated from `agents/toolsmith.md` by everyharness. Regenerate it with `everyharness generate`, as `README.md` describes.
- **`--lock-tries`.** `remove` and `restore` parse it as `install` does. (`move` doesn't accept it today, and this design doesn't change that.)

## Approaches considered

### Where the removal record lives

| Approach | Trade-off |
|---|---|
| **A stub at the old path (chosen)** | An agent calling the old path gets the explanation straight away. Costs: clutter in `bin/`, and code paths that must recognise a stub. |
| A "Removed" section in `CATALOG.md` only | Keeps `bin/` clean, but only helps if the agent thinks to read the catalogue after "command not found", which is the step we're trying to make unnecessary. |

We chose the stub, and the catalogue gets a "Removed" section as well.

### Recovery after a crash

| Approach | Trade-off |
|---|---|
| **Re-running finishes the job (chosen)** | Fits `adopt_uncommitted`, which already sweeps leftover `bin/` files into the next commit. Recovery is "run the same command again". |
| Write to a temp file, commit, then rename into place | Narrows the gap but doesn't remove it: a kill between the commit and the rename leaves git and the disk out of step. It also breaks the "write, then `commit_paths`" pattern that `install` and `move` share. |

## Decisions

### The stub

- **Format.** A POSIX `sh` script. The first five lines carry a marker header in place of `toolsmith-v1:`:

  ```sh
  #!/bin/sh
  # toolsmith-removed: 2026-12-24 -- replaced by `ee-confluence adf validate`
  ```

  `toolsmith-removed:` and `toolsmith-v1:` never appear in the same file.
- **Behaviour.** When run, the stub ignores its arguments and stdin, and prints to stderr:
  - the tool name and removal date
  - the message
  - the restore command, `toolsmith-repo restore <name>`, with `--project <SCOPE_ROOT>` for a project-scoped tool (the project root, as stored in the scope's `PROJECT` file)
  - a hint that a caller without `toolsmith-repo` on its `PATH` can ask the toolsmith agent to restore it

  The stub names `toolsmith-repo` without a path, because the plugin's install path changes on upgrade.

  It then exits **127**, the same code as "command not found", so scripts that check for a missing command still react correctly.
- **Quoting.** The message is printed as text and never run as shell code. For example, use a here-doc with a quoted delimiter, or have the stub read its own header line.
- **Permissions.** The stub is executable, like any installed tool.
- **Atomic write.** The stub is written beside the lock and renamed into place, as `install` does with `$LOCK_DIR/tool`. Readers never see half a stub.

### `remove <name> -m <message> [--project <dir>] [--lock-tries <n>]`

- **The message is required.** It must be non-empty and a single line, with no newlines. `-m` without a value is a usage error, exit 1.
- **Order of checks, all under the lock and before any write:**
  1. `refuse_mid_rebase remove`, exit 5.
  2. `bin/<name>` must exist in the scope. If it doesn't, exit 1 with "no tool named …", as `move` does.
  3. If `bin/<name>` is already a stub, the command is a re-run:
     - **Same message (date ignored):** finish any pending work (rewrite the catalogue, adopt, commit) and succeed. If there's nothing to commit, succeed with `commit_paths`' "nothing changed" note.
     - **Different message:** exit 9 with a message saying the tool is already removed. Point to `restore` and then `remove` again to change the sign-post. Exit 9 already means "the target is occupied" for `move`, which fits.

     A matching stub that was never committed (for example, written by hand) is treated the same way and committed. That's the state a killed run leaves behind, so it can't be told apart.
  4. Otherwise `bin/<name>` must be committed, like `move`'s check (exit 2 if not). `remove` retires committed tools. It doesn't discard work nobody has installed.
  5. It must also have a `toolsmith-v1:` header (exit 7 otherwise), so `restore` can always find a real version.
- **Writes, in this order:**
  1. `snapshot_writes` for the tool and the scope's `CATALOG.md` (plus `PROJECT` for a project scope).
  2. Write the stub atomically over `bin/<name>`.
  3. `write_catalog`.
  4. `adopt_uncommitted`.
  5. `commit_paths remove "remove again" "Remove <name>: <message>" …`.
- **Output:**
  - `note=` lines
  - `removed=<abs path>`
  - `catalog=<the stub's catalogue line>`
  - `commit=<HEAD>`
  - `adopted=` lines

### `restore <name> [--project <dir>] [--lock-tries <n>]`

- **Checks, under the lock and before any write:**
  1. `refuse_mid_rebase restore`, exit 5.
  2. If `bin/<name>` doesn't exist, exit 1. (Restoring a tool deleted by hand without a stub is out of scope. Its history is still in git.)
  3. Find the newest commit on `HEAD` where `bin/<name>` in this scope had a `toolsmith-v1:` header in its first five lines. If there isn't one, exit 2 and say so. (`remove` only accepts tools with a header, so this means the history was changed by hand.)
  4. If `bin/<name>` isn't a stub:
     - If it matches the version from step 3, this is a re-run. Finish any pending work (catalogue, adopt, commit) and succeed, with `commit_paths`' "nothing changed" note if there's nothing to commit.
     - Otherwise exit 1, "… is not removed".
- **Writes:**
  1. Snapshot the tool and catalogue.
  2. Write the restored content atomically, mode `+x`.
  3. `write_catalog`.
  4. `adopt_uncommitted`.
  5. `commit_paths restore "restore again" "Restore <name>" …`.
- **Output:**
  - `note=` lines
  - `restored_from=<commit>`
  - `catalog=<the tool's catalogue line>`
  - `commit=<HEAD>`
  - `adopted=` lines

### The catalogue

`write_catalog` sorts each `bin/` file into one of two lists:

- **A real tool** gets the existing `- <path> -- <purpose>` line.
- **A stub** goes under a `## Removed` heading after the live list, as `- <path> -- removed <date>: <message>`.

The heading appears only when the scope has at least one stub. Both lists are sorted with `LC_ALL=C`, as today. `CATALOG_HEADER` doesn't change.

`hooks/inject` and the agent instructions tell agents to search the catalogues. Check that a stub's catalogue line can't be mistaken for a live tool by those searches. If it can, adjust the wording.

### `stage` and `install` over a stub

- **`stage <name>` on a stub** copies it as usual, and prints `base=` the stub's blob. It also prints `note=<name> was removed on <date> (<message>); installing will restore it with your new content`.
- **`install` over a stub** works unchanged. The staged file needs a `toolsmith-v1:` header (exit 7 otherwise), so a stub can't be installed as a tool by accident, and installing a real tool over a stub is an implicit restore. Nothing new is needed beyond a test.

### The toolsmith agent

- `agents/toolsmith.md` gains a short "Removing a tool" step:
  - Run `toolsmith-repo remove` only when the brief asks for a removal.
  - The message must name the replacement, or say why there is none.
  - The agent replies with the new `status: removed`.
- The failure rule's list of commands also covers `remove` and `restore`.
- `references/reply-format.md`:
  - adds `removed` and `restored` to `status:`
  - says `tool:` is the stub's path when the status is `removed`
  - shows `mutates:` as not applicable for that status (wording left to the builder)
- The agent may also run `restore` when a brief asks for it, and replies with `status: restored`. A caller without `toolsmith-repo` on its `PATH` then has a way to restore a tool. The agent never runs `restore` on its own initiative, for example to recover a missing tool mid-task.

### Usage and docs

- `usage()` gains both subcommands, their output keys, and any changes to the exit-code list.
- `README.md` documents removing and restoring a tool, the stub, and "re-run the same command after a crash".
- Documentation changes are needed: `README.md`, `agents/toolsmith.md`, `references/reply-format.md`, and `usage()`.

### Delivery

- Work in a worktree on `feat/remove-restore`, branched from `fix/adopt-only-top-level-bin`. Another session has uncommitted edits in the main checkout, so don't touch them.
- `merphx/toolsmith` is now the permanent fork. Open a stack of two PRs into the fork's `main`:
  1. `fix/adopt-only-top-level-bin` into `main`
  2. `feat/remove-restore` into it
- Both land on `main`.

## Tests

Add `tests/test-remove.sh` and `tests/test-restore.sh`, and extend the catalogue and install tests. Cover at least these cases:

- **`remove`, global scope:** creates the stub, rewrites the catalogue with a `## Removed` section, commits, and prints the output keys.
- **`remove`, project scope:** the same, with the restore hint including `--project`.
- **Running the stub:** exits 127, and stderr contains the message and the restore command. A message containing `$(…)`, backticks and quotes is printed literally.
- **`remove` refusals:** a missing `-m`, a multi-line message, an unknown tool, an uncommitted tool, and a committed tool with no `toolsmith-v1:` header.
- **Re-running after a crash:** simulate a kill between the stub write and the commit. For example, write the stub by hand and leave it uncommitted. A re-run with the same message then commits it; a re-run with a different message exits 9.
- **A stale lock from a killed run:** the next `remove` or `restore` takes over the lock and finishes.
- **A full round trip:** `restore` brings back the exact bytes and the `+x` mode the tool had before removal.
- **`restore` refusals:** the tool isn't removed, it doesn't exist, or there's no real version in history.
- **Re-running `restore` after a crash.**
- **`stage` on a stub:** prints the removal note.
- **`install` over a stub:** restores the tool with the new content.
- **`remove` adopting files:** adopts other uncommitted `bin/` files.
- **Mid-rebase:** exits 5.

### Re-run output

A re-run that finds nothing to commit prints the same keys as a first run (`removed=` or `restored_from=`, `catalog=`, `commit=` as the current `HEAD`), plus the "nothing changed" note. Callers can then treat both cases the same way.

## Left to the builder

- The exact wording of the stub's stderr message, the notes and the error messages. Follow the style of the existing messages: say what happened, then what to do.
- How the stub prints its message safely.
- How `restore` searches history. For example, use `git log --format=%H -- <path>` and test each version's header.
- How to check that the message is a single line under bash 3.2.
- Whether helpers such as `is_stub` and `stub_message` live beside `header_purpose`.

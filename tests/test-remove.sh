#!/usr/bin/env bash
# toolsmith-repo remove: retiring a tool into a stub, the stub's behaviour,
# refusals, re-runs after a crash, and rollback.

. "$(dirname -- "$0")/lib.sh"
. "$(dirname -- "$0")/tools-repo-helpers.sh"

# new_project: fresh tools repo plus a git repo for a project, with a space
# in its path. Sets PROJ, PDIR (its scope dir) and KEY.
new_project() {
    new_repo
    PROJ="$T_HOME/src/my app"
    mkdir -p "$PROJ"
    t_git -C "$PROJ" init -q
    tr_run locate --project "$PROJ"
    PDIR=$(kv project_dir)
    KEY=$(kv project_key)
}

today() {
    date +%Y-%m-%d
}

# stub_text <name> <message> <restore args>: the stub's pinned first lines.
stub_text() {
    printf '#!/bin/sh\n# toolsmith-removed: %s -- %s\n# toolsmith-restore: toolsmith-repo restore %s%s\n' \
        "$(today)" "$2" "$1" "$3"
}

test_remove_global() {
    new_repo
    install_new x "Does x"
    local before
    before=$(head_rev)
    tr_run remove x -m "replaced by y"
    assert_rc "remove exits 0" 0
    assert_eq "stderr is empty" "" "$ERR"
    assert_eq "stub is executable" yes "$( [ -x "$REPO/bin/x" ] && echo yes || echo no )"
    assert_eq "stub header lines" "$(stub_text x "replaced by y" '')" "$(head -n 3 "$REPO/bin/x")"
    assert_eq "catalog has a Removed section" "$CATALOG_HEADER
## Removed
- $REPO/bin/x -- removed $(today): replaced by y" "$(cat "$REPO/CATALOG.md")"
    assert_eq "removed= is the stub path" "$REPO/bin/x" "$(kv removed)"
    assert_eq "catalog= is the removed line" "- $REPO/bin/x -- removed $(today): replaced by y" "$(kv catalog)"
    assert_eq "exactly one new commit" 1 "$(t_git -C "$REPO" rev-list --count "$before..HEAD")"
    assert_eq "commit message" "Remove x: replaced by y" "$(t_git -C "$REPO" log -1 --format=%s)"
    assert_eq "commit= is HEAD" "$(head_rev)" "$(kv commit)"
    assert_eq "work tree clean" "" "$(status_of "$REPO")"
    assert_eq "lock released" no "$(exists "$REPO/.git/toolsmith.lock")"
}

test_remove_project() {
    new_project
    install_new x "Does x" --project "$PROJ"
    local before root
    before=$(head_rev)
    root=$(t_canonical "$PROJ")
    tr_run remove x -m "replaced by y" --project "$PROJ"
    assert_rc "remove exits 0" 0
    assert_eq "stub header lines" "$(stub_text x "replaced by y" " --project '$root'")" "$(head -n 3 "$PDIR/bin/x")"
    assert_eq "project catalog has a Removed section" "$CATALOG_HEADER
## Removed
- $PDIR/bin/x -- removed $(today): replaced by y" "$(cat "$PDIR/CATALOG.md")"
    assert_eq "removed= is the stub path" "$PDIR/bin/x" "$(kv removed)"
    assert_eq "exactly one new commit" 1 "$(t_git -C "$REPO" rev-list --count "$before..HEAD")"
    assert_eq "commit message" "Remove x: replaced by y" "$(t_git -C "$REPO" log -1 --format=%s)"
    assert_eq "work tree clean" "" "$(status_of "$REPO")"
    assert_eq "lock released" no "$(exists "$REPO/.git/toolsmith.lock")"
}

test_stub_runs() {
    new_project
    install_new x "Does x" --project "$PROJ"
    tr_run remove x -m "replaced by y" --project "$PROJ"
    local out err root
    root=$(t_canonical "$PROJ")
    out=$("$PDIR/bin/x" some args </dev/null 2>"$T_ROOT/stub-err")
    local rc=$?
    assert_eq "stub exits 127" 127 "$rc"
    err=$(cat "$T_ROOT/stub-err")
    assert_eq "stdout empty" "" "$out"
    assert_contains "names the tool" "x" "$err"
    assert_contains "message" "replaced by y" "$err"
    assert_contains "date" "$(today)" "$err"
    assert_contains "restore line" "toolsmith-repo restore x --project '$root'" "$err"
    assert_contains "agent hint" "toolsmith agent" "$err"
}

test_message_is_literal() {
    new_repo
    install_new x "Does x"
    local msg
    msg='$(touch '"$T_HOME"'/pwned) `id` "q" '"'q'"' %s \n -x -- y'
    tr_run remove x -m "$msg"
    assert_rc "remove exits 0" 0
    "$REPO/bin/x" 2>"$T_ROOT/stub-err" </dev/null
    assert_contains "stub prints the message verbatim" "$msg" "$(cat "$T_ROOT/stub-err")"
    assert_eq "nothing was executed" no "$(exists "$T_HOME/pwned")"
    assert_contains "catalog line holds the message whole" "- $REPO/bin/x -- removed $(today): $msg" "$(cat "$REPO/CATALOG.md")"
    tr_run remove x -m "$msg"
    assert_rc "re-run with the same awkward message exits 0" 0
    assert_contains "re-run says nothing changed" "nothing changed" "$OUT"
}

test_refusals() {
    new_repo
    install_new x "Does x"
    write_tool "$REPO/bin/u" "Uncommitted"
    printf '#!/bin/sh\necho no header\n' >"$REPO/bin/h"
    chmod +x "$REPO/bin/h"
    t_git -C "$REPO" add bin/h
    t_git -C "$REPO" commit -q -m "add h"
    local before
    before=$(repo_state)

    tr_run remove x
    assert_rc "no -m exits 1" 1
    tr_run remove x -m
    assert_rc "-m without a value exits 1" 1
    tr_run remove x -m ""
    assert_rc "empty message exits 1" 1
    tr_run remove x -m "line one
line two"
    assert_rc "multi-line message exits 1" 1
    tr_run remove x -m "   "
    assert_rc "blank message exits 1" 1
    tr_run remove nope -m "gone"
    assert_rc "unknown tool exits 1" 1
    assert_contains "stderr says no tool" "no tool named nope" "$ERR"
    tr_run remove u -m "gone"
    assert_rc "uncommitted tool exits 2" 2
    tr_run remove h -m "gone"
    assert_rc "committed tool without a header exits 7" 7
    assert_eq "nothing changed" "$before" "$(repo_state)"

    mkdir "$REPO/.git/rebase-merge"
    tr_run remove x -m "gone"
    assert_rc "mid-rebase exits 5" 5
    assert_eq "still nothing changed" "$before" "$(repo_state)"
    rmdir "$REPO/.git/rebase-merge"
}

test_rerun_same_message() {
    new_repo
    install_new x "Does x"
    tr_run remove x -m "replaced by y"
    local first_keys count
    first_keys=$(printf '%s\n' "$OUT" | sed 's/=.*//' | tr '\n' ' ')
    count=$(t_git -C "$REPO" rev-list --count HEAD)
    tr_run remove x -m "replaced by y"
    assert_rc "re-run exits 0" 0
    assert_contains "note says nothing changed" "note=nothing changed" "$OUT"
    assert_eq "same keys plus the note" "note $first_keys" "$(printf '%s\n' "$OUT" | sed 's/=.*//' | tr '\n' ' ')"
    assert_eq "no new commit" "$count" "$(t_git -C "$REPO" rev-list --count HEAD)"
    assert_eq "commit= is HEAD" "$(head_rev)" "$(kv commit)"
}

test_rerun_different_message() {
    new_repo
    install_new x "Does x"
    tr_run remove x -m "replaced by y"
    local before
    before=$(repo_state)
    tr_run remove x -m "something else"
    assert_rc "different message exits 9" 9
    assert_contains "stderr points to restore" "restore" "$ERR"
    assert_eq "nothing changed" "$before" "$(repo_state)"
}

test_crash_recovery() {
    new_repo
    install_new x "Does x"
    local before
    before=$(head_rev)
    stub_text x "replaced by y" '' >"$REPO/bin/x"
    printf '%s\n' 'exit 127' >>"$REPO/bin/x"
    hold_lock "$(dead_pid)"
    tr_run remove x -m "replaced by y"
    assert_rc "remove takes over the stale lock and exits 0" 0
    assert_eq "one commit" 1 "$(t_git -C "$REPO" rev-list --count "$before..HEAD")"
    assert_eq "work tree clean" "" "$(status_of "$REPO")"
    assert_eq "lock released" no "$(exists "$REPO/.git/toolsmith.lock")"
    assert_contains "catalog lists it as removed" "## Removed" "$(cat "$REPO/CATALOG.md")"
}

test_adopts_other_uncommitted() {
    new_repo
    install_new x "Does x"
    write_tool "$REPO/bin/z" "Stray"
    tr_run remove x -m "gone"
    assert_rc "remove exits 0" 0
    assert_eq "adopted= names the stray file" "$REPO/bin/z" "$(kv adopted)"
    assert_eq "work tree clean" "" "$(status_of "$REPO")"
}

test_failed_commit_rolls_back() {
    new_repo
    install_new x "Does x"
    local before
    before=$(repo_state)
    fail_commits
    tr_run remove x -m "gone"
    expect_rolled_back "remove" "$before"
    assert_contains "tool has its real content" "toolsmith-v1: Does x" "$(cat "$REPO/bin/x")"
}

test_move_refuses_stub() {
    new_project
    install_new x "Does x"
    tr_run remove x -m "gone"
    local before
    before=$(repo_state)
    tr_run move x --project "$PROJ" --to project
    assert_rc "move of a stub exits 1" 1
    assert_contains "stderr says it was removed" "removed" "$ERR"
    assert_contains "stderr says to restore first" "restore" "$ERR"
    assert_eq "nothing changed" "$before" "$(repo_state)"
}

test_refuses_newline_in_project_path() {
    new_repo
    install_new x "Does x"
    local proj="$T_HOME/src/bad"$'\n'"touch pwned" before
    mkdir -p "$proj"
    t_git -C "$proj" init -q
    before=$(repo_state)
    tr_run remove x -m "gone" --project "$proj"
    assert_rc "newline in project path exits 1" 1
    assert_contains "stderr names the newline" "newline" "$ERR"
    assert_eq "nothing changed" "$before" "$(repo_state)"
}

# Restore hints in the exit 9 and move refusals match the stub's own, so
# following one restores in the right scope.
test_restore_hints_name_the_scope() {
    new_project
    install_new x "Does x" --project "$PROJ"
    install_new g "Does g"
    local root
    root=$(t_canonical "$PROJ")
    tr_run remove x -m "gone" --project "$PROJ"
    tr_run remove x -m "other" --project "$PROJ"
    assert_rc "project re-run with another message exits 9" 9
    assert_contains "exit 9 hint carries --project and the quoted root" "toolsmith-repo restore x --project '$root'" "$ERR"
    tr_run move x --project "$PROJ" --to global
    assert_rc "move of a project stub exits 1" 1
    assert_contains "move hint carries --project and the quoted root" "toolsmith-repo restore x --project '$root'" "$ERR"

    tr_run remove g -m "gone"
    tr_run remove g -m "other"
    assert_rc "global re-run with another message exits 9" 9
    assert_contains "global exit 9 hint is plain" "toolsmith-repo restore g," "$ERR"
    case $ERR in *--project*) t_fail "global exit 9 hint has no --project" "$ERR" ;; *) t_pass "global exit 9 hint has no --project" ;; esac
    tr_run move g --project "$PROJ" --to project
    assert_rc "move of a global stub exits 1" 1
    assert_contains "global move hint is plain" "toolsmith-repo restore g," "$ERR"
    case $ERR in *--project*) t_fail "global move hint has no --project" "$ERR" ;; *) t_pass "global move hint has no --project" ;; esac
}

test_usage() {
    new_repo
    tr_run --help
    assert_contains "--help lists remove" "toolsmith-repo remove" "$OUT"
    assert_contains "--help documents removed=" "removed=<abs path of the stub>" "$OUT"
}

run_tests

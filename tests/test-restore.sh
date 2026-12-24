#!/usr/bin/env bash
# toolsmith-repo restore: bringing a removed tool back from history, refusals,
# re-runs after a crash, and rollback.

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

# round_trip <dir> [args]: install x, remove it, restore it, and check it all
# came back. <dir> is the scope's directory.
round_trip() {
    local dir=$1 content real_commit before
    shift
    install_new x "Does x" "$@"
    content=$(cat "$dir/bin/x")
    real_commit=$(head_rev)
    tr_run remove x -m "gone" "$@"
    before=$(head_rev)
    tr_run restore x "$@"
    assert_rc "restore exits 0" 0
    assert_eq "stderr is empty" "" "$ERR"
    assert_eq "bytes identical" "$content" "$(cat "$dir/bin/x")"
    assert_eq "tool is executable" yes "$( [ -x "$dir/bin/x" ] && echo yes || echo no )"
    assert_eq "catalogue lists x live" "$CATALOG_HEADER
- $dir/bin/x -- Does x" "$(cat "$dir/CATALOG.md")"
    assert_eq "exactly one new commit" 1 "$(t_git -C "$REPO" rev-list --count "$before..HEAD")"
    assert_eq "commit message" "Restore x" "$(t_git -C "$REPO" log -1 --format=%s)"
    assert_eq "restored_from= is the commit with the real tool" "$real_commit" "$(kv restored_from)"
    assert_eq "catalog= is the live line" "- $dir/bin/x -- Does x" "$(kv catalog)"
    assert_eq "commit= is HEAD" "$(head_rev)" "$(kv commit)"
    assert_eq "work tree clean" "" "$(status_of "$REPO")"
    assert_eq "lock released" no "$(exists "$REPO/.git/toolsmith.lock")"
}

test_round_trip() {
    new_repo
    round_trip "$REPO"
}

test_round_trip_project() {
    new_project
    round_trip "$PDIR" --project "$PROJ"
}

test_newest_version() {
    new_repo
    install_new x "Does x v1"
    tr_run remove x -m "gone"
    stage x
    write_tool "$STAGED" "Does x v2"
    tr_run install "$STAGED" x --base "$BASE" -m "v2"
    assert_rc "install over the stub exits 0" 0
    tr_run remove x -m "gone again"
    assert_rc "second remove exits 0" 0
    tr_run restore x
    assert_rc "restore exits 0" 0
    assert_contains "newest version came back" "toolsmith-v1: Does x v2" "$(cat "$REPO/bin/x")"
}

test_refusals() {
    new_repo
    install_new x "Does x"
    install_new y "Does y"
    tr_run remove y -m "gone"
    printf '#!/bin/sh\n# toolsmith-removed: 2026-01-01 -- hand made\n# toolsmith-restore: none\nexit 127\n' >"$REPO/bin/h"
    chmod +x "$REPO/bin/h"
    t_git -C "$REPO" add bin/h
    t_git -C "$REPO" commit -q -m "hand-made stub"

    tr_run restore nope
    assert_rc "unknown tool exits 1" 1
    assert_contains "stderr names it" "nope" "$ERR"

    printf '\n# local edit\n' >>"$REPO/bin/x"
    local before
    before=$(repo_state)
    tr_run restore x
    assert_rc "edited live tool exits 1" 1
    assert_contains "stderr says not removed" "not removed" "$ERR"
    assert_eq "nothing changed" "$before" "$(repo_state)"

    tr_run restore h
    assert_rc "no real version exits 2" 2
    assert_contains "stderr says so" "real version" "$ERR"
    assert_eq "still nothing changed" "$before" "$(repo_state)"

    mkdir "$REPO/.git/rebase-merge"
    tr_run restore y
    assert_rc "mid-rebase exits 5" 5
    assert_eq "unchanged after rebase refusal" "$before" "$(repo_state)"
    rmdir "$REPO/.git/rebase-merge"
}

test_restore_live_tool_is_noop() {
    new_repo
    install_new x "Does x"
    local before
    before=$(head_rev)
    tr_run restore x
    assert_rc "exits 0" 0
    assert_contains "says nothing changed" "nothing changed" "$OUT"
    assert_eq "no commit" "$before" "$(head_rev)"
}

test_rerun_after_commit() {
    new_repo
    install_new x "Does x"
    tr_run remove x -m "gone"
    tr_run restore x
    local first_keys count
    first_keys=$(printf '%s\n' "$OUT" | sed 's/=.*//' | tr '\n' ' ')
    count=$(t_git -C "$REPO" rev-list --count HEAD)
    tr_run restore x
    assert_rc "re-run exits 0" 0
    assert_contains "note says nothing changed" "note=nothing changed" "$OUT"
    assert_eq "same keys plus the note" "note $first_keys" "$(printf '%s\n' "$OUT" | sed 's/=.*//' | tr '\n' ' ')"
    assert_eq "no new commit" "$count" "$(t_git -C "$REPO" rev-list --count HEAD)"
}

test_crash_recovery() {
    new_repo
    install_new x "Does x"
    cp "$REPO/bin/x" "$T_ROOT/real-x"
    tr_run remove x -m "gone"
    local before
    before=$(head_rev)
    cp "$T_ROOT/real-x" "$REPO/bin/x"
    chmod +x "$REPO/bin/x"
    hold_lock "$(dead_pid)"
    tr_run restore x
    assert_rc "restore takes over the stale lock and exits 0" 0
    assert_eq "one commit" 1 "$(t_git -C "$REPO" rev-list --count "$before..HEAD")"
    assert_eq "work tree clean" "" "$(status_of "$REPO")"
    assert_eq "lock released" no "$(exists "$REPO/.git/toolsmith.lock")"
}

test_failed_commit_rolls_back() {
    new_repo
    install_new x "Does x"
    tr_run remove x -m "gone"
    local before
    before=$(repo_state)
    fail_commits
    tr_run restore x
    expect_rolled_back "restore" "$before"
    assert_contains "tool is still the stub" "toolsmith-removed:" "$(cat "$REPO/bin/x")"
}

test_usage() {
    new_repo
    tr_run --help
    assert_contains "--help lists restore" "toolsmith-repo restore" "$OUT"
    assert_contains "--help documents restored_from=" "restored_from=" "$OUT"
}

run_tests

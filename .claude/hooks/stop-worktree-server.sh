#!/usr/bin/env bash
# SessionEnd hook: stop this worktree's background dev server (./dev up -d) when a Claude session
# in a .claude/worktrees/ checkout ends.
#
# Agent worktrees each start their own Phoenix server, and nothing ever
# stopped them, so they piled up until the machine swapped itself into the
# ground. The main checkout is left
# alone: a session ending there says nothing about whether you are done with it.
#
# Claude Code gives SessionEnd hooks only a short timeout, so `./dev down` is
# detached with setsid rather than awaited. Anything this misses (crashed
# sessions, deleted worktrees) can be swept with `./dev killall`.
set -u

input="$(cat)"
cwd="$(jq -r '.cwd // empty' <<< "$input")"
reason="$(jq -r '.reason // empty' <<< "$input")"

# /clear ends the session but the work carries on in the same worktree.
[ "$reason" = "clear" ] && exit 0
[ -n "$cwd" ] && [ -d "$cwd" ] || exit 0

root="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)" || exit 0
case "$root" in
    */.claude/worktrees/*) ;;
    *) exit 0 ;;
esac
[ -f "$root/.dev-state/phoenix.pid" ] || exit 0

cd "$root" && setsid -f ./dev down >/dev/null 2>&1 < /dev/null
exit 0

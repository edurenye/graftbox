#!/usr/bin/env bash
# Fast tests with a fake docker: no daemon needed.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
SCRATCH="$(cd "$SCRATCH" && pwd -P)"

export GRAFTBOX_STATE="$SCRATCH/state" GRAFTBOX_ROOTS="$SCRATCH/ws:$SCRATCH/home"
export GRAFTBOX_WORKTREES="$SCRATCH/home/worktrees"
export GRAFTBOX_DOCKER="$SCRATCH/docker" GRAFTBOX_BIN="$SCRATCH/routed" CALLS="$SCRATCH/calls"
unset DOCKER_HOST DOCKER_CONTEXT GRAFTBOX_ENABLED
# shellcheck disable=SC2016 # expands when the fake runs
printf '#!/bin/sh\necho "$*" >>"$CALLS"\n' >"$GRAFTBOX_DOCKER"
printf '#!/bin/sh\necho routed\n' >"$GRAFTBOX_BIN"
chmod +x "$GRAFTBOX_DOCKER" "$GRAFTBOX_BIN"
mkdir -p "$SCRATCH/ws" "$GRAFTBOX_WORKTREES"

failures=0
is() {
  if [ "$2" = "$3" ]; then printf '  PASS %s\n' "$1"
  else printf '  FAIL %s: expected "%s", got "%s"\n' "$1" "$3" "$2"; failures=1; fi
}
box() { (cd "$1" && shift && "$ROOT/bin/graftbox" "$@" 2>/dev/null) || echo "exit $?"; }
new_repo() { git init -q "$1"; git -C "$1" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init; }

# Which checkout a folder belongs to.
new_repo "$SCRATCH/ws/app"
mkdir -p "$SCRATCH/ws/app/src" "$SCRATCH/ws/plain" "$GRAFTBOX_WORKTREES/shop/thread-1/api/src"
new_repo "$SCRATCH/ws/lib-origin"
git -C "$SCRATCH/ws/app" -c protocol.file.allow=always submodule --quiet add "$SCRATCH/ws/lib-origin" lib
new_repo "$SCRATCH/outside"
is 'a subfolder belongs to its repository' "$(box "$SCRATCH/ws/app/src" root)" "$SCRATCH/ws/app"
is 'a submodule belongs to its superproject' "$(box "$SCRATCH/ws/app/lib" root)" "$SCRATCH/ws/app"
is 'a multi-repo thread is one checkout' "$(box "$GRAFTBOX_WORKTREES/shop/thread-1/api/src" root)" "$GRAFTBOX_WORKTREES/shop/thread-1"
is 'a plain folder has no checkout' "$(box "$SCRATCH/ws/plain" root)" 'exit 2'
is 'a repository outside the shared paths is left alone' "$(box "$SCRATCH/outside" exec -- echo direct)" direct

# Port blocks are stable and do not overlap.
main_ports="$(box "$SCRATCH/ws/app" ports)"
is 'the first checkout gets the first block' "$main_ports" 20000
is 'and keeps it' "$(box "$SCRATCH/ws/app/src" ports)" 20000
is 'another gets the next one' "$(box "$GRAFTBOX_WORKTREES/shop/thread-1" ports)" 20010
rm -rf "${GRAFTBOX_STATE:?}"

# Which commands the shim routes.
shim() { : >"$CALLS"; out="$("$ROOT/shim/docker" "$@")"; [ "$out" = routed ] && echo routed || echo direct; }
for args in ps 'compose up' 'run -p 1:1 x' '--debug ps' '--config /c build .' 'info'; do
  # shellcheck disable=SC2086
  is "docker $args is routed" "$(shim $args)" routed
done
for args in '' --version 'version' 'help run' 'compose version' 'login' '-H unix:///x ps' '--context other ps'; do
  # shellcheck disable=SC2086
  is "docker $args is not routed" "$(shim $args)" direct
done
is 'DOCKER_HOST wins' "$(DOCKER_HOST=unix:///x shim ps)" direct

# Garbage collection only trusts a shared root that is visibly there.
record() { mkdir -p "$GRAFTBOX_STATE/$1"; printf '%s\n' "$2" >"$GRAFTBOX_STATE/$1/path"; }
kept() { [ -d "$GRAFTBOX_STATE/$1" ] && echo kept || echo removed; }
record alive "$SCRATCH/ws/app"
record gone "$SCRATCH/ws/deleted"
record unmounted "$SCRATCH/home-missing/repo"
export GRAFTBOX_ROOTS="$GRAFTBOX_ROOTS:$SCRATCH/home-missing"
GRAFTBOX_GC_MINUTES=60 box "$SCRATCH" gc
is 'a deleted checkout gets a grace period' "$(kept gone)" kept
touch -d '2 hours ago' "$GRAFTBOX_STATE/gone/missing"
GRAFTBOX_GC_MINUTES=60 box "$SCRATCH" gc
is 'and is removed after it' "$(kept gone)" removed
is 'an existing checkout is kept' "$(kept alive)" kept
GRAFTBOX_GC_MINUTES=0 box "$SCRATCH" gc
is 'a missing shared root removes nothing' "$(kept unmounted)" kept

exit "$failures"

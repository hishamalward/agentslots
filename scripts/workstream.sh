#!/usr/bin/env bash
# slots: one git worktree per stream of work, as a sibling of the repository.
#   slots new <slug> [--type feat] [--base main] [--service NAME ...] [--prepare]
#   slots ls
#   slots done <slug> [--force]     (a PR merged with the same head needs no --force; needs gh)
#   workstream.sh selftest
# The path is computed from the repository root, never from the shell's cwd, so a tree can
# never be nested. Request runtime resources with --service or --prepare. If scripts/slots
# is missing, new exits before creating a worktree when resources were requested.
set -euo pipefail
SELF=$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")

die() { echo "slots: $*" >&2; exit 1; }

primary() {  # root of the main checkout, from inside any worktree of the repo
  local common; common=$(git rev-parse --git-common-dir 2>/dev/null) || die "not inside a git repository"
  (cd "$common/.." && pwd -P)
}

prefix() {  # sibling folder prefix: AGENT_WORKTREE_PREFIX from .agent-slots.conf, else "<repo>-"
  local p="$1" v
  v=$(sed -n 's/^AGENT_WORKTREE_PREFIX=//p' "$p/.agent-slots.conf" 2>/dev/null | head -1 | tr -d "\"'")
  echo "${v:-$(basename "$p")-}"
}

default_base() {
  local p="$1" h
  h=$(git -C "$p" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null) && { echo "${h#origin/}"; return; }
  git -C "$p" show-ref --verify --quiet refs/heads/main && echo main || git -C "$p" symbolic-ref --short HEAD
}

slot_of() {  # slot number recorded by AgentSlots for a worktree, or "-"
  local marker; marker=$(git -C "$1" rev-parse --git-path agent-runtime.json 2>/dev/null) || { echo -; return; }
  [ -f "$marker" ] && sed -n 's/.*"slot": *\([0-9]*\).*/\1/p' "$marker" | head -1 | grep . || echo -
}

cmd_new() {
  local slug="${1:-}"; shift || true
  [ -n "$slug" ] || die "usage: slots new <slug> [--type feat] [--base main] [--service NAME ...] [--prepare]"
  [[ "$slug" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "slug must be kebab-case: $slug"
  local type=feat base="" services=() prepare=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --type) type="$2"; shift 2;;
      --base) base="$2"; shift 2;;
      --service) services+=("$2"); shift 2;;
      --prepare) prepare=1; shift;;
      *) die "unknown option: $1";;
    esac
  done
  local p; p=$(primary)
  if [ ${#services[@]} -gt 0 ] || [ -n "$prepare" ]; then
    [ -x "$p/scripts/slots" ] || die "install AgentSlots in $p before requesting services"
  fi
  [ -n "$base" ] || base=$(default_base "$p")
  local path branch; path="$(dirname "$p")/$(prefix "$p")$slug"; branch="$type/$slug"
  [ ! -e "$path" ] || die "already exists: $path"
  if git -C "$p" show-ref --verify --quiet "refs/heads/$branch"; then
    git -C "$p" worktree add "$path" "$branch"
  else
    git -C "$p" worktree add -b "$branch" "$path" "$base"
  fi
  echo "✓ worktree $path on $branch (from $base)"
  if [ ${#services[@]} -gt 0 ] || [ -n "$prepare" ]; then
    local args=(attach --worktree "$path"); [ -n "$prepare" ] && args+=(--prepare)
    # Bash 3.2 treats an empty array as unset under nounset.
    local s; for s in ${services[@]+"${services[@]}"}; do args+=(--service "$s"); done
    (cd "$p" && scripts/slots "${args[@]}") || {
      printf 'Tree kept. Retry from %s: scripts/slots' "$p" >&2
      printf ' %q' "${args[@]}" >&2
      echo >&2
      exit 1
    }
  else
    echo "  bare tree: no slot attached (add --service web|db|queue|mobile or --prepare when needed)"
  fi
  echo "  next: cd $path"
}

cmd_ls() {
  local p; p=$(primary)
  local w="" b field
  git -C "$p" worktree list --porcelain -z |
  while IFS= read -r -d '' field; do
    case "$field" in
      worktree\ *) w=${field#worktree }; b="(detached)" ;;
      branch\ *) b=${field#branch refs/heads/} ;;
      "") printf '%-48s %-32s slot %s\n' "$w" "$b" "$(slot_of "$w")" ;;
    esac
  done
}

pr_merged() {  # true when the host reports a merged PR of this branch with exactly this head commit
  local path="$1" branch="$2"
  [ -n "$branch" ] && command -v gh >/dev/null 2>&1 || return 1
  (cd "$path" && gh pr list --head "$branch" --state merged --json headRefOid --jq '.[].headRefOid' 2>/dev/null) \
    | grep -x "$(git -C "$path" rev-parse HEAD)" >/dev/null
}

cmd_done() {
  local slug="${1:-}"; shift || true
  [ -n "$slug" ] || die "usage: slots done <slug> [--force]"
  [[ "$slug" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "invalid slug"
  [ $# -eq 0 ] || { [ $# -eq 1 ] && [ "$1" = "--force" ]; } || die "usage: slots done <slug> [--force]"
  local force=""; [ "${1:-}" = "--force" ] && force=1
  local p; p=$(primary)
  local path; path="$(dirname "$p")/$(prefix "$p")$slug"
  [ -d "$path" ] || die "no worktree at $path"
  [ "$(cd "$path" && pwd -P)" != "$p" ] || die "refusing to remove the primary checkout"
  local branch; branch=$(git -C "$path" symbolic-ref --quiet --short HEAD || echo "")
  local base; base=$(default_base "$p")
  local dirty; dirty=$(git -C "$path" status --porcelain | wc -l | tr -d ' ')
  local ahead; ahead=$(git -C "$path" rev-list --count "$base..HEAD")
  local base_tree head_tree
  base_tree=$(git -C "$path" rev-parse "$base^{tree}"); head_tree=$(git -C "$path" rev-parse 'HEAD^{tree}')
  # A squash merge that the base has moved past matches neither commits nor content: ask the host.
  local merged=""
  if [ -z "$force" ] && [ "$dirty" -eq 0 ] && [ "$ahead" -gt 0 ] && [ "$base_tree" != "$head_tree" ] && pr_merged "$path" "$branch"; then
    merged=1; echo "  PR of $branch is merged with this head"
  fi
  if [ -z "$force" ] && [ -z "$merged" ] && { [ "$dirty" -gt 0 ] || { [ "$ahead" -gt 0 ] && [ "$base_tree" != "$head_tree" ]; }; }; then
    die "refusing: $branch has $ahead commit(s) not on $base and $dirty modified file(s). Merge the PR first, or: slots done $slug --force"
  fi
  if [ "$(slot_of "$path")" != "-" ]; then
    (cd "$p" && scripts/slots release --worktree "$path")
  fi
  local head; head=$(git -C "$path" rev-parse HEAD)
  git -C "$p" worktree remove ${force:+--force} "$path"
  local delete=-d
  # Squash merges have different commit IDs; content was checked before removing the tree.
  if [ -n "$force" ] || [ "$ahead" -gt 0 ]; then delete=-D; fi
  if [ -n "$branch" ]; then git -C "$p" branch "$delete" "$branch"; fi
  # Without --force every path above proved the work is on the base. The remote branch goes too,
  # but only when it has exactly this head: a remote with more commits is someone's unmerged work.
  if [ -z "$force" ] && [ -n "$branch" ] && \
     [ "$(git -C "$p" ls-remote --heads origin "$branch" 2>/dev/null | cut -f1)" = "$head" ]; then
    git -C "$p" push -q origin --delete "$branch" && echo "  removed origin/$branch"
  fi
  echo "✓ removed $path${branch:+ and branch $branch}"
}

cmd_selftest() {  # end-to-end check in a throwaway repository
  tmp=$(mktemp -d); tmp=$(cd "$tmp" && pwd -P); trap 'rm -rf "$tmp"' EXIT
  git -C "$tmp" init -q -b main demo && cd "$tmp/demo" && echo a > a && git add a && git -c user.name=t -c user.email=t@t commit -qm init
  "$BASH" "$SELF" new metro-port --type fix >/dev/null
  [ -d "$tmp/demo-metro-port" ] || die "selftest: tree not created as a sibling"
  [ "$(git -C "$tmp/demo-metro-port" symbolic-ref --short HEAD)" = fix/metro-port ] || die "selftest: wrong branch"
  mkdir -p "$tmp/demo/sub" && (cd "$tmp/demo/sub" && "$BASH" "$SELF" new nested-check >/dev/null)
  [ -d "$tmp/demo-nested-check" ] || die "selftest: path depends on cwd"
  "$BASH" "$SELF" ls | grep "demo-metro-port.*fix/metro-port.*slot -" >/dev/null || die "selftest: ls output"
  echo b > "$tmp/demo-metro-port/b"
  ! "$BASH" "$SELF" "done" metro-port >/dev/null 2>&1 || die "selftest: done did not refuse a dirty tree"
  "$BASH" "$SELF" "done" metro-port --force >/dev/null && "$BASH" "$SELF" "done" nested-check >/dev/null
  [ ! -d "$tmp/demo-metro-port" ] && ! git show-ref --verify --quiet refs/heads/fix/metro-port || die "selftest: cleanup"

  mkdir scripts
  cat > scripts/slots <<'SLOT'
#!/usr/bin/env bash
printf '%s\n' "$@" > slot-args
SLOT
  chmod +x scripts/slots
  "$BASH" "$SELF" new prepare-only --prepare >/dev/null
  printf '%s\n' attach --worktree "$tmp/demo-prepare-only" --prepare > expected-args
  cmp expected-args slot-args || die "selftest: prepare arguments"
  "$BASH" "$SELF" "done" prepare-only >/dev/null
  "$BASH" "$SELF" new services --service web --service db --prepare >/dev/null
  printf '%s\n' attach --worktree "$tmp/demo-services" --prepare --service web --service db > expected-args
  cmp expected-args slot-args || die "selftest: service arguments"
  "$BASH" "$SELF" "done" services >/dev/null

  "$BASH" "$SELF" new squash >/dev/null
  echo b > "$tmp/demo-squash/a"
  git -C "$tmp/demo-squash" add a
  git -C "$tmp/demo-squash" -c user.name=t -c user.email=t@t commit -qm first
  echo c > "$tmp/demo-squash/a"
  git -C "$tmp/demo-squash" add a
  git -C "$tmp/demo-squash" -c user.name=t -c user.email=t@t commit -qm second
  ! "$BASH" "$SELF" "done" squash >/dev/null 2>&1 || die "selftest: done removed unmerged work"
  git -C "$tmp/demo-squash" checkout --detach -q
  ! "$BASH" "$SELF" "done" squash >/dev/null 2>&1 || die "selftest: done removed detached unmerged work"
  git -C "$tmp/demo-squash" checkout -q feat/squash
  git merge --squash feat/squash >/dev/null
  git -c user.name=t -c user.email=t@t commit -qm squash
  echo dirty > "$tmp/demo-squash/untracked"
  ! "$BASH" "$SELF" "done" squash >/dev/null 2>&1 || die "selftest: done removed dirty squash tree"
  rm "$tmp/demo-squash/untracked"
  "$BASH" "$SELF" "done" squash >/dev/null
  [ ! -d "$tmp/demo-squash" ] && ! git show-ref --verify --quiet refs/heads/feat/squash || die "selftest: squash cleanup"

  # a merged PR whose base moved on: neither commits nor content match, the host's answer decides
  "$BASH" "$SELF" new hosted >/dev/null
  echo e > "$tmp/demo-hosted/h"
  git -C "$tmp/demo-hosted" add h
  git -C "$tmp/demo-hosted" -c user.name=t -c user.email=t@t commit -qm hosted
  mkdir "$tmp/bin"; printf '#!/bin/sh\ncat "%s/gh-out"\n' "$tmp" > "$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
  echo 0000 > "$tmp/gh-out"
  ! PATH="$tmp/bin:$PATH" "$BASH" "$SELF" "done" hosted >/dev/null 2>&1 || die "selftest: done trusted a PR with a different head"
  git -C "$tmp/demo-hosted" rev-parse HEAD > "$tmp/gh-out"
  PATH="$tmp/bin:$PATH" "$BASH" "$SELF" "done" hosted >/dev/null
  [ ! -d "$tmp/demo-hosted" ] && ! git show-ref --verify --quiet refs/heads/feat/hosted || die "selftest: merged PR cleanup"

  # the remote branch is removed with the stream, unless it has commits that this tree does not
  git init -q --bare "$tmp/origin.git"; git remote add origin "$tmp/origin.git"
  for s in remote-same remote-ahead; do
    "$BASH" "$SELF" new "$s" >/dev/null
    echo "$s" > "$tmp/demo-$s/r"; git -C "$tmp/demo-$s" add r
    git -C "$tmp/demo-$s" -c user.name=t -c user.email=t@t commit -qm "$s"
    git -C "$tmp/demo-$s" push -q origin "feat/$s"
    git merge -q --ff-only "feat/$s"
  done
  git -C "$tmp/demo-remote-ahead" -c user.name=t -c user.email=t@t commit -q --allow-empty -m later
  git -C "$tmp/demo-remote-ahead" push -q origin feat/remote-ahead
  git -C "$tmp/demo-remote-ahead" reset -q --hard HEAD~1
  "$BASH" "$SELF" "done" remote-same >/dev/null && "$BASH" "$SELF" "done" remote-ahead >/dev/null
  ! git ls-remote --exit-code --heads origin feat/remote-same >/dev/null || die "selftest: merged remote branch was kept"
  git ls-remote --exit-code --heads origin feat/remote-ahead >/dev/null || die "selftest: a remote branch with more commits was removed"
  git remote remove origin

  "$BASH" "$SELF" new merged >/dev/null
  echo d > "$tmp/demo-merged/a"
  git -C "$tmp/demo-merged" add a
  git -C "$tmp/demo-merged" -c user.name=t -c user.email=t@t commit -qm merged
  git merge --ff-only feat/merged >/dev/null
  echo e > a
  git add a && git -c user.name=t -c user.email=t@t commit -qm later
  "$BASH" "$SELF" "done" merged >/dev/null
  echo "workstream.sh selftest: PASS"
}

case "${1:-}" in
  new) shift; cmd_new "$@";;
  ls) cmd_ls;;
  done) shift; cmd_done "$@";;
  selftest) cmd_selftest;;
  *) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 1;;
esac

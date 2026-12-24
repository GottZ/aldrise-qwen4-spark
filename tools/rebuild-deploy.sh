#!/bin/bash
# Rebuild the `deploy` branch: upstream main + the PRs in tools/deploy-merges.txt, each as a
# --no-ff merge commit at its pinned SHA, then our own patches (tools/patches/*.patch, one commit
# each, in name order), then the deploy files (DEPLOY.md, tools/) on top.
#
#   tools/rebuild-deploy.sh [--base <ref>] [--files-from <ref>] [--branch <name>]
#
# --base        what to build on (default: upstream/main after a fetch)
# --files-from  where DEPLOY.md and tools/ come from (default: origin/deploy, else HEAD)
# --branch      the branch to (re)create locally (default: deploy-rebuild); it never pushes.
#
# Needs remotes `upstream` (Aldrise/aldrise-qwen4-spark) and `origin` (the fork). PR heads are
# fetched from upstream refs/pull/<n>/head. A pinned SHA that is no longer the PR's head is
# reported (the PR moved on) but still merged at the pinned SHA. A conflict stops the script
# with the merge left open, so it can be resolved by hand or the list changed. The same holds for
# a patch that no longer applies: upstream changed that code, so read it before dropping the patch.
set -euo pipefail
base=""; files_from=""; branch="deploy-rebuild"
while [ $# -gt 0 ]; do
  case "$1" in
    --base) base="$2"; shift 2 ;;
    --files-from) files_from="$2"; shift 2 ;;
    --branch) branch="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 64 ;;
  esac
done
top=$(git rev-parse --show-toplevel); cd "$top"
[ -z "$(git status --porcelain --untracked-files=no)" ] || { echo "working tree not clean" >&2; exit 65; }
git fetch -q upstream main
git fetch -q origin
if [ -z "$files_from" ]; then
  if git rev-parse -q --verify origin/deploy >/dev/null; then files_from=origin/deploy; else files_from=HEAD; fi
fi
list=$(git show "$files_from:tools/deploy-merges.txt")
[ -n "$base" ] || base=upstream/main
base_sha=$(git rev-parse "$base^{commit}")
echo "base $base = $base_sha; deploy files from $files_from"
refspecs=()
while read -r n sha name; do
  case "$n" in ''|\#*) continue ;; esac
  refspecs+=("refs/pull/$n/head:refs/remotes/pr/$n")
done <<< "$list"
git fetch -q -f upstream "${refspecs[@]}"
git checkout -q -B "$branch" "$base_sha"
while read -r n sha name; do
  case "$n" in ''|\#*) continue ;; esac
  head=$(git rev-parse "refs/remotes/pr/$n")
  git cat-file -e "$sha^{commit}" 2>/dev/null || { echo "#$n: pinned $sha not available" >&2; exit 66; }
  [ "$head" = "$sha" ] || echo "#$n: PR head is now $head, merging the pinned $sha"
  if git merge-base --is-ancestor "$sha" HEAD; then echo "#$n: already contained"; continue; fi
  git merge -q --no-ff -m "Merge PR #$n ($name @ ${sha:0:7}) into deploy" "$sha" \
    || { echo "#$n: conflict; resolve and commit, or change tools/deploy-merges.txt" >&2; exit 67; }
  echo "#$n: merged $sha"
done <<< "$list"
patches=$(git ls-tree -r --name-only "$files_from" -- tools/patches/ | LC_ALL=C sort)
for f in $patches; do
  before=$(git rev-parse HEAD)
  git show "$files_from:$f" | git am -q -3 \
    || { echo "$f: does not apply; resolve and 'git am --continue', or remove the patch" >&2; exit 68; }
  if [ "$(git rev-parse HEAD)" = "$before" ]; then echo "$f: already in the base, remove it"; else echo "$f: applied"; fi
done
git checkout "$files_from" -- DEPLOY.md tools
git commit -q -m "deploy: DEPLOY.md and the rebuild tooling" -- DEPLOY.md tools
echo "built $branch = $(git rev-parse HEAD); compare: git diff $files_from $branch --stat"

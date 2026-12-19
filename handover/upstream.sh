#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
#
# handover/upstream.sh [FROM] [BASE] [BRANCH]
#
# Makes BRANCH (default claude/dumppaths-upstream) the branch of a pull request to anthropics/rattle: one commit on
# BASE (default main, which is anthropics/rattle's main) whose tree is FROM's (default claude/dumppaths) without
# HANDOVER.md and handover/. Its message is FROM's handover/upstream-commit.txt. It fails if anything outside rattle/
# would differ from BASE, and does nothing if BRANCH is already that commit's tree on BASE. It changes no other branch,
# neither the working tree nor the index, and pushes nothing.
set -euo pipefail

from=${1:-claude/dumppaths}
base=${2:-main}
branch=${3:-claude/dumppaths-upstream}
cd "$(git rev-parse --show-toplevel)"

# The tree is made in an index of its own, so the one of the working tree stays as it is.
index="$(git rev-parse --absolute-git-dir)/upstream-index"
rm -f "$index"
trap 'rm -f "$index"' EXIT
GIT_INDEX_FILE=$index git read-tree "$from"
GIT_INDEX_FILE=$index git rm -r --cached --quiet --ignore-unmatch HANDOVER.md handover
tree=$(GIT_INDEX_FILE=$index git write-tree)

outside=$(git diff --name-only "$base" "$tree" -- . ':!rattle')
if [[ -n $outside ]]; then
    echo "error: these differ from $base outside rattle/:" >&2
    echo "$outside" >&2
    exit 1
fi

if git rev-parse --quiet --verify "refs/heads/$branch" > /dev/null &&
    [[ $(git rev-parse "$branch^{tree}") == "$tree" && $(git rev-parse "$branch~1") == $(git rev-parse "$base") ]]; then
    echo "$branch already has the rattle/ of $from on $base"
    exit 0
fi

commit=$(git show "$from:handover/upstream-commit.txt" | git commit-tree "$tree" -p "$base")
git branch --force "$branch" "$commit"
echo "$branch is now $(git log -1 --format='%h %s' "$branch")"
git diff --shortstat "$base" "$branch"

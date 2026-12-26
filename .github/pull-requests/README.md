# Proposals for upstream

The text of a pull request for each commit of `path-coverage` that is meant for [`anthropics/rattle`](https://github.com/anthropics/rattle). None has been opened, as upstream isn't accepting contributions.

| | Proposal | Needs |
|---|---|---|
| 1 | [Dump the paths that a test of every path would have to cover](1-dump.md) | |
| 2 | [Record the paths that an interpreted run takes](2-record.md) | 1 |
| 3 | [Let a program import Linux's system calls by name](3-system-calls.md) | |
| 4 | [Record the paths that a compiled program takes](4-compiled.md) | 2 and 3 |

If upstream opens up:

1. Read its rules for contributions first, and ask in an issue whether the feature is wanted before sending any code.
2. Rebase `path-coverage` on its `main`, and run the tests and proofs under Bazel, which hasn't been done yet. Each proposal has a list of what was and wasn't checked. Bring it up to date. The proofs were checked on the whole series, and those of `mir_paths` also at each commit.
3. Send one commit at a time, from a branch of its own: `git switch -c dump-paths main && git cherry-pick COMMIT`. The first and the third apply to `main` alone.

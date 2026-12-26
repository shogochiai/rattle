# Proposals for Open Rattle

The text of a pull request for each commit of `fork` that is meant for [`openrattleorg/rattle`](https://github.com/openrattleorg/rattle). None has been sent yet.

| | Proposal | Needs |
|---|---|---|
| 1 | [Dump the paths that a test of every path would have to cover](1-dump.md) | |
| 2 | [Record the paths that an interpreted run takes](2-record.md) | 1 |
| 3 | [Let a program with no verdict start other programs](3-system-calls.md) | |
| 4 | [Record the paths that a compiled program takes](4-compiled.md) | 2 and 3 |

Before one is sent:

1. Ask in an issue whether it is wanted.
2. Take its commit alone onto Open Rattle's newest `main`: `git switch -c dump-paths main && git cherry-pick COMMIT`. The first and the third need no other.
3. Do what `CONTRIBUTING.yaml` asks for and these commits don't have yet: a file in `fork-changes/` with a row for each of Anthropic's files that the commit edits, an `Assisted-by:` line in the message, and Open Rattle's copyright line in new files. `.github/scripts/source_language.py` also refuses new files in a shell, awk or Python, and new `.rs` files. So write the tests' scripts in Rattle, or name each in `KEPT` there with the reason why not.
4. Bring its list of checks up to date. Those of 1, 2 and 4 are from Anthropic's `main`, and that of 3 is from `d053cba`. Nothing here has run under Bazel yet.
5. Put the text into `.github/pull_request_template.md`, with its section on soundness, and run `python3 tools/check.py`.

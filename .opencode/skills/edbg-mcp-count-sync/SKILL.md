---
name: edbg-mcp-count-sync
description: Keep the number of tools that android-edbg-mcp states in step with its code, in the docs, the skills and the GitHub description. Use after any change in this repo that adds, removes or renames a tool, or that ships another eDBG build, and before a push, a merge or a release. Read-only until something is stale.
---

# Counts of android-edbg-mcp

1. Run `python3 .opencode/skills/edbg-mcp-count-sync/scripts/check_counts.py` from the repo. The eDBG server must be up (`./restore.sh`) and run the build that this repo ships. It counts the tools in the running eDBG server (`tools/list`; they are part of the binary in `bin/`) and compares every place that states the number, including the GitHub description. `--no-github` leaves the description out. CI cannot run this check, because it needs the phone.
2. Fix each place it names. A new or renamed tool also needs its row or entry in `usage.md`: the script checks numbers, not text.
3. Read the GitHub description too: `gh repo view FlyPhantomFly/android-edbg-mcp --json description`. It should still say what the project does. It shows what is published, so change it when the change reaches the default branch, not before: `gh repo edit FlyPhantomFly/android-edbg-mcp --description "..."`. That is public, so it needs the user's go-ahead, like a push.
4. After a release, read the release notes and the version numbers in the docs once more, then run the script again.

---
name: slots
description: Create, list and finish Git workstreams with AgentSlots, attach local services and merge checked pull requests.
---

Work where launched. Reviews need no tree. For a new stream or code changes on main, use
`scripts/slots new <slug> [--type fix] [--base main]`. Use `slots` if installed on PATH.
The default is a sibling folder on feat/<slug> without services. Commit explicit paths.

- Add --service web for ports, db for database changes, queue for jobs (includes db),
  mobile for Metro. Repeat --service as needed. Add --prepare for dependencies.
- Use `slots ls` for folders and `slots status` for resources. Attach to an existing
  tree with `slots attach --worktree PATH --service web`. Start with `slots start web`.
  Pause keeps the slot. Release keeps the folder.
- Follow project verification rules. Open a PR, then `slots merge NUMBER` waits for
  repository checks and squash-merges the checked commit. --dry-run only previews.
- Fast-forward main, then `slots done <slug>` from main. This releases runtime resources,
  removes the clean merged folder and branch, and deletes the matching origin branch.
  Coordinate concurrent pushes. Inspect changes before --force, which can discard work
  and leaves the remote branch in place.

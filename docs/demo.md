# Two worktrees, one web slot

The [animated walkthrough](demo.gif) shows a disposable macOS repository using the
0.4.0 scripts from `ec71d9e`. The cards visualize the CLI results. Paths and output are abridged.

[Install AgentSlots and the short command](../QUICKSTART.md). In a fresh project with
`AGENT_WORKTREE_PREFIX=demo-`, an ignored environment file and a clean main checkout,
run these commands from the project root.

```sh
slots new docs
slots new frontend --service web
slots ls
slots status
slots release --worktree ../demo-frontend
slots ls
slots done frontend
slots done docs
slots ls
```

The docs worktree used no slot. The frontend reserved slot 1 and port 3100 in this run.
The port depends on project configuration and availability. No server, database, queue
or simulator was started.

Release left both folders intact. Both branches still matched main, so the two
`done` commands removed them and left only the main checkout. For real changes,
merge the PR and fast-forward main before cleanup.

[Static view of both worktrees](demo-poster.svg)

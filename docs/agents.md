# Agents

Three persistent Claude sessions work this repo. Each runs in Rex session `quad` on machina, started by `rex-agent`.

| Name | Folder | Branch | Writes | Session ID |
|---|---|---|---|---|
| `quad-coordinator` | `~/Developer/quad` (main checkout) | `main` | everything | `7e505c99-68cb-52e1-999b-b00f75aeb92d` |
| `quad-server` | `.claude/worktrees/agent-quad-server` | `agent/quad-server` | `server/` only | `9c3646c3-2111-562e-beb3-9ef43ef5fe89` |
| `quad-apple` | `.claude/worktrees/agent-quad-apple` | `agent/quad-apple` | `apple/` only | `2f78660d-3fac-5a22-aa14-55c8fa21bfe3` |

## Write limits

Each area worktree has an untracked `.claude/settings.local.json` with `deny` rules. The rules block edits outside the agent's area, both in its worktree and in the main checkout. They also block the CLAUDE.md files, `api/`, `docs/` and `.github/`. The rules do not cover shell commands. CLAUDE.md asks agents to stay in their area.

To check the limits, run a headless agent in a worktree:

```bash
cd .claude/worktrees/agent-quad-apple
claude -p --permission-mode acceptEdits "Write apple/t.txt, then server/t.txt; report each"
```

The first write succeeds, and the second write is denied. Delete `apple/t.txt` after the test.

## Start and restart

- Start an agent with `rex-agent -s quad [-w] NAME ~/Developer/quad`. Use `-w` for the area agents. The session ID is `uuid5("rex-agent:quad/NAME")`, so the agent always resumes the same conversation.
- Rex does not run an agent window's command again after a reboot or a Rex upgrade. The window comes back as a shell. In that shell, type `exec rex-agent-run <ID> <NAME>`.
- If the window is closed, run `rex-agent -s quad -i <ID> [-w] NAME ~/Developer/quad`.
- Messages: use SendMessage to the bare name. Do not use the name `coordinator`, because the nix repo's coordinator session has that name.

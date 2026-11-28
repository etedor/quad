# Quad

Live streams on a four-picture wall: a server that picks channels and relays them, and Apple clients that play them.

| Area | Contents | Agent |
|---|---|---|
| `server/` | Python daemon, LL-HLS relay, web UI and API; nix package and NixOS module for duke | `quad-server` |
| `apple/` | SwiftUI client (macOS now, tvOS/iOS later), Metal glow, layout engine | `quad-apple` |
| `api/` | the client API contract between server and clients | `quad-coordinator` |
| `docs/` | cross-area docs: agents, handoff, plans | `quad-coordinator` |

Each area has its own CLAUDE.md with build, test and style rules. The Apple app is renamed Quad. The server and duke still say "quadlink"; their rename is planned, not done.

## Agent rules

1. One agent, one area, one worktree. An area agent edits files only in its area and commits on its own branch. Only `quad-coordinator` merges to `main`.
2. The API contract is the handshake. Only `quad-coordinator` edits `api/`. The server implements it, the clients consume it, and each side keeps contract tests.
3. `quad-coordinator` owns the root: `CLAUDE.md` files, `.github/`, `api/`, `docs/`, merges, pushes, and deploy requests.
4. Work that crosses areas is sequenced by `quad-coordinator`: contract first, then server, then clients. No agent edits across areas.

## Deploys

duke builds the server from this repo through the nix flake input (`?dir=server`). Deploys go through the nix repo's `coordinator` session: send it one request per batch, never while a deploy is in flight. duke's nix build runs the full server test suite.

## Commits

```
<area>: <terse description>

<optional details>

Co-Authored-By: Claude <model> <noreply@anthropic.com>
```

`<area>` is `server`, `apple`, `api` or `docs`; the server keeps its finer prefixes (`relay:`, `quad:`, ...).

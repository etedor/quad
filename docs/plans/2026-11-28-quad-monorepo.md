# Move plan: quadlink + quadlink-mac → quad monorepo

Status (2026-11-28): phases 1 and 2 are done.
- Phase 1 did not create a new repo. It renamed `etedor/quadlink` to `etedor/quad` on GitHub, moved the server into `server/` with one `git mv` commit, and merged quadlink-mac, rewritten into `apple/`. All old commit IDs stay valid.
- In phase 3, the nix input is `github:etedor/quad?dir=server`.
- Phase 7 has nothing to archive.

Goal: one repo, `etedor/quad`, at `~/Developer/quad` with `server/`, `apple/` and later `web/`. It is worked by three persistent agents: `quad-coordinator`, `quad-server` and `quad-apple`. The quadlink session hands its work to `quad-coordinator` and retires.

Principle: **move first, rename second.** Phases 1–3 change only where code lives. Nothing is renamed, so every deploy in them is low-risk. The quadlink → quad rename comes after, in its own steps (phases 5–6).

## Phase 1: build the monorepo (this session, local only)

1. Record the source heads: quadlink `main` 21166e1 and quadlink-mac `master` c874d18. Pause other work on both repos.
2. Make scratch clones of both. Rewrite each with `git filter-repo --to-subdirectory-filter` (from nixpkgs), quadlink into `server/` and quadlink-mac into `apple/`. Full history is kept, and `git log --follow` works.
3. `git init ~/Developer/quad`. Merge both histories (`--allow-unrelated-histories`), which gives 354 commits on `main`.
4. Add the root files:
   - `flake.nix`: the server package, the NixOS module and the dev shell, moved from `server/flake.nix`. The package `src` is filtered to `server/`, so commits under `apple/` don't change duke's build. This version still names everything quadlink.
   - `CLAUDE.md` (root): the shared conventions, the coordinator rules below, and commit trailers.
   - `server/CLAUDE.md` and `apple/CLAUDE.md`: today's two CLAUDE.md files, scoped to their folder.
   - `api/README.md`: a placeholder for the client API contract, owned by the coordinator.
   - `docs/agents.md`: agent names, rex IDs and restart commands.
5. Verify:
   - `nix build .#checks.aarch64-darwin.package` runs the full server suite;
   - `make -C apple app` builds the app, and its tests pass;
   - `make -C apple bench` gives four tiles.
6. Create `etedor/quad` on GitHub, **public**, like quadlink. Push `main`. Pushing uses the gh credential helper.

## Phase 2: agent infrastructure (this session)

1. Permissions in `.claude/settings.json`: `quad-server` may write only under `server/**`, and `quad-apple` only under `apple/**`.
   - The nix agent flagged that it hasn't tested whether settings resolve for an agent started in a subfolder. So first test it with a throwaway agent that tries one write outside its area.
   - If permission rules can't do it, add a PreToolUse hook that blocks Edit and Write outside the agent's area.
2. Spawn the agents in Rex session `quad`:
   - `rex-agent -s quad quad-coordinator ~/Developer/quad`
   - `rex-agent -s quad -w quad-server ~/Developer/quad`: its own worktree, branch `agent/quad-server`
   - `rex-agent -s quad -w quad-apple ~/Developer/quad`: its own worktree, branch `agent/quad-apple`
   - Record each agent's ID in `docs/agents.md`. Rex doesn't re-run agent windows after a reboot; the restart is `exec rex-agent-run <ID> <NAME>`.
3. Send each agent its first prompt by SendMessage: its role, its folder, the four rules, and a pointer to `docs/handoff.md`.

**The four rules** (written into the root CLAUDE.md):
1. **One agent, one folder, one worktree.** Area agents commit on their own branch. Only the coordinator merges to `main`.
2. **The API contract is the handshake.** `api/` is edited by the coordinator only. Server implements it, apple consumes it, and each side has contract tests.
3. **The coordinator owns the root:** `flake.nix`, the CLAUDE.md files, `api/`, merges, pushes, and deploy requests to the nix coordinator.
4. **Work that crosses areas is sequenced by the coordinator:** contract first, then server, then apple. One agent never edits across areas.

## Phase 3: point duke at the new repo (one nix-coordinator deploy)

1. In nix, change only the flake input: `quadlink.url = "github:etedor/quad"`. Everything else in the module, service, user, state folder, secret and host stays quadlink.
2. The nix coordinator test-builds on duke, deploys, and confirms `quadlink.service` is active.
3. Check on machina: a 30-minute stall-log watch against today's baseline.

Rollback: revert the flake input to `github:etedor/quadlink`.

## Phase 4: handoff and retirement of this session

1. Write `docs/handoff.md`:
   - **Current state:**
     - relay fix 21166e1 is live, with 0 stalls in its first hour;
     - Mac app c874d18 runs on machina and carbon;
     - memory is 130–150 MB with four tiles.
   - **Open items:**
     - push nix 51aca6a (owner's OK);
     - owner hand checks on the Mac app;
     - relay fix 3 (faster channel swap on a 404);
     - the client API, for the number menu with live streams;
     - a native tvOS client;
     - the slot-4 black-tile watch;
     - the 96 → 151 MB memory jump.
   - **Hard-won facts:**
     - the 1.5 s buffer must stay below PART-HOLD-BACK;
     - never run `heap` against the playing app;
     - the benchmark pins its own layout;
     - no UI automation;
     - relaunch on carbon after each rebuild.
2. Copy the relevant Claude memories from this project (`~/.claude/projects/-Users-eric-Developer-quadlink/memory`) into the new project's memory folder (`-Users-eric-Developer-quad`). Fix any paths in them.
3. Send `quad-coordinator` the handoff. After it confirms, this session stops taking work.

## Phase 5: rename quadlink → quad (agents, coordinator-sequenced)

1. **quad-server:**
   - the Python package becomes `quad` (`python -m quad`);
   - the NixOS module becomes `services.quad`;
   - the config path changes, including the dot-folder `.quadlink`;
   - the `QL_` environment prefix becomes `QUAD_`;
   - logs, docs and tests follow.
2. **quad-apple:**
   - `Quad.app`, bundle ID `net.et42.quad`, log subsystem `net.et42.quad`;
   - the base URL becomes `quad.et42.net`;
   - the saved settings reset once, which is fine for one user.
3. The coordinator reviews and merges each branch separately.

## Phase 6: duke rename (one nix-coordinator deploy, after phase 5 merges)

1. The service, system user and group become `quad`.
2. State moves once, from `/var/lib/quadlink` to `/var/lib/quad`, including `config.yaml`. Do it in the deploy with a one-time activation step, or by hand right before.
3. The secret file `quadlink.age` is renamed to `quad.age` (same recipients).
4. **Host names:**
   - Add `quad.<zone>` to nginx, DNS and the reachability check.
   - **Keep `quadlink.<zone>` as an alias.** The Apple TVs play its URLs in QuadStream, and the alias stays until the TVs move to new URLs or a native tvOS client replaces QuadStream.
5. Rebuild the Mac app on machina and carbon against `quad.et42.net`, and relaunch it on carbon via Rex.

## Phase 7: retire the old repos

1. Archive `etedor/quadlink` on GitHub, so it's read-only. Its README points to `etedor/quad`.
2. After one clean week, delete local `~/Developer/quadlink` and `~/Developer/quadlink-mac`. Update the carbon rsync path and the relaunch memory to `~/Developer/quad/apple`.
3. Later, when the TVs no longer use it, drop the `quadlink.<zone>` alias.

## Owner decisions needed before phase 1

- Confirm the name `quad` and the repo `etedor/quad`, public like quadlink.
- Confirm that `etedor/quadlink` is archived, not deleted. quadlink-mac was never on GitHub, so its history lives only in `quad`.

# Promptly: rules for agents

Promptly turns a pasted script into a podcast episode. The full design and the phases are in `PLAN.md`.

## Do not guess

- If something is not covered by `PLAN.md`, or two parts of it conflict, ask Kyle. Keep working on whatever the question does not affect.
- Do not add features that are not in the plan.
- Verify outside APIs against their live schema or current docs before writing code for them.
- Report honestly. Say what you tested, what you only mocked, and what failed.

## Stack

- Elixir and Phoenix LiveView, current stable versions.
- Core logic and UI stay in Elixir. No JavaScript frameworks. Use small LiveView hooks only where the browser requires them.
- SQLite through `ecto_sqlite3`.

## Code quality

- `mix format`, compile with warnings as errors, and tests must pass before every commit.
- Tests never call the network. Mock the behaviours.

## Git

- Use SSH remotes.
- Commit at least at the end of each phase and push to `main`.
- Never force-push, rewrite history or delete branches.
- `README.md` and `LICENSE` are added by Kyle. If either is missing, ask. You may extend the README; do not change the license or the tagline.

## This repo is public

Never commit secrets, `.env` files, databases, real scripts, generated audio, voice files or uploaded clips. Do not bundle music or sound effects.

## Docker and Unraid

- Never use named volumes. Bind mount to `/mnt/user/appdata/promptly`.
- The compose service goes in the existing `ai` stack at `/mnt/user/appdata/compose/ai`. Do not create a separate stack.
- Do not edit, restart or remove other services, including the TTS Studio.

## Docs and instructions for Kyle

- Refer to machines by Tailscale name (`tower:4747`), not LAN IP.
- Keep docs current. Remove resolved or outdated notes.
- Give one setup step at a time.
- Put a bold header above each command block saying where to run it.
- When a block has several commands, separate them with `echo '--------title---------'` lines.

# Handoff

_Last updated: 2026-12-20_

## Current state

Initial architecture and documentation skeleton created on branch
`claude/eager-dirac-eq2uvr`. Core engine implementation is starting.

## How to resume

1. Read `AGENTS.md`, then the tail of `docs/WORK_LOG.md`.
2. Check `git log --oneline` on the development branch.
3. Continue with the first unfinished phase in `docs/PROJECT_STATUS.md`.

## Environment notes for the next agent

- Start the Docker daemon if needed: `nohup dockerd >/tmp/dockerd.log 2>&1 &`.
- Install test tools from Ubuntu archives:
  `apt-get install -y shellcheck bats qemu-system-x86 qemu-utils ovmf xorriso stress-ng`.
- Debian mirrors are blocked in the sandbox unless the environment's network
  allow-list was extended.

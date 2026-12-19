# Screenshots

PNGs in this folder back the README image links. They're regenerated from a
canned fixture deployment with [VHS](https://github.com/charmbracelet/vhs) so
they stay reproducible across releases.

## Regenerate

```bash
./screenshots/regen.sh                  # all screenshots
./screenshots/regen.sh leases pools     # specific names (no .tape suffix)
```

The script:

1. Runs `zig build` (inside the Nix dev shell when available).
2. Applies `cap_net_bind_service` to the binary (one-time `sudo` per rebuild)
   so port 67 binds without root.
3. Mints a fresh ed25519 host key + client key in a tmpdir — never committed.
4. Renders `fixtures/config.template.yaml` and `fixtures/leases.template.json`
   into the tmpdir with the real paths/ports/timestamps.
5. Launches `stardust` on `127.0.0.1`, waits for the SSH listener.
6. Runs each tape in `tapes/` to produce a PNG in this directory.
7. Kills stardust and removes the tmpdir on exit.

Requires: `zig`, `vhs`, `ssh`, `ssh-keygen`, `ssh-keyscan`, `sudo`.

## Layout

```
screenshots/
├── *.png                        # generated outputs
├── regen.sh                     # orchestrator
├── fixtures/
│   ├── config.template.yaml     # canned config (substituted at runtime)
│   └── leases.template.json     # canned active leases (timestamps relative to now)
└── tapes/
    ├── _connect.tape            # shared SSH connect snippet (Source'd)
    └── <name>.tape              # one tape per output PNG
```

All tapes share `_connect.tape`, which sets the canvas to **1200×800** at
font size 14 with the Tokyo Night Storm theme, then SSHes into the running
stardust. The PNG's last frame is what gets saved (`Output` directive).

## Tuning

Modal-based screenshots (`editpool`, `newmacclass`, `editreservation`) drive
keystrokes to land on a specific view. If the TUI layout shifts, navigation
counts in the affected tape may need adjusting — the `Down@30ms 60` lines are
the usual suspects. Replay a single tape with `./regen.sh <name>` while
iterating.

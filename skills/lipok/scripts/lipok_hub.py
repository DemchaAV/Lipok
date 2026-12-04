"""lipok_hub.py - the resource hub's command line. Run with `python -I lipok_hub.py <command> ...`.

Status: command table only. Every command prints `NOT IMPLEMENTED hub <command>` and exits 2
until it is built. The table is the contract of docs/resource-hub/architecture.md, "CLI"; it is
meant to be reached as `lipok.py hub <command>` once that entry exists.

Commands (a machine-readable result comes with --json; the last line is the one to read):
  run      --repo R --job J [--out DIR] [--priority P] [--sha-check|--dirty] [-- cmd...]
                                   run a job as its parent, under admission
  reserve  --repo R --class C [--resources a,b] --holder H
                                   reserve for a run the hub does not spawn
  release  --reservation ID        end a reservation
  heartbeat ID                     refresh a reservation's heartbeat
  status   [--json] [--orphans] [--unmanaged]
                                   running jobs, reservations, the queue; --orphans lists
                                   daemons, emulators and containers that no running job
                                   owns, --unmanaged heavy processes that belong to no hub
                                   job (architecture sections 1 and 2)
  why      <job|reservation>       why a job waits, or who holds what it needs
  sample   [--processes] [--gpu]   one machine sample
  report   [--since T] [--html FILE]
                                   history per job and class
  mcp                              agent sessions, their MCP servers, duplicates, orphans
  reap     [--dry-run]             end ledger entries whose owner is gone, with proof
  config-check --repo R            check a repository's hub configuration

Exit codes (Lipok's): 0 done, 1 a file could not be read or written, 2 usage, 3 not found,
4 refused.

Importing this module is safe on every OS and under `python -I`: it imports nothing from
lipok.py or lipok_runner.py at import time and no Windows-only module.
"""
import sys

COMMANDS = (
    "run",
    "reserve",
    "release",
    "heartbeat",
    "status",
    "why",
    "sample",
    "report",
    "mcp",
    "reap",
    "config-check",
)


def main(argv):
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, OSError):
        pass
    if len(argv) < 2:
        print(__doc__)
        print("USAGE lipok_hub.py <command> ...")
        return 2
    if argv[1] not in COMMANDS:
        print(__doc__)
        print(f"USAGE unknown hub command: {argv[1]}")
        return 2
    print(f"NOT IMPLEMENTED hub {argv[1]}")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))

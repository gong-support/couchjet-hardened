# Evidence rules (adapter)

The full, agent-neutral rules are in `.harness/docs/evidence.md`. Read them
before claiming any work is done. In short:

- Evidence is the verbatim final line of `.harness/bin/gates.sh`
  (`HARNESS_GATES: PASS (...)`), and `.harness/bin/smoke.sh` for core-flow
  changes, run in this session after your last edit.
- "Should work", mocked unit tests and earlier results are not evidence.
- A MISCONFIGURED or stub verdict means "not verified"; say so.
- The project `verify` skill runs both scripts; use it before every commit.
- No Stop hook is registered yet: several sessions share one checkout, so
  the hook would fire on each other's edits. Run `gates.sh` yourself before
  every commit. See "Local policy" in `.harness/docs/evidence.md`.

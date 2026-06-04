# samsung_tv_matter — todo

Plan: `~/.claude/plans/sleepy-juggling-spring.md`
Reference: `../homeconnect-oven-matter` (same Device::Base framework patterns).

## Status: DONE — verified end-to-end with chip-tool against the real TV

## Implementation
- [x] `shard.yml` — target main → `src/main.cr`
- [x] `src/main.cr` — entry (CLI.run)
- [x] `src/samsung_tv_matter.cr` — module + requires
- [x] `src/samsung_tv_matter/controller.cr` — Control interface + SamsungTV::Client wrapper
- [x] `src/samsung_tv_matter/matter.cr` — Device::Base subclass; 6 OnOff endpoints
      (Power synced, Mute optimistic, Play/Pause/VolUp/VolDown momentary auto-reset)
- [x] `src/samsung_tv_matter/cli.cr` — env config + lifecycle
- [x] `Dockerfile` + `docker-compose.yml` + `.gitignore` data entries
- [x] `README.md`

## Tests (5 examples, all green)
- [x] power on/off mapping; mute toggle both flips; momentary fire-once +
      auto-reset + re-arm; manual-off ignored; poll sync suppression (no feedback)

## Verification
- [x] `crystal build --no-codegen` / format / ameba clean
- [x] `crystal spec` green (via subagent)
- [x] live (TV 192.168.4.39): QR + manual code printed; avahi-browse shows
      `_matterc._udp` ("Samsung Frame TV", D=3842); poll defers TV contact until
      commissioned
- [x] chip-tool end-to-end: commissioned (node 10); power endpoint read TRUE;
      `onoff off 10 1` → TV standby, stayed FALSE across polls; `onoff on 10 1`
      → TV woke, read TRUE; Volume Up momentary fired + auto-reset to FALSE;
      mute on/off both sent toggles

## Review

Mirrors the homeconnect-oven-matter architecture: `Controller` (Control interface
wrapping SamsungTV::Client) + `Matter < ::Matter::Device::Base` (6 OnOff
endpoints with Identify + FixedLabel) + env-config CLI.

Deviations from the oven, by design:
- Handlers run controller actions in **spawned fibers** (TV power-off blocks ~4s
  holding the power key); suppression is therefore a **depth counter**
  (`Atomic(Int32)`) rather than a Bool so concurrent suppressions compose.
- Momentary buttons: off→on edge fires the action, then the cluster auto-resets
  to off (suppressed) after 300ms; manual offs are ignored.
- Mute is optimistic (TV exposes only a toggle, no read-back) — documented drift.
- Poll loop syncs only the Power endpoint (the only readable state).

Not committed/pushed — repo has no commits yet; awaiting user instruction.

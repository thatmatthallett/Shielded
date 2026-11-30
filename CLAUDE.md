# Shielded: notes for Claude

World of Warcraft addon by CronikCRS. Tracks the Weakened Soul debuff
(left by Power Word: Shield) on you and your party, so a priest knows who can
be shielded. Built for **WoW: Forever** (a Midnight-based client).

## Working with CronikCRS

- No em dashes, anywhere: code comments, docs, changelogs, chat.
- Never use their real name. Refer to them as CronikCRS.
- Prefer small, targeted edits over rewrites.
- CronikCRS is an experienced frontend/UI developer, newer to WoW addon Lua.
  Explain WoW-specific behavior plainly.
- CronikCRS tests in game. Treat their in-game results as ground truth.
- Staged work: pause for review at each logical break.
- Sightline (`../Sightline/CLAUDE.md`) has confirmed Forever secret-value
  rules. Read it before touching unit or aura APIs.

## Design decisions (agreed 2026-11-29)

- Standalone movable frame, one row per group member.
- Track Weakened Soul from any priest, with a toggle for "only mine".
  The toggle depends on `sourceUnit` / `isFromPlayerOrPlayerPet` being
  readable; the probe checks this.
- Party only for now. Raid support is a planned upgrade: keep unit lists
  (`GROUP_UNITS`) and row layout data-driven, never hardcode 5 rows.

## Stages

1. **Probe (current).** `/shd probe`, `/shd all`, `/shd live`. Logs which
   aura fields are secret, in and out of combat, plus whether secret timers
   can be handed to a Cooldown widget. Log is saved to `ShieldedProbeLog` in
   `D:\World of Warcraft\_forever_\WTF\Account\<acct>\SavedVariables\Shielded.lua`.
2. Core tracker frame.
3. Options and polish.
4. Release (copy Sightline's packager workflow and .pkgmeta).

## Setup

- `D:\World of Warcraft\_forever_\Interface\AddOns\Shielded` is a junction to
  this folder, so `/reload` in game picks up edits.

## Probe findings

- **Combat log is off limits on Forever.** Registering
  `COMBAT_LOG_EVENT_UNFILTERED` triggers the "blocked from an action only
  available to the Blizzard UI" popup, and pcall can't suppress it. Only
  register it when `issecretvalue == nil`. Tracking must come from aura data.
  (Confirmed in game 2026-11-29.)

- **Out of combat, auras are fully readable** for you and party members:
  `C_UnitAuras.GetAuraDataByIndex(unit, i, "HARMFUL")` returns plain values
  for name, spellId (6788), duration (15), expirationTime, sourceUnit,
  isFromPlayerOrPlayerPet and auraInstanceID. Timer math, `SetCooldown`,
  `GetAuraDuration` (returns a userdata duration object) and
  `SetCooldownFromDurationObject` all work. (Confirmed 2026-11-29, world and
  dungeon.)
- **In combat, `GetAuraDataByIndex` throws** for every unit, including
  `player`: "Auras cannot be accessed when secret while tainted by
  'Shielded'". It errors outright rather than handing back secret values, so
  the Sightline pass-secrets-to-widgets trick doesn't apply to this call.
  (Confirmed in a dungeon 2026-11-29.)
- **`UNIT_SPELLCAST_SUCCEEDED` spellID stays readable in combat.** Your own
  Power Word: Shield casts (6065) were logged mid-fight.

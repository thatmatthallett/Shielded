# Shielded changelog

## Unreleased

- Probe 1b: tests the UNIT_AURA payload and GetAuraDataByAuraInstanceID as
  routes for reading debuffs in combat, logs the C_UnitAuras function list
  (also `/shd api`), and logs who you cast Power Word: Shield on.
- Aura read errors log once per unit per fight instead of on every update.
- A failed aura read is reported as an error, not "0 harmful auras".
- `/shd live` now stays on across reloads.

## 0.1.0

- Diagnostic probe build (not released).

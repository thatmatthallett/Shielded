# Shielded

A World of Warcraft addon for priests, built for **WoW: Forever**. It tracks
the Weakened Soul debuff left by Power Word: Shield on you and your party, so
you can see at a glance who can take a shield.

## Status

Early development. The current build is a diagnostic probe that checks which
aura details Forever lets addons read in combat. The tracker frame comes next.

## Probe commands

- `/shd probe`: snapshot Weakened Soul on you and your party
- `/shd all`: snapshot every debuff (verbose)
- `/shd live`: toggle live logging
- `/shd clear`: clear the saved log

## Planned

- Movable frame with one row per party member and a Weakened Soul countdown
- Toggle between Weakened Soul from any priest or only your own
- Raid support

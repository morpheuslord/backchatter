---
name: circuit-skills
description: Loads punkfab's circuit-skills, which are fetched from GitHub when needed. Use to simulate a circuit with ngspice or Falstad before layout (filters, converters, drivers, oscillators, analog and RF front ends), to generate a board from code with tscircuit and finish it in KiCad or Freerouting, to check that a board fits a 3D-printed enclosure, or to render a board in 3D.
---

# circuit-skills

The four skills live in [punkfab/circuit-skills](https://github.com/punkfab/circuit-skills). That repository has no licence, so don't copy its files into this one.

1. Run `scripts/fetch.sh` from this skill's folder. It prints the folder that holds the skills. The first run needs GitHub, later runs don't.
2. Read the `SKILL.md` that fits the task in that folder, and follow it. Its scripts are beside it.

| Task | Read |
|---|---|
| Simulate a circuit and choose its parts | `circuit-sim/SKILL.md` |
| Generate, place and route a board from code | `pcb-layout/SKILL.md` |
| Fit a board and its printed enclosure together | `pcb-enclosure-fit/SKILL.md` |
| Render a board in 3D | `pcb-3d-render/SKILL.md` |

Where those files name the `pcb-layout` skill, they mean the one in that folder. The `pcb-layout` skill of this repository is a different one, from CHIPLER.

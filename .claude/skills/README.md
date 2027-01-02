# Skills for designing boards

Claude Code loads these when it works in this repository. They come from others, are unchanged, and aren't part of the app, the server or the firmware. Each folder holds its licence.

| From | Commit | Skills |
|---|---|---|
| [jvanderberg/kicad-skills](https://github.com/jvanderberg/kicad-skills) | `7837f97c91f2444a5dc067e3811e9762ac91b7db` | `kicad-board-review`, `kicad-new-board`, `kicad-pcb-workflow`, `pcb-battery-power`, `pcb-part-selection`, `pcb-power-supply` |
| [Keitark/pcba-design-skills](https://github.com/Keitark/pcba-design-skills) | `d41e9996f052016727403236cf0f7476f8f23a1b` | `design-and-review-circuit`, `manage-pcba-program`, `operate-jlcpcb-order`, `pcb-layout-review`, `plan-electronic-product`, `qualify-pcba-sourcing`, `release-pcba-fabrication`, `schematic-humanizer` |
| [Hamedlasheen/chipler-pcb-embedded-engineer](https://github.com/Hamedlasheen/chipler-pcb-embedded-engineer) | `a993f3c47f3d637bbcd9783795e8624674116dcb` | `bga-and-memory`, `board-bring-up`, `design-review`, `enclosure-fit`, `engineering-records`, `flex-pcb`, `hand-assembly`, `hardware-architecture`, `high-speed-routing`, `jlcpcb-manufacturing`, `kicad-automation`, `order-guides`, `pcb-embedded-engineer`, `pcb-layout`, `power-layout`, `project-organization`, `schematic-design`, `software-engineering`, `sourcing-and-bom` |
| [SPREsxm/claude-pcb-designer](https://github.com/SPREsxm/claude-pcb-designer) | `d808009800f78fa37bc13c009cf6070301d34c23` | `pcb-designer` |
| [punkfab/circuit-skills](https://github.com/punkfab/circuit-skills) | `d6f1ae46915f3bd223dbdf44cb58d965cdbfb0c3` | `circuit-skills`. It has no licence, so only our own short skill is here. That one fetches the rest from GitHub when it is needed |

To update one, read what changed upstream, copy its folders over these, and change the commit here (for the last one, also in `circuit-skills/scripts/fetch.sh`).

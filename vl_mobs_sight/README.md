# VoxeLibre Mobs Sight

Companion mod for VoxeLibre (`mcl_mobs`). Stock `mcl_mobs` is not modified.

Stock VoxeLibre treats walkable nodes as sight blockers, except air. Glass, panes, bars, and fences therefore hide a player who is standing in plain view. This mod lets mobs notice a target through those blocks and keep tracking it. Hitting and exploding still need a physically clear line, so a mob cannot punch or blast through a window. Ranged shots already use a physical engine raycast and stay native.

## Behaviour

Stock `target_visible` is used for detection, chase, and exploding. Stock melee uses a separate `line_of_sight` ray from the target at +0.5 to the mob at +0.5. This mod replaces visual sight only:

- Detection, chase, and animals fleeing use visual sight. See-through blocks do not hide the target.
- Melee punches still use the original physical check on the stock melee ray. A walkable node, including glass or a pane, blocks the hit. A window above a solid sill does not allow a punch.
- An exploding mob will not light its fuse through glass. If a fuse is already lit and the physical line is lost, the fuse resets when the mob allows that.
- Custom attacks do not fire through glass.
- Opaque walls and open sight stay the same as stock VoxeLibre.
- Mobs that define their own `target_visible` keep that sight logic.

If the target is visible but a see-through barrier still blocks a hit, the mob keeps watching. With `vl_mobs_pathfinding`, a short glass wall is walked around. If the target is sealed in glass, or the mob is pressed against a pane with no route, it does not grind forever: after `vl_mobs_sight_patience` seconds it stops, and it will not immediately lock onto the same target again while that barrier remains. When a physical line opens, or the target leaves view, the mob can attack again.

## See-through blocks

A walkable node counts as see-through when any of these is true:

- It is in the `glass` group, which covers ordinary and stained glass.
- It is in the `pane` group, which covers glass panes and bars such as iron bars.
- It is in the `fence` or `fence_gate` group.

Stairs, slabs, trapdoors, ice, tinted glass, mob spawners, and ordinary doors stay opaque. `vl_mobs_sight_extra_nodes` and `vl_mobs_sight_opaque_nodes` add or remove individual node names.

## Settings

| Setting | Default | Meaning |
| --- | --- | --- |
| `vl_mobs_sight_enable` | true | Turn seeing through glass and similar blocks on or off |
| `vl_mobs_sight_patience` | 15 | Seconds before giving up on a target sealed behind glass |
| `vl_mobs_sight_extra_nodes` | (empty) | Extra see-through node names, separated by commas |
| `vl_mobs_sight_opaque_nodes` | (empty) | Node names that stay opaque, separated by commas |

## Install

Copy this folder into `worldmods` or `mods` and enable it. It depends on `mcl_mobs`. It can run together with `vl_mobs_pathfinding` and `vl_mobs_stamina`.

# VoxeLibre Mobs Pathfinding

Companion mod for VoxeLibre (`mcl_mobs`). Stock `mcl_mobs` is not modified.

Ground mobs that are attacking or following can walk around walls, through openings, and up stairs or ledges. A gap that is flush with the mob on both sides is not used, so a slime slightly wider than one block walks around a 1-wide hole instead of pushing into it. Flying, swimming, immobile, ridden, and suspended mobs are left alone. Ranged mobs that can see their target keep native shooting behaviour. When `vl_mobs_pathfinding_open_doors` is on, monsters and NPCs can open a closed unlocked door if they fit through the doorway. Animals never open doors. Iron doors and owner-locked doors stay shut. If a mob's `do_custom` returns false, `mcl_mobs` skips the rest of that step and pathfinding leaves the mob alone.

Copy this folder into `worldmods` or `mods` and enable it. It depends on `mcl_mobs`. It can run together with `vl_mobs_stamina`.

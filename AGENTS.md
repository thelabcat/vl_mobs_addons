# Testing

Run the live VoxeLibre suite from the repository root:

```sh
.tests/voxelibre/run.sh
.tests/voxelibre/run.sh quick
.tests/voxelibre/run.sh wall stairs stamina
.tests/voxelibre/run.sh --stock
```

With no arguments the suite runs the default cases. `quick` runs `wall`, `stairs`, `door_dir1`, `stamina`, and `health`. Named cases run only those cases. Stock comparison cases stay off unless you pass `--stock` or name a `stock_*` case.

Each case prints one line. Extra detail is printed only when a case fails. A case ends as soon as it succeeds.

While developing, run a few relevant cases. Run the full default suite once at the end. Skip stock comparisons and Minetest Game tests unless you are checking stock behaviour.

Changes here and in [mobs_addons](https://github.com/thelabcat/mobs_addons) should be considered for the other repo.

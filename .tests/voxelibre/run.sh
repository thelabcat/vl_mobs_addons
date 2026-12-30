#!/bin/bash
# Live VoxeLibre tests for the companion mods.
# Locates VoxeLibre 0.92.4 under upstream/mineclone2, or downloads that release.
set -u

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
PORT=30170
DISPLAY_NUM=:93
PLAYER=tester
GAME_URL=https://cdn.content.luanti.org/uploads/3e11bd7181.zip

DEFAULT_CASES="wall stairs far_stairs door_dir0 door_dir1 door_dir2 door_dir3 door_iron door_disabled follow stamina health health_reload together smoke slime_hole slime_stairs sight_glass sight_sill terrain_open terrain_ledge terrain_day"
QUICK_CASES="wall stairs door_dir1 stamina health slime_hole sight_glass"
STOCK_CASES="stock_wall stock_stairs stock_far_stairs stock_sight stock_terrain_open stock_terrain_ledge"

export PATH="/usr/games:/usr/local/games:$PATH"

usage() {
  echo "Usage: $0 [--stock] [quick | case ...]" >&2
  echo "Default cases: $DEFAULT_CASES" >&2
  echo "Quick preset: $QUICK_CASES" >&2
  echo "Stock cases (opt-in): $STOCK_CASES" >&2
}

WANT_STOCK=0
CASES=
while [ $# -gt 0 ]; do
  case "$1" in
    --stock)
      WANT_STOCK=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    quick)
      if [ -n "$CASES" ]; then
        echo "quick cannot be mixed with case names" >&2
        exit 1
      fi
      CASES=$QUICK_CASES
      shift
      if [ $# -gt 0 ] && [ "$1" != "--stock" ]; then
        echo "quick cannot be mixed with case names" >&2
        exit 1
      fi
      ;;
    *)
      CASES="$CASES $1"
      shift
      ;;
  esac
done

if [ -z "$CASES" ]; then
  if [ "$WANT_STOCK" = 1 ]; then
    CASES=$STOCK_CASES
  else
    CASES=$DEFAULT_CASES
  fi
elif [ "$WANT_STOCK" = 1 ]; then
  CASES="$STOCK_CASES $CASES"
fi

# health_reload needs the world saved by the health case.
NEED_HEALTH=0
for scenario in $CASES; do
  if [ "$scenario" = "health_reload" ]; then
    NEED_HEALTH=1
  fi
done
if [ "$NEED_HEALTH" = 1 ]; then
  HAS_HEALTH=0
  for scenario in $CASES; do
    if [ "$scenario" = "health" ]; then
      HAS_HEALTH=1
    fi
  done
  if [ "$HAS_HEALTH" = 0 ]; then
    CASES="health $CASES"
  fi
fi

RUNDIR=$ROOT/runs/voxelibre

if command -v luantiserver >/dev/null 2>&1; then
  SERVER_BIN=luantiserver
  SERVER_MODE=
elif command -v minetestserver >/dev/null 2>&1; then
  SERVER_BIN=minetestserver
  SERVER_MODE=
elif command -v luanti >/dev/null 2>&1; then
  SERVER_BIN=luanti
  SERVER_MODE=--server
elif command -v minetest >/dev/null 2>&1; then
  SERVER_BIN=minetest
  SERVER_MODE=--server
else
  echo "Luanti server binary not found" >&2
  exit 1
fi

if command -v luanti >/dev/null 2>&1; then
  CLIENT_BIN=luanti
elif command -v minetest >/dev/null 2>&1; then
  CLIENT_BIN=minetest
else
  echo "Luanti client binary not found" >&2
  exit 1
fi

GAME_SRC=
if [ -d "$ROOT/upstream/mineclone2" ]; then
  GAME_SRC=$ROOT/upstream/mineclone2
elif [ -d "$ROOT/upstream/VoxeLibre" ]; then
  GAME_SRC=$ROOT/upstream/VoxeLibre
else
  mkdir -p "$ROOT/upstream" "$ROOT/downloads"
  echo "downloading VoxeLibre 0.92.4"
  curl -fsSL -o "$ROOT/downloads/voxelibre.zip" "$GAME_URL"
  tmp=$(mktemp -d)
  unzip -q "$ROOT/downloads/voxelibre.zip" -d "$tmp"
  if [ -d "$tmp/mineclone2" ]; then
    mv "$tmp/mineclone2" "$ROOT/upstream/mineclone2"
  else
    echo "unexpected VoxeLibre archive layout" >&2
    rm -rf "$tmp"
    exit 1
  fi
  rm -rf "$tmp"
  GAME_SRC=$ROOT/upstream/mineclone2
fi

rm -rf "$RUNDIR"
mkdir -p "$RUNDIR/home/.minetest/games" "$RUNDIR"
export HOME_SAVE=${HOME:-}
export HOME=$RUNDIR/home
cp -a "$GAME_SRC" "$HOME/.minetest/games/mineclone2"

cleanup() {
  [ -n "${CLIENT_PID:-}" ] && kill $CLIENT_PID 2>/dev/null
  [ -n "${SERVER_PID:-}" ] && kill $SERVER_PID 2>/dev/null
  [ -n "${XVFB_PID:-}" ] && kill $XVFB_PID 2>/dev/null
  sleep 1
  pkill -f "Xvfb $DISPLAY_NUM " 2>/dev/null
  return 0
}
trap cleanup EXIT

Xvfb $DISPLAY_NUM -screen 0 800x600x24 > "$RUNDIR/xvfb.log" 2>&1 &
XVFB_PID=$!
sleep 1

FAILED=0

addons_for() {
  case "$1" in
    stock_wall|stock_stairs|stock_far_stairs|stock_sight) echo stock ;;
    stamina) echo stamina ;;
    health|health_reload) echo health ;;
    together|smoke) echo addons ;;
    sight_glass|sight_sill) echo sight ;;
    terrain_open|terrain_day|terrain_ledge) echo addons ;;
    stock_terrain_open|stock_terrain_ledge) echo stock ;;
    *) echo path ;;
  esac
}

extra_for() {
  if [ "$1" = "door_disabled" ]; then
    echo "vl_mobs_pathfinding_open_doors = false"
  fi
}

copy_addons() {
  local addons=$1
  local dest=$2
  if [ "$addons" = "path" ] || [ "$addons" = "addons" ]; then
    cp -r "$ROOT/vl_mobs_pathfinding" "$dest/vl_mobs_pathfinding"
  fi
  if [ "$addons" = "addons" ] || [ "$addons" = "stamina" ]; then
    cp -r "$ROOT/vl_mobs_stamina" "$dest/vl_mobs_stamina"
  fi
  if [ "$addons" = "addons" ] || [ "$addons" = "health" ]; then
    cp -r "$ROOT/vl_mobs_health" "$dest/vl_mobs_health"
  fi
  if [ "$addons" = "addons" ] || [ "$addons" = "sight" ]; then
    cp -r "$ROOT/vl_mobs_sight" "$dest/vl_mobs_sight"
  fi
}

print_fail_details() {
  local case_dir=$1
  cat "$case_dir/world/vl_test/results.txt" 2>/dev/null || echo "(no results)"
  if grep -E "LuaError|ModError|ERROR\[|stack traceback" "$case_dir/server.log" "$case_dir/server.stdout" >/dev/null 2>&1; then
    grep -E "LuaError|ModError|ERROR\[|stack traceback" "$case_dir/server.log" | head -8
  fi
}

run_case() {
  local scenario=$1
  local addons
  local extra
  addons=$(addons_for "$scenario")
  extra=$(extra_for "$scenario")
  local case_dir=$RUNDIR/$scenario
  rm -rf "$case_dir"
  mkdir -p "$case_dir/world/worldmods" "$case_dir/world/vl_test"
  copy_addons "$addons" "$case_dir/world/worldmods"
  cp -r "$ROOT/.tests/voxelibre/vl_test" "$case_dir/world/worldmods/vl_test"
  printf '%s\n' "$scenario" > "$case_dir/world/vl_test/scenario.txt"

  cat > "$case_dir/world/world.mt" <<EOF
gameid = mineclone2
backend = sqlite3
player_backend = sqlite3
auth_backend = sqlite3
mod_storage_backend = sqlite3
EOF

  cat > "$case_dir/server.conf" <<EOF
port = $PORT
bind_address = 127.0.0.1
mg_name = flat
enable_damage = true
creative_mode = false
time_speed = 0
world_start_time = 0
server_announce = false
max_users = 4
default_privs = interact, shout, fly, fast, noclip, server
mobs_spawn = false
EOF
  if [ -n "$extra" ]; then
    printf '%s\n' "$extra" >> "$case_dir/server.conf"
  fi

  "$SERVER_BIN" $SERVER_MODE --world "$case_dir/world" --gameid mineclone2 --config "$case_dir/server.conf" \
    --port $PORT --logfile "$case_dir/server.log" > "$case_dir/server.stdout" 2>&1 &
  SERVER_PID=$!
  local i
  for i in $(seq 1 40); do
    grep -q "listening on" "$case_dir/server.log" 2>/dev/null && break
    kill -0 $SERVER_PID 2>/dev/null || break
    sleep 0.5
  done

  DISPLAY=$DISPLAY_NUM LIBGL_ALWAYS_SOFTWARE=1 "$CLIENT_BIN" --go --address 127.0.0.1 --port $PORT \
    --name $PLAYER --password "" --logfile "$case_dir/client.log" > "$case_dir/client.stdout" 2>&1 &
  CLIENT_PID=$!

  local ok=0
  for i in $(seq 1 90); do
    if [ -f "$case_dir/world/vl_test/done.txt" ]; then
      ok=1
      break
    fi
    kill -0 $SERVER_PID 2>/dev/null || break
    sleep 1
  done

  kill $CLIENT_PID 2>/dev/null
  CLIENT_PID=
  kill -INT $SERVER_PID 2>/dev/null
  wait $SERVER_PID 2>/dev/null
  SERVER_PID=
  sleep 1

  local result
  result=$(head -n 1 "$case_dir/world/vl_test/results.txt" 2>/dev/null || true)
  local lua_err=0
  if grep -E "LuaError|ModError|ERROR\[|stack traceback" "$case_dir/server.log" "$case_dir/server.stdout" >/dev/null 2>&1; then
    lua_err=1
  fi

  if [ "$addons" = "stock" ]; then
    if [ -n "$result" ]; then
      echo "STOCK $result"
    else
      echo "STOCK $scenario (no result)"
    fi
    if [ "$lua_err" = 1 ]; then
      echo "FAIL $scenario lua errors"
      print_fail_details "$case_dir"
      FAILED=1
    fi
    return
  fi

  if [ "$ok" = 1 ] && [ "$lua_err" = 0 ] && ! grep -q "^FAIL " "$case_dir/world/vl_test/results.txt" 2>/dev/null; then
    echo "${result:-PASS $scenario}"
  else
    echo "FAIL $scenario"
    print_fail_details "$case_dir"
    FAILED=1
  fi
}

run_health_reload() {
  if [ ! -d "$RUNDIR/health/world" ]; then
    echo "FAIL health_reload"
    echo "health world missing"
    FAILED=1
    return
  fi
  local case_dir=$RUNDIR/health_reload
  rm -rf "$case_dir"
  mkdir -p "$case_dir"
  cp -a "$RUNDIR/health/world" "$case_dir/world"
  cp "$RUNDIR/health/server.conf" "$case_dir/server.conf"
  printf 'health_reload\n' > "$case_dir/world/vl_test/scenario.txt"
  rm -f "$case_dir/world/vl_test/done.txt" "$case_dir/world/vl_test/results.txt"
  "$SERVER_BIN" $SERVER_MODE --world "$case_dir/world" --gameid mineclone2 --config "$case_dir/server.conf" \
    --port $PORT --logfile "$case_dir/server.log" > "$case_dir/server.stdout" 2>&1 &
  SERVER_PID=$!
  local i
  for i in $(seq 1 40); do
    grep -q "listening on" "$case_dir/server.log" 2>/dev/null && break
    sleep 0.5
  done
  DISPLAY=$DISPLAY_NUM LIBGL_ALWAYS_SOFTWARE=1 "$CLIENT_BIN" --go --address 127.0.0.1 --port $PORT \
    --name $PLAYER --password "" --logfile "$case_dir/client.log" > "$case_dir/client.stdout" 2>&1 &
  CLIENT_PID=$!
  local ok=0
  for i in $(seq 1 40); do
    [ -f "$case_dir/world/vl_test/done.txt" ] && ok=1 && break
    kill -0 $SERVER_PID 2>/dev/null || break
    sleep 1
  done
  kill $CLIENT_PID 2>/dev/null
  CLIENT_PID=
  kill -INT $SERVER_PID 2>/dev/null
  wait $SERVER_PID 2>/dev/null
  SERVER_PID=
  local result
  result=$(head -n 1 "$case_dir/world/vl_test/results.txt" 2>/dev/null || true)
  local lua_err=0
  if grep -E "LuaError|ModError|ERROR\[|stack traceback" "$case_dir/server.log" "$case_dir/server.stdout" >/dev/null 2>&1; then
    lua_err=1
  fi
  if [ "$ok" = 1 ] && [ "$lua_err" = 0 ] && ! grep -q "^FAIL " "$case_dir/world/vl_test/results.txt" 2>/dev/null; then
    echo "${result:-PASS health_reload}"
  else
    echo "FAIL health_reload"
    print_fail_details "$case_dir"
    FAILED=1
  fi
}

for scenario in $CASES; do
  case "$scenario" in
    wall|stairs|far_stairs|door_dir0|door_dir1|door_dir2|door_dir3|door_iron|door_disabled|follow|stamina|health|health_reload|together|smoke|slime_hole|slime_stairs|sight_glass|sight_sill|terrain_open|terrain_day|terrain_ledge|stock_terrain_open|stock_terrain_ledge|stock_wall|stock_stairs|stock_far_stairs|stock_sight)
      ;;
    *)
      echo "unknown case: $scenario" >&2
      usage
      exit 1
      ;;
  esac
  if [ "$scenario" = "health_reload" ]; then
    run_health_reload
  else
    run_case "$scenario"
  fi
done

if [ "$FAILED" != 0 ]; then
  echo "TEST FAILED"
  exit 1
fi
echo "TEST PASSED"
exit 0

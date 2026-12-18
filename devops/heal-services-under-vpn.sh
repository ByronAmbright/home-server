#!/usr/bin/env bash
# Restarts the services that share gluetun's network (network_mode: "service:gluetun") when that
# network has gone stale.
#
# Compose already restarts them when it restarts gluetun (depends_on: restart: true), but not when
# Docker restarts gluetun on its own, for example after a crash. A service then keeps running with
# no network. It is stale when gluetun was recreated (it points at a container that no longer
# exists) or restarted after it (gluetun started at or after the service did).
#
# Runs after the `task` up and restart commands, and every few minutes from
# devops/home-server-vpn-heal.timer.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

PROJECT=home-server
GLUETUN=gluetun

# Nothing to heal while gluetun is not running: the services are recreated when it comes back up.
gluetun_state="$(docker inspect -f '{{.State.Running}} {{.Id}} {{.State.StartedAt}}' "$GLUETUN" 2>/dev/null || true)"
read -r running gluetun_id gluetun_started <<< "$gluetun_state"
[ "${running:-false}" = true ] || exit 0
gluetun_started="${gluetun_started%%.*}" # whole seconds, so the timestamps compare as strings

restart=()   # gluetun restarted in place: restarting the container rejoins its network
recreate=()  # gluetun was recreated: the container still points at the old one and must be recreated
for id in $(docker ps -q --filter "label=com.docker.compose.project=$PROJECT"); do
  info="$(docker inspect -f '{{.HostConfig.NetworkMode}}|{{.State.StartedAt}}|{{index .Config.Labels "com.docker.compose.service"}}' "$id")"
  IFS='|' read -r network_mode started service <<< "$info"

  # Only services that share another container's network: gluetun's current container, or an old
  # gluetun container that was recreated and no longer exists. Skip any other shared network.
  [[ "$network_mode" == container:* ]] || continue
  target="${network_mode#container:}"
  if [ "$target" = "$gluetun_id" ]; then
    [[ "${started%%.*}" > "$gluetun_started" ]] || restart+=("$id:$service")
  elif ! docker inspect "$target" > /dev/null 2>&1; then
    recreate+=("$service")
  fi
done

for entry in ${restart[@]+"${restart[@]}"}; do
  echo "gluetun restarted after ${entry#*:}, restarting it so it gets gluetun's network again"
  docker restart "${entry%%:*}" > /dev/null
done

if [ "${#recreate[@]}" -gt 0 ]; then
  echo "gluetun was recreated, recreating the services on its old network: ${recreate[*]}"
  # Leaves gluetun alone. (--no-deps is not used because it drops compose's depends_on labels.)
  docker compose --profile '*' up -d --force-recreate "${recreate[@]}"
fi

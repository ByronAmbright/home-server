#!/usr/bin/env bash
# Restarts gluetun, waits until its built-in Docker healthcheck reports healthy, then
# starts the services that share its network (network_mode: "container:gluetun").
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

GLUETUN_CONTAINER=gluetun
GLUETUN_TIMEOUT_SECONDS="${GLUETUN_TIMEOUT_SECONDS:-180}"

echo -e "\nShutting down vpn and services under it if they are running"
task services-under-vpn-down
task vpn-down

echo "Starting VPN"
task vpn-up

echo "Waiting up to ${GLUETUN_TIMEOUT_SECONDS}s for gluetun to be healthy"
deadline=$((SECONDS + GLUETUN_TIMEOUT_SECONDS))
while :; do
    status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$GLUETUN_CONTAINER" 2>/dev/null || echo missing)"
    case "$status" in
        healthy) break ;;
        # No healthcheck in the image: fall back to waiting for the public IP log line
        none) docker logs "$GLUETUN_CONTAINER" 2>&1 | grep -q "Public IP address is" && break ;;
    esac
    if (( SECONDS >= deadline )); then
        echo "error: $GLUETUN_CONTAINER is still '$status' after ${GLUETUN_TIMEOUT_SECONDS}s, not starting services under VPN" >&2
        docker logs --tail 30 "$GLUETUN_CONTAINER" >&2 || true
        exit 1
    fi
    sleep 2
done

echo "Gluetun is healthy:"
docker logs "$GLUETUN_CONTAINER" 2>&1 | grep "Public IP address is" | tail -n 1 || true

echo "Starting Services Under VPN"
task services-under-vpn-up

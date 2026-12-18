#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

echo -e "\nShutting down any running services"
task all-down

echo "Starting Admin Services"
task admin-up

echo "Starting VPN and Services Under VPN by script"
./devops/restart-services-under-vpn.sh || echo "warning: gluetun did not become healthy, services under VPN may have no network access" >&2

echo "Starting all other services"
task all-up

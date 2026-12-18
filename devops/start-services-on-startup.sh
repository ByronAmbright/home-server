#!/usr/bin/env bash
# Run at boot by devops/home-server-docker.service.
# Which services start is set by the `autostart` profile in each docker/<folder>/docker-compose.yml.
# Compose starts gluetun first and waits until it is healthy before starting the services behind it.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"
echo -e "\nREPO_ROOT: $REPO_ROOT"

task boot

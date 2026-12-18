#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"
echo -e "\nREPO_ROOT: $REPO_ROOT"

# Services that should not keep running after a reboot
services_to_stop=(
    actual
    calibre
    calibre-web
    fireflyiii
    minecraft
)

./devops/start-all-services.sh

echo -e "\nShutting down any services not meant to be started at startup"
for service in "${services_to_stop[@]}"; do
    task "$service-down"
done

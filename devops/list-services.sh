#!/usr/bin/env bash
# Lists the compose services declared in docker/*/docker-compose.yml, space separated on one line.
# Group membership comes from each service's `profiles: [...]` line, which must be a one-line list.
#
#   --all                    every service
#   --dir <folder>           the services in docker/<folder>/docker-compose.yml
#   --profile <profile>      the services that have <profile>
#   --without-profile <p>    leave out services that have <p> (combine with the options above)
#   --profiles               every profile name, instead of services
#   --check                  fail if a service has no profiles line
#   --allow-empty            succeed even when nothing matches
#
# It fails when nothing matches (unless --allow-empty), so a typo such as `task up c=jelyfin`
# stops instead of running `docker compose up` with no service names, which would start everything.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

usage() {
  echo "usage: $0 (--all | --dir <folder> | --profile <profile> | --profiles | --check) [--without-profile <profile>] [--allow-empty]" >&2
  exit 2
}

mode=""
arg=""
without=""
allow_empty=0
while [ $# -gt 0 ]; do
  case "$1" in
    --all | --profiles | --check) mode="${1#--}" ;;
    --dir | --profile)
      [ $# -ge 2 ] && [ -n "$2" ] || usage
      mode="${1#--}"
      arg="$2"
      shift
      ;;
    --without-profile)
      [ $# -ge 2 ] && [ -n "$2" ] || usage
      without="$2"
      shift
      ;;
    --allow-empty) allow_empty=1 ;;
    *) usage ;;
  esac
  shift
done
[ -n "$mode" ] || usage

if [ "$mode" = dir ]; then
  files=("$root/docker/$arg/docker-compose.yml")
  if [ ! -f "${files[0]}" ]; then
    echo "error: docker/$arg/docker-compose.yml does not exist" >&2
    exit 1
  fi
else
  files=("$root"/docker/*/docker-compose.yml)
fi

# One line per service: <name> <tab> <has profiles line: 1|0> <tab> <comma separated profiles> <tab> <file>
entries="$(awk '
  FNR == 1 { in_services = 0 }
  /^[^[:space:]#]/ { in_services = ($0 ~ /^services:/); next }
  in_services && /^  [A-Za-z0-9._-]+:[[:space:]]*(#.*)?$/ {
    svc = $1; sub(/:$/, "", svc)
    order[++n] = svc; file[svc] = FILENAME; has[svc] = 0; prof[svc] = ""
    next
  }
  in_services && svc != "" && /^    profiles:[[:space:]]*\[/ {
    p = $0
    sub(/^    profiles:[[:space:]]*\[/, "", p); sub(/\].*$/, "", p); gsub(/[[:space:]]/, "", p)
    has[svc] = 1; prof[svc] = p
  }
  END { for (i = 1; i <= n; i++) { s = order[i]; printf "%s\t%s\t%s\t%s\n", s, has[s], prof[s], file[s] } }
' "${files[@]}")"

result=()
failed=0
while IFS=$'\t' read -r name has profiles file; do
  [ -n "$name" ] || continue
  case "$mode" in
    check)
      if [ "$has" != 1 ] || [ -z "$profiles" ]; then
        echo "error: service '$name' in ${file#"$root"/} has no 'profiles: [...]' line" >&2
        failed=1
      fi
      continue
      ;;
    profiles)
      if [ -n "$profiles" ]; then
        IFS=',' read -r -a list <<< "$profiles"
        result+=("${list[@]}")
      fi
      continue
      ;;
    profile)
      [[ ",$profiles," == *",$arg,"* ]] || continue
      ;;
  esac
  if [ -n "$without" ] && [[ ",$profiles," == *",$without,"* ]]; then
    continue
  fi
  result+=("$name")
done <<< "$entries"

[ "$failed" -eq 0 ] || exit 1
[ "$mode" = check ] && exit 0

if [ "$mode" = profiles ] && [ "${#result[@]}" -gt 0 ]; then
  read -r -a result <<< "$(printf '%s\n' "${result[@]}" | sort -u | tr '\n' ' ')"
fi

if [ "${#result[@]}" -eq 0 ]; then
  [ "$allow_empty" -eq 1 ] && exit 0
  echo "error: no services match: $mode ${arg}${without:+ without profile $without}" >&2
  exit 1
fi

echo "${result[*]}"

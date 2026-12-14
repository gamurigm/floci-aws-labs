#!/usr/bin/env bash
set -euo pipefail

network=floci-aws-labs_default
container=nginx
aliases=$(docker inspect --format '{{range (index .NetworkSettings.Networks "floci-aws-labs_default").Aliases}}{{println .}}{{end}}' "$container")

if grep -Fxq 'harbor.local' <<< "$aliases"; then
  echo "Harbor ya está conectado a $network como harbor.local."
  exit 0
fi

networks=$(docker inspect --format '{{json .NetworkSettings.Networks}}' "$container")
if grep -Fq "\"$network\"" <<< "$networks"; then
  echo "Harbor está conectado a $network sin el alias harbor.local." >&2
  echo "Revisa la conexión manual de la red antes de continuar." >&2
  exit 1
fi

docker network inspect "$network" >/dev/null
docker network connect --alias harbor.local "$network" "$container"
echo "Conectado el proxy de Harbor a $network como harbor.local."

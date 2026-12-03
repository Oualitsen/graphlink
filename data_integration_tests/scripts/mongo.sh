#!/usr/bin/env bash
# Starts and stops the suite's MongoDB container. `stop` only removes the container `start` created.
set -euo pipefail

NAME=glink-data-it-mongo
IMAGE=${MONGO_IMAGE:-mongo:7}
STATE="$(cd "$(dirname "$0")/.." && pwd)/.mongo.cid"

case "${1:-}" in
  start)
    port=${2:?usage: mongo.sh start <port>}
    if docker container inspect "$NAME" >/dev/null 2>&1; then
      echo "Container $NAME already exists; run 'make mongo-stop' or remove it yourself." >&2
      exit 1
    fi
    docker run -d --name "$NAME" -p "127.0.0.1:$port:27017" "$IMAGE" >"$STATE"
    for _ in $(seq 1 60); do
      if docker exec "$NAME" mongosh --quiet --eval 'db.adminCommand({ping: 1})' >/dev/null 2>&1; then
        exit 0
      fi
      sleep 1
    done
    echo "MongoDB did not become ready:" >&2
    docker logs --tail 30 "$NAME" >&2
    "$0" stop
    exit 1
    ;;
  stop)
    [ -f "$STATE" ] || exit 0
    docker rm -f -v "$(cat "$STATE")" >/dev/null 2>&1 || true
    rm -f "$STATE"
    ;;
  *)
    echo "usage: mongo.sh start <port> | stop" >&2
    exit 2
    ;;
esac

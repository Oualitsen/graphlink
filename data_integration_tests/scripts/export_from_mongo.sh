#!/usr/bin/env bash
# Round-trips the documents of fixtures/store_cases.json through the running container into fixtures/.from_mongo.json.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
container="$(cat "$root/.mongo.cid")"
docker cp "$root/fixtures/store_cases.json" "$container:/tmp/store_cases.json"
docker cp "$root/scripts/export_from_mongo.js" "$container:/tmp/export_from_mongo.js"
docker exec "$container" mongosh --quiet --file /tmp/export_from_mongo.js >"$root/fixtures/.from_mongo.json.tmp"
mv "$root/fixtures/.from_mongo.json.tmp" "$root/fixtures/.from_mongo.json"

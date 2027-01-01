#!/bin/bash
root="$(cd "$(dirname "$0")" && pwd)"
exec "$root/Kit/tools/build-app.sh" "$root" "$@"

#!/bin/sh
# Runs the store scenario tests. Update checks fetch the manifest from GitHub;
# keep the scenarios offline unless the caller sets PLUGIN_STORE_UPDATE_URL.
set -eu
cd "$(dirname "$0")/.."
export PLUGIN_STORE_UPDATE_URL="${PLUGIN_STORE_UPDATE_URL:-off}"
exec tern plugin test . "$@"

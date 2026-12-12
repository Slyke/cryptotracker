#!/usr/bin/env bash
set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/../build.sh"

# The shared option reader changes to the repository root.
BUILD_MCP_APP_NAME=${BUILD_MCP_APP_NAME:-cryptotracker-mcp}
read_build_options BUILD_MCP_APP_NAME "$@"
prepare_release
release_image "$mode" "${BUILD_APP_NAME:-$default_name}" "${BUILD_CONTEXT:-mcp}" "${BUILD_DOCKERFILE:-Dockerfile}"

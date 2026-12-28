#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
swiftc -O "$DIR/hook_render.swift" -o "$DIR/hook_render"
echo "OK built $DIR/hook_render"

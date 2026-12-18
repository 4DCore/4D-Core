#!/bin/sh
# Runs the test browser on Linux and macOS: sh 4d-browser.sh
here=$(cd "$(dirname "$0")" && pwd)
if ! command -v luajit >/dev/null 2>&1; then
  echo "LuaJIT is needed. macOS: brew install luajit    Debian, Ubuntu: sudo apt install luajit"
  exit 1
fi
exec luajit "$here/browser/main.lua" "$@"

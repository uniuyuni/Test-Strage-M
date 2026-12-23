#!/bin/bash
# TestFile.swift の単体テスト。swiftc でまとめてビルドして実行する。
set -euo pipefail
cd "$(dirname "$0")"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
swiftc -O "../Test Strage M/TestFile.swift" main.swift -o "$out/tests"
"$out/tests"

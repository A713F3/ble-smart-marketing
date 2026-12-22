#!/bin/sh
set -e
cd "$(dirname "$0")"
mkdir -p build
swiftc mac_scan.swift -o build/mac_scan -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
exec ./build/mac_scan "$@"

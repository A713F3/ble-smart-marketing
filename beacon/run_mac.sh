#!/bin/sh
set -e
cd "$(dirname "$0")"
mkdir -p build
swiftc mac_beacon.swift -o build/mac_beacon -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
exec ./build/mac_beacon "$@"

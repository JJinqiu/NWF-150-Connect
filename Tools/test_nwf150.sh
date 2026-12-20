#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work_dir="$(mktemp -d /private/tmp/nwf150.XXXXXX)"
trap 'rm -rf "$work_dir"' EXIT
swiftc -swift-version 5 -D NWF150_LOOPBACK_TEST \
  Sources/TDSCarKitCore/{Binary,VideoCodec,AnnexB,Localization}.swift \
  App/{TailingConnection,TailingIdentity,TailingProtocol,TailingSocket,PxcConnection,H264AnnexB,NWF150}.swift \
  Tools/NWF150Smoke.swift -o "$work_dir/test"
"$work_dir/test"

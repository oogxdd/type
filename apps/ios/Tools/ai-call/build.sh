#!/bin/bash
# Builds the call for this Mac: build/ai-call. Compiles the app's own provider
# files with small stand-ins for the core and the phone's sign-in.
set -euo pipefail
cd "$(dirname "$0")"
app=../../Sources/TypeApp
mkdir -p build
if [[ ! -f build/TypeCoreBindings.swiftmodule || TypeCoreStub.swift -nt build/TypeCoreBindings.swiftmodule ]]; then
  swiftc -target arm64-apple-macos15.0 -emit-library -static -emit-module -module-name TypeCoreBindings -o build/libTypeCoreBindings.a \
    -emit-module-path build/TypeCoreBindings.swiftmodule TypeCoreStub.swift
fi
files=()
for file in "$app"/*Call.swift "$app"/AICall*.swift; do
  case "$(basename "$file")" in
    AICall.swift|AICallAudio.swift|AICallScreen.swift|AICallSettings.swift) ;; # the phone's
    *) files+=("$file") ;;
  esac
done
swiftc -swift-version 6 -target arm64-apple-macos15.0 -D AICALL_MAC -module-name AICallTool \
  -I build -L build -lTypeCoreBindings "${AI_CALL_OPTIMIZE:--Onone}" -o build/ai-call main.swift TalkTests.swift Stubs.swift "${files[@]}"
echo "build/ai-call"

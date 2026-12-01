#!/bin/zsh
# Builds MiniWebDAV.app (Release) from MiniWebDAV.xcodeproj into ./build
set -euo pipefail
cd "$(dirname "$0")"
xcodebuild -project MiniWebDAV.xcodeproj -scheme MiniWebDAV -configuration Release -destination "generic/platform=macOS" \
  -derivedDataPath build/DerivedData -allowProvisioningUpdates ${SIGN_IDENTITY:+CODE_SIGN_IDENTITY="$SIGN_IDENTITY"} build | grep -E "error|warning:|BUILD" || true
rm -rf build/MiniWebDAV.app
cp -R build/DerivedData/Build/Products/Release/MiniWebDAV.app build/
echo "Built build/MiniWebDAV.app"

#!/bin/zsh
# Build sherpa-onnx v2.0.3 for iOS (the version the desktop's Python package uses) and put the two
# static xcframeworks where project.yml expects them. Needs cmake and wget (brew install cmake wget).
set -e
VERSION=v2.0.3
SRC=${SHERPA_SRC:-$HOME/Developer/vendor/sherpa-onnx}
HERE=${0:A:h}
if [ ! -d "$SRC" ]; then
  git clone --depth 1 --branch $VERSION https://github.com/k2-fsa/sherpa-onnx.git "$SRC"
fi
cd "$SRC"
[ -d build-ios/sherpa-onnx.xcframework ] || ./build-ios.sh
mkdir -p "$HERE/Vendor"
rm -rf "$HERE/Vendor/sherpa-onnx.xcframework" "$HERE/Vendor/onnxruntime.xcframework"
cp -R build-ios/sherpa-onnx.xcframework "$HERE/Vendor/"
cp -R build-ios/ios-onnxruntime/onnxruntime.xcframework/ "$HERE/Vendor/onnxruntime.xcframework"
echo "Vendor/ ready: $(ls "$HERE/Vendor")"

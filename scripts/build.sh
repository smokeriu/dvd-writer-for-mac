#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
app="dist/DVD Writer.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build
for arch in arm64 x86_64; do
    target="$arch-apple-macos13.0"
    xcrun clang -target "$target" -O2 -fobjc-arc -c Sources/Optical.m -o "build/Optical-$arch.o"
    xcrun clang -target "$target" -O2 -fobjc-arc -c Sources/Recorder.m -o "build/Recorder-$arch.o"
    xcrun swiftc -target "$target" -O -module-cache-path build/swift-cache \
        -import-objc-header Sources/Optical.h Sources/*.swift "build/Optical-$arch.o" "build/Recorder-$arch.o" \
        -framework DiscRecording -framework IOKit -o "build/DVDWriter-$arch"
done
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp Info.plist "$app/Contents/Info.plist"
xcrun lipo -create build/DVDWriter-arm64 build/DVDWriter-x86_64 -output "$app/Contents/MacOS/DVDWriter"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

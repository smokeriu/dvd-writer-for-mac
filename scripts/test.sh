#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
for name in Optical Recorder; do
    xcrun clang -fobjc-arc -c "Sources/$name.m" -o "build/$name-test.o"
done
xcrun clang -fobjc-arc Tests/RecorderTests.m build/Optical-test.o build/Recorder-test.o \
    -framework Foundation -framework DiscRecording -framework IOKit -o build/RecorderTests
build/RecorderTests
sources=()
for file in Sources/*.swift; do
    if [[ "$file" != Sources/Main.swift ]]; then sources+=("$file"); fi
done
xcrun swiftc -module-cache-path build/swift-cache -import-objc-header Sources/Optical.h \
    "${sources[@]}" Tests/LibraryTests.swift build/Optical-test.o build/Recorder-test.o \
    -framework DiscRecording -framework IOKit -o build/LibraryTests
build/LibraryTests

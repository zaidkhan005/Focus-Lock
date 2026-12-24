#!/bin/sh
# Runs the cross-platform core test suite.
# On Linux, install a Swift toolchain (tested with Swift 6.1 on Ubuntu 24.04)
# and run this script from the repository root.
set -eu
swift build
swift test

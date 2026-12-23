#!/bin/zsh
# Runs the unit tests. Works with Xcode or with the Command Line Tools alone.
set -e
cd "${0:A:h}/.."
dev=$(xcode-select -p)
if [[ $dev == *CommandLineTools* ]]; then
  fw=$dev/Library/Developer/Frameworks
  exec swift test -Xswiftc -F$fw -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays -Xswiftc -plugin-path -Xswiftc $dev/usr/lib/swift/host/plugins/testing \
    -Xlinker -F$fw -Xlinker -rpath -Xlinker $fw "$@"
fi
exec swift test "$@"

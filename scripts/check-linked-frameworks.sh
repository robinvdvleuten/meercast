#!/bin/sh
# Fails when an app binary does not link a framework the code needs at
# runtime. AVKit is used on tvOS only through Objective-C categories
# (`UIWindow.avDisplayManager`), which reference no symbol: without the
# explicit dependency in project.yml an optimized build leaves it out, builds
# cleanly, and crashes with an unrecognized selector when the player opens.
#
# Usage: scripts/check-linked-frameworks.sh path/to/Meercast.app/Meercast
set -eu

binary=${1:?usage: check-linked-frameworks.sh <app binary>}
required="AVKit"
status=0

[ -f "$binary" ] || { echo "error: no binary at $binary" >&2; exit 1; }

linked=$(otool -L "$binary")

for framework in $required; do
    if ! printf '%s\n' "$linked" | grep -q "/$framework.framework/"; then
        echo "error: $binary does not link $framework.framework" >&2
        status=1
    fi
done

[ "$status" -eq 0 ] && echo "linked frameworks OK: $required"
exit "$status"

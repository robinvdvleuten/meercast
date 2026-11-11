#!/bin/sh
# Checks a commit subject: "type: description", no scope.
# Usage: check-commit-message.sh "<subject>"

subject=$1

case $subject in
  "Merge "* | 'Revert "'* | "fixup! "* | "squash! "* | "amend! "*) exit 0 ;;
esac

types='feat|fix|chore|test|docs|refactor|ci|build|perf|style|revert'

if printf '%s\n' "$subject" | grep -Eq "^($types)!?: [^[:space:]]"; then
  exit 0
fi

echo "Commit subjects must be 'type: description' with no scope (types: $types; optional '!' before the colon); got: $subject" >&2
exit 1

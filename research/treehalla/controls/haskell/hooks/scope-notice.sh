#!/bin/sh
# Session-start scope notice. The text comes from the service, which validates
# policy.json with the same loader that decides PreToolUse requests.
root=$(dirname "$0")/..
for binary in "$root/target/debug/latchguard-mcp" "$root/bin/latchguard-mcp"; do
    if [ -x "$binary" ]; then
        exec "$binary" --scope
    fi
done
printf '%s\n' 'LATCHGUARD: authorization unavailable. The operator policy could not be read, parsed or validated. No command is authorized.'

#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
name=Capyko
mode="${1:-run}"
case "$mode" in
  run|--verify|--logs|--debug|--demo|--build-only) action=build ;;
  --test) action=test ;;
  *) echo "Usage: $0 [--test|--build-only|--demo|--verify|--logs|--debug]" >&2; exit 2 ;;
esac
config="${CONFIGURATION:-Debug}"
app="$PWD/build/Build/Products/$config/$name.app"
if [[ "$mode" != --build-only && "$mode" != --test ]]; then
    # Only relaunch this build. Never terminate an installed copy or another checkout.
    while IFS= read -r pid; do
        [[ "$(ps -p "$pid" -o comm=)" != "$app/Contents/MacOS/$name" ]] || kill -TERM "$pid"
    done < <(pgrep -x "$name" || true)
fi
if command -v xcodegen >/dev/null; then xcodegen generate; fi
xcodebuild -quiet -scheme "$name" -project "$name.xcodeproj" -configuration "$config" \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$PWD/build" \
    -parallel-testing-enabled NO "$action"
case "$mode" in
  --test|--build-only) exit 0 ;;
  --debug) exec lldb -- "$app/Contents/MacOS/$name" ;;
  --demo) open -n "$app" --args --demo ;;
  *) open "$app" ;;
esac
if [[ "$mode" == --verify ]]; then
    sleep 2
    pgrep -x "$name" > /dev/null
elif [[ "$mode" == --logs ]]; then
    exec /usr/bin/log stream --level info --style compact --predicate "process == '$name'"
fi

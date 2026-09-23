#!/usr/bin/env bash
# Official Luau + Node checks; does not publish or alter plugin settings.
set -euo pipefail
cd "$(dirname "$0")/.."
for source in src/*.luau tests/*.luau tests/studio/*.luau experiments/*/*.luau; do
  luau-compile "$source" >/dev/null
done
for spec in tests/*.spec.luau; do luau "$spec"; done
npm test --prefix helper

#!/usr/bin/env bash
# Preserve existing shortcuts and sudoers entries pointing to this checkout.
set -euo pipefail

directory=$(dirname "$(realpath "$0")")
binary=$directory/../tui/infra-tui
if [[ ! -x $binary ]]; then
  echo 'Build infra from the checkout root with (cd tui && go build -o infra-tui .)' >&2
  exit 1
fi

exec "$binary" "$@"

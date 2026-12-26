#!/usr/bin/env bash
# Usage: sudo ./scripts/install-infra.sh
# Build the Go CLI and link the dashboard to this trusted Ubuntu checkout.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

[[ $# == 0 ]] || fail 'Usage: install-infra.sh'
require_ubuntu
run_start install-infra server

directory=$(cd -- "$(dirname "$0")" && pwd -P)
dashboard=$directory/infra.sh
shortcut=/usr/local/bin/infra

[[ -x $dashboard && -f $directory/../tui/go.mod ]] || fail 'Use a complete, executable scripts checkout.'
if [[ -e $shortcut || -L $shortcut ]]; then
  [[ -L $shortcut && $shortcut -ef $dashboard ]] ||
    fail "Refusing to replace $shortcut. Inspect the existing command first."
fi

if ! command -v go >/dev/null; then
  refresh_packages
  install_packages ca-certificates golang-go
fi

# Build as the checkout owner so future fleet updates can reuse the toolchain
# cache and replace the binary without sudo.
(
  cd "$directory/../tui"
  owner=$(stat -c %u .)
  build=(env GOTOOLCHAIN=auto go build -mod=readonly -o infra-tui .)
  if [[ $owner == "$EUID" ]]; then
    "${build[@]}"
  else
    runuser -u "$(id -nu "$owner")" -- "${build[@]}"
  fi
)
"$dashboard" --help >/dev/null

if [[ ! -L $shortcut ]]; then
  mkdir -p /usr/local/bin
  ln -sT -- "$dashboard" "$shortcut"
fi

echo "Dashboard ready at $shortcut. Run sudo infra to open it."

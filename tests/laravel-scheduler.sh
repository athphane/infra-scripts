#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/../tui"
exec go test -count=1 -run '^TestLaravelScheduler$' ./integration

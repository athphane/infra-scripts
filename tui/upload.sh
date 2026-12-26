
set -eu
umask 077
dir=$(mktemp -d "$HOME/.infra-bootstrap.XXXXXXXXXX")
trap 'rm -f -- "$dir/main.bundle"; rmdir -- "$dir"' ERR
cat > "$dir/main.bundle"
printf '%s\n' "${dir##*/}"

#!/usr/bin/env bash
# Exercise verified Composer installation without network access or host changes.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
source "$repo_dir/scripts/lib/composer.sh"

work_dir=$(mktemp -d)
trap 'rm -rf -- "$work_dir"' EXIT
mkdir "$work_dir/tmp"
export TMPDIR="$work_dir/tmp"
export composer_test_log="$work_dir/php-log"
export composer_test_checksum
composer_test_checksum=$(printf 'verified installer' | sha384sum | cut -d ' ' -f 1)

curl() {
  if [[ ${download_failure:-false} == true ]]; then
    return 22
  fi

  if [[ $* == *installer.sig* ]]; then
    printf '%s' "${checksum_override:-$composer_test_checksum}"
    return
  fi

  [[ $5 == https://getcomposer.org/installer && $6 == --output ]]
  printf 'verified installer' > "$7"
}

cat > "$work_dir/php-selected" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$composer_test_log"
if [[ $1 == -r ]]; then
  sha384sum "$3" | cut -d ' ' -f 1
elif [[ $1 == */installer.php ]]; then
  [[ ${installer_failure:-false} != true ]] || exit 1
  install_dir=${2#--install-dir=}
  printf 'new composer' > "$install_dir/composer"
else
  [[ $* == *'--no-plugins --no-scripts --version'* ]]
  [[ $COMPOSER_ALLOW_SUPERUSER == 1 ]]
  [[ ${validation_failure:-false} != true ]] || exit 1
fi
MOCK
chmod +x "$work_dir/php-selected"

assert_cleaned() {
  [[ -z $(ls -A "$TMPDIR") ]]
}

# Failure paths must leave the existing installation untouched and clean staging.
for failure in checksum download installer validation; do
  printf 'existing composer' > "$work_dir/composer"
  : > "$composer_test_log"
  if (
    case $failure in
      checksum) checksum_override=bad ;;
      download) download_failure=true ;;
      installer) export installer_failure=true ;;
      validation) export validation_failure=true ;;
    esac
    install_composer "$work_dir/php-selected" "$work_dir/composer"
  ) > "$work_dir/output" 2>&1; then
    echo "Composer installation unexpectedly accepted $failure failure." >&2
    exit 1
  fi

  [[ $(cat "$work_dir/composer") == 'existing composer' ]]
  if [[ $failure == checksum || $failure == download ]]; then
    ! grep -q -- '--install-dir=' "$composer_test_log"
  fi
  assert_cleaned
done

install_composer "$work_dir/php-selected" "$work_dir/bin/composer"
[[ $(cat "$work_dir/bin/composer") == 'new composer' ]]
[[ $(stat -c %a "$work_dir/bin/composer") == 755 ]]
assert_cleaned

# Reruns refresh the installed binary using the same verified path.
printf 'old composer' > "$work_dir/bin/composer"
install_composer "$work_dir/php-selected" "$work_dir/bin/composer"
[[ $(cat "$work_dir/bin/composer") == 'new composer' ]]
assert_cleaned
[[ -z ${COMPOSER_ALLOW_SUPERUSER:-} ]]

echo 'Composer verification, failure preservation, cleanup, and rerun checks passed.'

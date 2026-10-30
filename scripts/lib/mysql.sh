#!/usr/bin/env bash
# MySQL repository and upgrade checks; source after common.sh. No host changes.

mysql_verify_key() {
  local key_file=$1 fingerprints

  fingerprints=$(gpg --batch --show-keys --with-colons "$key_file" |
    awk -F: '$1 == "pub" {primary=1; next} primary && $1 == "fpr" {print $10; primary=0}')

  # Oracle's MySQL Release Engineering key, published in the signature guide:
  # https://dev.mysql.com/doc/refman/8.4/en/checking-gpg-signature.html
  [[ $fingerprints == BCA43417C3B485DD128EC6D4B7B3B788A8D3785C ]] ||
    fail 'MySQL signing-key fingerprint mismatch; repository was not changed.'
}

mysql_check_version() {
  local version=$1

  case $version in
    8.0.*)
      dpkg --compare-versions "${version%%-*}" ge 8.0.35 ||
        fail 'Update MySQL to 8.0.35 or newer before upgrading to 8.4.'
      ;;
    8.4.*) ;;
    *) fail "Unsupported server version: $version. Only MySQL 8.0.35+ and 8.4 are supported." ;;
  esac
  [[ $version != *MariaDB* && $version != *Percona* ]] ||
    fail 'MySQL forks require a separate migration.'
}

mysql_verify_candidates() {
  local package candidate versions

  for package in mysql-server mysql-client mysql-community-server mysql-community-client mysql-common; do
    candidate=$(LC_ALL=C apt-cache policy "$package" | awk '/Candidate:/ {print $2}')
    versions=$(LC_ALL=C apt-cache madison "$package" | awk -F '|' '
      $3 ~ /https:\/\/repo\.mysql\.com\/apt\/ubuntu\/?[[:space:]]/ &&
      $3 ~ /[[:space:]][^[:space:]]+\/mysql-8\.4-lts[[:space:]]/ {
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2)
        print $2
      }')

    [[ $candidate == 8.4.* ]] && grep -qxF -- "$candidate" <<< "$versions" ||
      fail "$package candidate is not from Oracle MySQL 8.4 LTS; inspect apt-cache policy $package."
  done
}

#!/usr/bin/env bash
# Install/upgrade NGINX from nginx.org's stable Ubuntu repository.
# Usage: sudo ./install-nginx.sh
# Requires root, Ubuntu/systemd, APT/network access, common.sh and lib/.
# Supports nginx.org's published Ubuntu suites and amd64/arm64 packages.
# Backs up /etc/nginx and managed APT files under /root before package changes.
# Verifies the official key fingerprint, adds a scoped HTTPS repository/pin,
# and checks the candidate's origin. Certbot comes from Ubuntu repositories.
# Existing sites are retained; default servers are configured to reject unknown
# HTTP hosts (444) and HTTPS handshakes, on IPv4 and IPv6. Replaces the conventional
# default site after backing it up; refuses named sites in that file or a custom
# default link. Other custom default_server listeners must be reconciled separately.
# Distro dynamic modules require manual review/removal first. Fresh installs use
# www-data and sites-enabled for site.sh.
# Validates before upgrading and before restarting nginx; package scripts may
# also restart services. Reruns upgrade to the stable candidate, not a fixed version.
# Failures leave completed changes and the printed backup; no automatic rollback.
# Does not create sites, issue certificates, or change firewall/update policy.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"
source "$(dirname "$0")/lib/nginx-sites.sh"
source "$(dirname "$0")/lib/nginx.sh"

[[ $# == 0 ]] || fail 'Usage: install-nginx.sh'
require_ubuntu
[[ -d /run/systemd/system ]] || fail 'A running systemd is required.'

source /etc/os-release
case ${VERSION_CODENAME:-} in
  jammy|noble|resolute) ;;
  *) fail 'Unsupported Ubuntu suite for nginx.org; check https://nginx.org/en/linux_packages.html.' ;;
esac
case $(dpkg --print-architecture) in
  amd64|arm64) ;;
  *) fail 'The official NGINX Ubuntu repository requires amd64 or arm64.' ;;
esac

run_start install-nginx server
nginx_check_modules

[[ ! -L /etc/nginx && ! -L /etc/nginx/nginx.conf ]] ||
  fail 'Refusing symlinked NGINX configuration directory or main file.'

existing_config=false
if [[ -e /etc/nginx/nginx.conf ]]; then
  existing_config=true
  /usr/sbin/nginx -t
  grep -Eq '^[[:space:]]*user[[:space:]]+www-data[[:space:];]' /etc/nginx/nginx.conf ||
    fail 'Existing nginx.conf must use www-data for compatibility with site.sh.'
  grep -Eq '^[[:space:]]*include[[:space:]]+/etc/nginx/sites-enabled/\*;' /etc/nginx/nginx.conf ||
    fail 'Existing nginx.conf must include /etc/nginx/sites-enabled/* inside http {}.'
fi
nginx_check_default_config /etc/nginx

backup_dir=$(mktemp -d /root/nginx-config.XXXXXX)
echo "Configuration and repository backup: $backup_dir"
for file in /etc/nginx /etc/apt/sources.list.d/nginx.list \
  /etc/apt/preferences.d/99nginx /usr/share/keyrings/nginx-archive-keyring.gpg; do
  if [[ -e $file || -L $file ]]; then
    cp -a --parents "$file" "$backup_dir/"
  fi
done

refresh_packages
install_packages curl gnupg ca-certificates ubuntu-keyring

key_dir=$(mktemp -d)
run_cleanup() {
  rm -rf -- "$key_dir"
}
mkdir -m 700 "$key_dir/gnupg"
export GNUPGHOME=$key_dir/gnupg
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
  --retry 3 --connect-timeout 15 --max-time 120 \
  https://nginx.org/keys/nginx_signing.key -o "$key_dir/nginx.key"
nginx_verify_key "$key_dir/nginx.key"
gpg --batch --dearmor --output "$key_dir/nginx.gpg" "$key_dir/nginx.key"

for file in /etc/apt/sources.list.d/nginx.list /etc/apt/preferences.d/99nginx \
  /usr/share/keyrings/nginx-archive-keyring.gpg; do
  [[ ! -L $file ]] || fail "Refusing symlinked repository file: $file"
done
install -m 644 "$key_dir/nginx.gpg" /usr/share/keyrings/nginx-archive-keyring.gpg
printf 'deb [signed-by=/usr/share/keyrings/nginx-archive-keyring.gpg] https://nginx.org/packages/ubuntu %s nginx\n' \
  "$VERSION_CODENAME" > /etc/apt/sources.list.d/nginx.list
cat > /etc/apt/preferences.d/99nginx <<'CONF'
Package: nginx nginx-module-*
Pin: origin nginx.org
Pin-Priority: 900
CONF
chmod 644 /etc/apt/sources.list.d/nginx.list /etc/apt/preferences.d/99nginx

refresh_packages
nginx_verify_candidate
brotli_packages=()
if dpkg-query -W -f='${db:Status-Status} ${binary:Package}\n' infra-nginx-brotli 2>/dev/null |
   grep -qx 'installed infra-nginx-brotli'; then
  # Exact-version module dependencies must be upgraded together with NGINX.
  # Build and test against the downloaded candidate before APT changes services.
  mkdir "$key_dir/brotli"
  bash "$(dirname "$0")/install-nginx-brotli.sh" --prepare-candidate "$key_dir/brotli"
  brotli_packages+=("$key_dir/brotli/infra-nginx-brotli.deb")
fi
install_packages nginx "${brotli_packages[@]}" certbot python3-certbot-nginx

if [[ $existing_config == true ]]; then
  # APT can remove nginx-common during the vendor switch. Restore its layout
  # too, including enabled-site links and ancillary files used by existing sites.
  cp -a "$backup_dir/etc/nginx/." /etc/nginx/
else
  nginx_write_config /etc/nginx/nginx.conf
fi
install -d -m 755 /etc/nginx/sites-available /etc/nginx/sites-enabled
getent passwd www-data >/dev/null || fail 'Required www-data account is missing.'
nginx_install_default_config /etc/nginx

/usr/sbin/nginx -t
systemctl enable nginx
systemctl restart nginx
systemctl is-active --quiet nginx
/usr/sbin/nginx -v
echo 'Stable nginx and certificate tooling installed. Use site.sh and https.sh to configure sites.'

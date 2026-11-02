#!/usr/bin/env bash
# Build matching Brotli modules for nginx.org's installed NGINX on Ubuntu.
# Usage: sudo ./install-nginx-brotli.sh
# Internal upgrade mode: --prepare-candidate OUTPUT_DIRECTORY
# Builds as the invoking administrator (or nobody), using the installed binary's
# configure arguments and Ubuntu's shared Brotli library. Only modules are built;
# NGINX itself is never replaced by a source build. The local Debian package
# depends on the exact NGINX package version. install-nginx.sh prepares a matching
# package before upgrading both together. This command does not enable Brotli or
# reload services; use web-performance.sh after installing the modules.

source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/lib/packages.sh"

prepare=false
output=''
if [[ $# == 2 && $1 == --prepare-candidate ]]; then
  prepare=true
  output=$(realpath -e "$2")
elif [[ $# != 0 ]]; then
  fail 'Usage: install-nginx-brotli.sh [--prepare-candidate OUTPUT_DIRECTORY]'
fi

require_ubuntu
run_start install-nginx-brotli server "prepare=$prepare"
nginx -t

refresh_packages
install_packages build-essential libpcre2-dev libssl-dev zlib1g-dev \
  libbrotli-dev curl ca-certificates python3

work=$(mktemp -d)
run_cleanup() {
  rm -rf -- "$work"
}

binary=$(command -v nginx)
package_version=$(dpkg-query -W -f='${Version}' nginx)
if [[ $prepare == true ]]; then
  package_version=$(LC_ALL=C apt-cache policy nginx | awk '/Candidate:/ {print $2}')
  [[ -n $package_version && $package_version != '(none)' ]] || fail 'No NGINX candidate.'
  mkdir "$work/package"
  (cd "$work/package" && apt-get download "nginx=$package_version")
  packages=("$work/package/"*.deb)
  [[ ${#packages[@]} == 1 && -f ${packages[0]} ]] || fail 'Expected one NGINX package.'
  dpkg-deb -x "${packages[0]}" "$work/candidate"
  binary=$work/candidate/usr/sbin/nginx
fi

version=$("$binary" -v 2>&1 | sed -n 's@^nginx version: nginx/@@p')
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'Unsupported NGINX version string.'
"$binary" -V 2> "$work/nginx-build.txt"

download() {
  curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --retry 3 --connect-timeout 15 --max-time 120 "$1" -o "$2"
}

download "https://nginx.org/download/nginx-$version.tar.gz" "$work/nginx.tar.gz"
download 'https://codeload.github.com/google/ngx_brotli/tar.gz/53e0fb55f250f48fe80c0ddbf6c0f7103cdbaae1' \
  "$work/brotli.tar.gz"
printf '%s  %s\n' \
  27a4352dae4ba4922f9f013f3f0d02359aceeef2701872efa42849c3ba05457a \
  "$work/brotli.tar.gz" | sha256sum -c -

mkdir "$work/source" "$work/source/module"
tar -xzf "$work/nginx.tar.gz" -C "$work/source"
tar -xzf "$work/brotli.tar.gz" --strip-components=1 -C "$work/source/module"

# ngx_brotli's build expects a bundled library layout. Supply distro headers
# there, but link shared Ubuntu libraries so library security updates apply.
mkdir -p "$work/source/module/deps/brotli/c"
ln -s /usr/include "$work/source/module/deps/brotli/c/include"
cp "$work/nginx-build.txt" "$work/source/nginx-build.txt"
build_user=${SUDO_USER:-nobody}
[[ $build_user != root ]] || build_user=nobody
chown -hR "$build_user" "$work/source"
chmod 755 "$work"

runuser -u "$build_user" -- nice -n 10 python3 - "$work/source" "$version" <<'PY'
from pathlib import Path
import shlex
import subprocess
import sys

root = Path(sys.argv[1])
source = root / ('nginx-' + sys.argv[2])
metadata = (root / 'nginx-build.txt').read_text()
arguments = shlex.split(metadata.split('configure arguments: ', 1)[1].strip())
assert not any(arg.startswith(('--add-module=', '--add-dynamic-module=')) for arg in arguments)
if '--with-compat' not in arguments:
    arguments.append('--with-compat')
arguments.append('--add-dynamic-module=' + str(root / 'module'))

subprocess.run(['./configure', *arguments], cwd=source, check=True)
subprocess.run(['make', '-j1', 'modules'], cwd=source, check=True)
PY

# Check ABI compatibility before packaging or changing installed files.
cat > "$work/probe.conf" <<CONF
load_module $work/source/nginx-$version/objs/ngx_http_brotli_filter_module.so;
load_module $work/source/nginx-$version/objs/ngx_http_brotli_static_module.so;
error_log stderr;
pid $work/probe.pid;
events {}
http { brotli on; }
CONF
"$binary" -t -p "$work/" -c "$work/probe.conf"

package=$work/deb
install -d "$package/DEBIAN" "$package/usr/lib/nginx/modules"
install -m 644 "$work/source/nginx-$version/objs/"ngx_http_brotli_*_module.so \
  "$package/usr/lib/nginx/modules/"
architecture=$(dpkg --print-architecture)
cat > "$package/DEBIAN/control" <<CONF
Package: infra-nginx-brotli
Version: $package_version
Architecture: $architecture
Depends: nginx (= $package_version), libbrotli1
Maintainer: infra-scripts local administrator
Description: Brotli modules built for the installed nginx.org package
 Built from pinned google/ngx_brotli source with Ubuntu's shared Brotli library.
CONF
cat > "$package/DEBIAN/prerm" <<'SH'
#!/bin/sh
set -e
if [ "$1" = remove ] && [ -f /etc/nginx/conf.d/infra-performance.conf ]; then
  echo 'Disable the managed Brotli configuration before removing infra-nginx-brotli.' >&2
  exit 1
fi
SH
chmod 755 "$package/DEBIAN/prerm"

if [[ $prepare == false ]]; then
  output=${INFRA_STATE_DIR:-/var/lib/infra-scripts}/brotli
  install -d -m 700 "$output"
fi
dpkg-deb --root-owner-group --build "$package" "$output/infra-nginx-brotli.deb"

if [[ $prepare == false ]]; then
  dpkg --install "$output/infra-nginx-brotli.deb"
  echo 'Matching Brotli modules installed. Enable them using web-performance.sh.'
fi

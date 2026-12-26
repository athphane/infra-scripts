require_ubuntu() { :; }
run_start() { trap 'if declare -F run_cleanup >/dev/null; then run_cleanup; fi' EXIT; }
refresh_packages() { echo refresh >> "$TEST_ROOT/actions"; }
install_packages() {
    echo "install $*" >> "$TEST_ROOT/actions"
    if [[ $1 == nginx ]]; then
        mkdir -p "$TEST_ROOT/etc/nginx"
        echo 'package default' > "$TEST_ROOT/etc/nginx/nginx.conf"
        rm -f "$TEST_ROOT/etc/nginx/sites-enabled/example.com"
    fi
}
dpkg() { echo amd64; }
dpkg-query() {
    if [[ ${*: -1} == infra-nginx-brotli ]]; then
        if [[ ${TEST_CASE:-} == *brotli* ]]; then
            echo 'installed infra-nginx-brotli'
        fi
        return
    fi
    if [[ ${TEST_CASE:-} == modules ]]; then
        echo 'installed libnginx-mod-http-image-filter'
    else
        echo 'installed nginx'
    fi
}
apt-cache() {
    if [[ $1 == policy ]]; then
        echo 'Candidate: 1.30.6-1'
    elif [[ ${TEST_CASE:-} == wrong-origin ]]; then
        echo 'nginx | 1.30.6-1 | https://archive.ubuntu.com/ubuntu noble/main amd64 Packages'
    else
        echo 'nginx | 1.30.6-1 | https://nginx.org/packages/ubuntu noble/nginx amd64 Packages'
    fi
}
curl() { echo key > "${@: -1}"; }
gpg() {
    if [[ $* == *--show-keys* ]]; then
        echo 'pub:-:2048:1:KEY:'
        if [[ ${TEST_CASE:-} == bad-key ]]; then
            echo 'fpr:::::::::UNTRUSTED:'
        else
            echo 'fpr:::::::::573BFD6B3D8FBC641079A6ABABF5BD827BD9BF62:'
        fi
    else
        cp "${@: -1}" "$4"
    fi
}
systemctl() { echo "systemctl $*" >> "$TEST_ROOT/actions"; }
getent() { echo 'www-data:x:33:33:www-data:/var/www:/usr/sbin/nologin'; }

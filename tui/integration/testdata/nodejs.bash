require_ubuntu() { :; }
run_start() { trap 'if declare -F run_cleanup >/dev/null; then run_cleanup; fi' EXIT; }
refresh_packages() { echo refresh >> "$TEST_ROOT/actions"; }
install_packages() { echo "bootstrap $*" >> "$TEST_ROOT/actions"; }
dpkg() {
    if [[ $TEST_CASE == unsupported ]]; then echo armhf; else echo arm64; fi
}
curl() {
    echo "download ${@: -3:1}" >> "$TEST_ROOT/actions"
    [[ $TEST_CASE != download-failed ]] || return 22
    if [[ ${@: -3:1} == https://nodejs.org/dist/index.json ]]; then
        cp "$TEST_ROOT/releases.json" "${@: -1}"
    else
        echo key > "${@: -1}"
    fi
}
gpg() {
    [[ $TEST_CASE != bad-key ]] || return 2
    cp "${@: -1}" "$4"
}
apt-cache() {
    version=$TEST_VERSION-1nodesource1
    origin=https://deb.nodesource.com/node_${TEST_VERSION%%.*}.x
    case $TEST_CASE in
        stale) version=18.19.1+dfsg-6ubuntu5 ;;
        lag) version=26.12.1-1nodesource1 ;;
        missing) version='(none)' ;;
        wrong-origin) origin=https://example.com/node_26.x ;;
        wrong-major-origin) origin=https://deb.nodesource.com/node_24.x ;;
    esac
    if [[ $1 == policy ]]; then
        echo "Candidate: $version"
    else
        echo " nodejs | $version | $origin nodistro/main arm64 Packages"
    fi
}
apt-get() {
    echo "apt $*" >> "$TEST_ROOT/actions"
    [[ $DEBIAN_FRONTEND == noninteractive ]]
    [[ $* == *"nodejs=$TEST_VERSION-1nodesource1 libnode-dev-" ]]
    [[ $TEST_CASE != install-failed ]] || return 100
    version=$TEST_VERSION
    [[ $TEST_CASE != wrong-installed ]] || version=18.19.1
    printf '#!/usr/bin/env bash\necho v%s\n' "$version" > "$TEST_ROOT/usr/bin/node"
    printf '#!/usr/bin/env bash\n[[ $PATH == /usr/bin:/bin ]]\necho 11.20.0\n' > "$TEST_ROOT/usr/bin/npm"
    chmod +x "$TEST_ROOT/usr/bin/node" "$TEST_ROOT/usr/bin/npm"
}

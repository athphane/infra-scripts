require_ubuntu() { :; }
run_start() { trap 'if declare -F run_cleanup >/dev/null; then run_cleanup; fi' EXIT; }
refresh_packages() { echo refresh >> "$TEST_ROOT/actions"; }
install_packages() {
    echo "install $*" >> "$TEST_ROOT/actions"
    if [[ $1 == mysql-server ]]; then
        touch "$TEST_ROOT/upgraded"
        printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_ROOT/usr/sbin/mysqld"
        chmod +x "$TEST_ROOT/usr/sbin/mysqld"
    fi
}
dpkg() {
    if [[ $1 == --print-architecture ]]; then
        echo amd64
    else
        [[ $(printf '%s\n' "$2" "$4" | sort -V | head -n 1) == "$4" ]]
    fi
}
mysql() {
    if [[ $* == *'SELECT VERSION()'* ]]; then
        if [[ -e $TEST_ROOT/upgraded ]]; then
            echo 8.4.13
        elif [[ $TEST_CASE == unsupported ]]; then
            echo 5.7.44
        elif [[ $TEST_CASE == old-version ]]; then
            echo 8.0.34
        else
            echo 8.0.46
        fi
    elif [[ $* == *mysql_native_password* ]]; then
        if [[ $TEST_CASE == legacy ]]; then echo 1; else echo 0; fi
    elif [[ $* == *bind_address* ]]; then
        printf '127.0.0.1\t127.0.0.1\n'
    fi
}
mysqldump() {
    echo dump >> "$TEST_ROOT/actions"
    [[ $TEST_CASE != failed-backup ]] || return 1
    echo 'database backup'
}
apt-cache() {
    version=8.4.13-1ubuntu24.04
    origin=https://repo.mysql.com/apt/ubuntu/
    component=mysql-8.4-lts
    [[ $TEST_CASE != wrong-version ]] || version=9.7.1-1ubuntu24.04
    [[ $TEST_CASE != wrong-origin ]] || origin=https://example.com/ubuntu/
    [[ $TEST_CASE != wrong-component ]] || component=mysql-innovation
    if [[ $1 == policy ]]; then
        echo "Candidate: $version"
    else
        echo "$2 | $version | $origin noble/$component amd64 Packages"
    fi
}
curl() { echo key > "${@: -1}"; }
gpg() {
    if [[ $* == *--show-keys* ]]; then
        echo 'pub:-:4096:1:KEY:'
        if [[ $TEST_CASE == bad-key ]]; then
            echo 'fpr:::::::::UNTRUSTED:'
        else
            echo 'fpr:::::::::BCA43417C3B485DD128EC6D4B7B3B788A8D3785C:'
        fi
    else
        cp "${@: -1}" "$4"
    fi
}
systemctl() { echo "systemctl $*" >> "$TEST_ROOT/actions"; }

[[ $1 == -c && $2 == '{main}' ]]
shift 2
printf 'ctl %s\n' "$*" >> '{events}'
case $1 in
    reread)
        [[ ! -e '{work}/reread-error' ]] || exit 2
        ;;
    update)
        [[ $# == 2 && $2 == infra-laravel-site-* ]]
        [[ ! -e '{work}/update-error' ]] || exit 2
        ;;
    status)
        group=${2%:*}
        if [[ -e '{work}/health-error' ]]; then
            echo "$group:worker FATAL exited too quickly"
            exit 3
        fi
        count=$(sed -n 's/^numprocs=//p' '{config_directory}/'"$group.conf")
        for ((number=0; number<count; number++)); do
            printf '%s:%s_%02d RUNNING pid 123, uptime 0:00:10\n' "$group" "$group" "$number"
        done
        ;;
    *) exit 98 ;;
esac

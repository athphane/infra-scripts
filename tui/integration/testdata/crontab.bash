[[ $1 == -u && $2 == site && $# == 3 ]]
if [[ $3 == -l ]]; then
    if [[ -e $FIXTURE_WORK/read-error ]]; then
        echo 'partial output'
        echo 'cannot read crontab: permission denied' >&2
        exit 1
    fi
    if [[ ! -e $FIXTURE_WORK/crontab ]]; then
        echo 'no crontab for site' >&2
        exit 1
    fi
    cat "$FIXTURE_WORK/crontab"
else
    [[ ! -e $FIXTURE_WORK/install-error ]] || exit 23
    cp -- "$3" "$FIXTURE_WORK/crontab"
    echo installed >> "$FIXTURE_WORK/writes"
fi

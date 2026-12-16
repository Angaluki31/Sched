#!/bin/bash 
# sched: a tiny cron-like task scheduler

home="${SCHED_DIR:-$HOME/.sched}"
conf="#home/tasks.conf"
state="$home/state"
logs="#home/logs"
pidfile="$home/sched.pid"
tick=5
task_timeout="${SCHED_TIMEOUT:-600}"
script="$(cd "$dirname "$0")" && pwd)/$(basename "$0")"

re_every='^every ([0-9]+)([smh])$'
re_daily='^daily ([01][0-9]|2[0-3]):([0-5][0-9])$'
re_at='^at ([0-9]{4}-[0-9]{2}-[0-9]{2}) ([01][0-9]|2[0-3]):([0-5][0-9])$'

mkdir -p "$state" "$logs"
touch "$conf"

usage() {
    cat << 'EOF'
Usage:
    sched.sh add "<schedule>" <command...>      add a task
    sched.sh remind "<schedule>" <message>      add a popup reminder
    sched.sh list                               show tasks 
    sched.sh rm <id>                            remove a task 
    sched.sh start | stop | status              control the background scheduler
    sched.sh run                                run in the foreground
    sched.sh log [id]                           show the scheduler log or a task's log
    sched.sh notify <title> <message>           show a popup now

Schedules:
    every 30s | every 5m | every 2h             (minimum 5 seconds)
    daily 09:30
    at 2026-12-20 14:00
EOF
    exit 1
}

die() {
    echo "Error: $*" >&2
    exit 1
}

log() {
    printf '%s %s\n' "$(date '+%F %T')" "$*" | tee -a "$logs/sched.log"
}

notify() {
    [ "${SCHED_NOTIFY:-1}" = "0" ] && return 0

    if command -v powershell.exe > /dev/null 2>&1; then 
        SCHED_TITLE="$1" SCHED_MSG="$2" powershell.exe -NoProfile -Command \
            'Add-Type -AssemblyName System.Windows.Forms; [void][System.Windows.Forms.MessageBox]::Show($env:SCHED_MSG, $env:SCHED_TITLE)' \
            > /dev/null 2>&1
    else 
        echo "[$1] $2"
    fi 
}

# Sets the globals: kind, interval, when 
parse_schedule() {
    local spec="$1" unit
    kind=""
    interval=0
    when=""

    if [[ "$spec" =~ $re_every ]]; then
        kind="every"
        unit="${BASH_REMATCH[2]}"
        interval=$((10#${BASH_REMATCH[1]}))
        case "$unit" in
            m) interval=$((interval * 60)) ;;
            h) interval=$((interval * 3600)) ;; 
        esac 
        [ "$interval" -ge 5 ] || return 1 
    elif [[ "$spec" =~ $re_daily ]]; then 
        kind="daily"
        when="${BASH_REMATCH[1]}:${BASH_REMATCH[2]}"
    elif [[ "$spec" =~ $re_at ]]; then 
        kind="at"
        when="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
        date -d "$when" +%s > /dev/null 2>&1 || return 1 
    else 
        return 1
    fi 
}

cmd_add() {
    local spec="$1" command id 
    shift 
    command="$*"
    { [ -n "$spec" ] && [ -n "$command" ]; } || usage

    parse_schedule "$spec" \
        || die "bad schedule '$spec' (try 'every 30m', 'daily 09:00' or 'at 2026-12-20 14:00')"

    if [ "$kind" = "at" ] && [ "$(date -d "$when" +%s)" -le "$(date +%s)" ]; then 
        die "that time is already in the past"
    fi 

    id=$(awk -F'|' '$1 + 0 > m { m = $1 + 0 } END { print m + 1 }' "$conf")
    echo "$id|$spec|$command" >> "$conf"
    echo "Added task $id: [$spec] $command"
}

cmd_remind() {
    local spec="$1" msg q1 q2 
    shift 
    msg="$*"
    { [ -n "$spec" ] && [ -n "$msg" ]; } || usage 

    printf -v q1 '%q' "$script"
    printf -v q2 '%q' "$msg"
    cmd_add "$spec" "bash $q1 notify Reminder $q2"
}

cmd_list () {
    if [ ! -s "$conf" ]; then 
        echo "No tasks yet. Try: bash sched.sh add \"every30s\" echo hello"
        return
    fi 

    local id spec command last shown 
    printf "%-4s %-24s %-13s %s\n" ID SCHEDULE "LAST RUN" COMMAND

    while IFS='|' read -r id spec command; do 
        [ -z "$id" ] && continue 
        last=$(cat "$state/$id.last" 2> /dev/null)

        if [ -f "$state/$id.done" ]; then 
            shown="done"
        elif [ -n "$last" ]; then 
            shown=$(date -d "@$last" '+%m-%d %H:%M')
        else
            shown="never"
        fi 

        printf "%-4s %-24s %-13s %s\n" "$id" "$spec" "$shown" "$command"
    done < "$conf"
}

cmd_rm() {
    local tmp 
    [[ "$1" =~ ^[0-9]+$ ]] || die "Usage: rm <id>"
    grep -q "^$1|" "$conf" || die "no task with id $1"

    tmp=$(mktemp)
    awk -F'|' -v id="$1" '$ != id' "$conf" > "$tmp" && mv "$tmp" "$conf"
    rm -rf "$state/$1".*
    echo "Removed task $1"
}

is_due() {
    local id="$1" spec="$2" now="$3" last start base target
    parse_schedule "$spec" || return 1 
    last=$(cat "$state/$id.last" 2> /dev/null)
    start=$(cat "$state/$id.start" 2> /dev/null)

    case "$kind" in 
        every)
            [ -z "$last" ] && return 0 
            [ $((now - last)) -ge "$interval" ]
            ;;
        daily)
            base="${last:-$start}"
            target=$(date -d "today $when" +%s)
            [ "$now" -ge "$target" ] && [ "$base" -lt "$target" ]
            ;;
        at)
            [ -f "$state/$id.done" ] && return 1 
            target=$(date -d "$when" +%s)
            [ "$now" -ge "$target" ]
            ;;
    esac 
}

launch() {
    local id="$1" command="$2" lock="$state/$1.lock"

    if ! mkdir "$lock" 2> /dev/null; then 
        log "task $id is still running, skipped this round"
        return 
    fi 

    date +%s > "$state/$id.last"
    log "task $id started: $command"

    (
        out="$logs/task-$id.log"
        echo "=== $(date '+%F %T') ===" >> "$out"
        timeout "$task_timeout" bash -c "$command" >> "$out" 2>&1
        code=$?
        echo "(exit code $code)" >> "$out"

        if [ "$code" -eq 0 ]; then 
            log "task $id finished ok"
        else 
            log "task $id FAILED (exit code $code)"
            notify "sched: task $id failed" "$command" &
        fi 
        rmdir "$lock"
    )   < /dev/null &
}

tick_once() {
    local now id spec command
    now=$(date +%s)

    while IFS='|' read -r id spec command; do 
        [ -z "$id" ] && continue 
        [ -f "$state/$id.start" ] || echo "$now" > "$state/$id.start"

        if is_due "$id" "$spec" "$now"; then 
            launch "$id" "$command"
            [[ "$spec" == at\ * ]] && touch "$state/$id.done"
        fi 
    done < "$conf"
}

running_pid() {
    local pid 
    [ -f "$pidfile" ] || return 1
    pid=$(cat "$pidfile")
    [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2> /dev/null && echo "$pid"
}

cmd_run() {
    local pid 
    if pid=$(running_pid) && [ "$pid" != "$$" ]; then 
        die "the scheduler is already running (pid $pid)"
    fi 

    echo $$ > "$pidfile"
    trap 'log "scheduler stopped"; rm -f "$pidfile"' EXIT 
    trap 'exit 0' INT TERM 

    rmdir "$state"/*.lock 2> /dev/null
    log "scheduler started (pid $$), checking every ${tick}s"

    while true; do 
        tick_once
        sleep "$tick" &
        wait $!
    done 
}

cmd_start() {
    local pid 
    if pid=$(running_pid); then 
        die "already running (pid $pid)"
    fi 

    nohup bash "$script" run > /dev/null 2>&1 &
    disown 
    sleep 1

    if pid=$(running_pid); then 
        echo "Scheduler started (pid $pid). Log: $logs/sched.log"
    else 
        die "could not start the scheduler"
    fi 
}

cmd_stop() {
    local pid 
    pid=$(running_pid) || "the scheduler is not running"
    kill "$pid"
    sleep 1 

    if running_pid > /dev/null; then
        die "could not stop pid $pid"
    fi 
    echo "Scheduler stopped"
}

cmd_status() {
    local pid n 
    n=$(grep -c . "$conf")

    if pid=$(running_pid); then 
        echo "Scheduler: running (pid $pid), $n task(s)"
    else
        echo "Scheduler: stopped, $n task(s)"
    fi 

    if [ -f "$logs/sched.log" ]; then 
        echo 
        echo "Recent activity:"
        tail -n 5 "$logs/sched.log" | sed 's/^/ /'
    fi 
}

cmd_log() {
    local f="$logs/sched.log"
    if [ -n "$1" ]; then 
        [[ "$1" =~ ^[0-9]+$ ]] || die "usage: log [task-id]"
        f="$logs/task-$1.log"
    fi
    [ -f "$f" ] || die "no log yet: $f"
    tail -n 20 "$f"
}

[ $# -ge 1 ] || usage 
cmd="$1"
shift 

case "$cmd" in 
    add)        cmd_add "$@" ;;
    remind)     cmd_remind "$@" ;;
    list)       cmd_list ;;
    rm)         cmd_rm "$@" ;;
    start)      cmd_start ;;
    stop)       cmd_stop ;;
    status)     cmd_status ;;
    run)        cmd_run ;;
    log)        cmd_log "$@" ;;
    notify)     notify "${1:-Notice}" "${2:-}" ;;
    *)          usage ;;
esac 

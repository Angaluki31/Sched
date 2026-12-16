# sched

A tiny cron-like task scheduler written in Bash. It runs commands on a schedule in the background, keeps logs, and shows a Windows popup when a task fails or a reminder is due.

## Usage

```bash 
bash sched.sh add "every 30m" bash backup.sh my-docs
bash sched.sh add "daily 09:00" bash deadlines.sh list
bash sched.sh add "at 2026-12-20 14:00" echo "exam day"
bash sched.sh remind "daily 08:00" Check your deadlines
bash sched.sh list 
bash sched.sh start         # run in the background
bash sched.sh status 
bash sched.sh log 1         # output of task 1 
bash sched.sh stop
bash sched.sh rm 1
``` 

## Schedules 

| Schedule | Meaning |
|----------|---------|
| `every 30s`, `every 5m`, `every 2h` | Repeat at a fixed interval (minimum 5 seconds) |
| `daily 09:30` | Once a day at that time |
| `at 2026-12-20 14:00` | Once, at that date and time |

## How it works

- A background process wakes every 5 seconds and checks which tasks are due
- `tasks.conf` is re-read every cycle, so changes apply without a restart
- A lock directory per task prevents overlapping runs
- Each task runs in a fresh shell with a time limit (default 10 minutes) 
- State and logs are kept in `~/.sched` (set `SCHED_DIR` to change it)
- Set `SCHED_NOTIFY=0` to turn popups off

## Limitations which will be improved

- Runs only while the computer is on; restart it with `start` after a reboot
- Resolution is about 5 seconds
- Only trusted commands should be added, since they run as shell commands

## Requirements 

Bash (Git Bash on Windows). Popups use PowerShell.
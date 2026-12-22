#!/system/bin/sh
# unfreeze.sh — SIGCONT every T/t (signal-stopped) process.
# Run as root: a shell user cannot signal system or app processes.
ps -A -o PID,S,NAME 2>/dev/null | while read -r pid st name; do
    case "$st" in
        T|t) kill -18 "$pid" 2>/dev/null && echo "CONT $pid $name" ;;
    esac
done
# shellcheck disable=SC2009  # pgrep cannot select by process state
echo "=== remaining stopped: $(ps -A -o PID,S,NAME 2>/dev/null | grep -cE ' [Tt] ') ==="

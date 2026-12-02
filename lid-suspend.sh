#!/bin/sh
# Suspend on ACPI lid close.
#
# Workaround for systems where logind does not receive ACPI lid events
# (closing the lid does nothing on a clean Ubuntu install).
# Polls /proc/acpi/button/lid/*/state once per second and calls
# `systemctl suspend` when the lid changes to "closed".
set -u

LID_STATE=""
for f in /proc/acpi/button/lid/*/state; do
    if [ -r "$f" ]; then
        LID_STATE="$f"
        break
    fi
done

if [ -z "$LID_STATE" ]; then
    logger -t lid-suspend "no ACPI lid state found; exiting"
    exit 0
fi

logger -t lid-suspend "using $LID_STATE"

lid_state=""
while :; do
    current_state=$(awk '{print $2}' "$LID_STATE" 2>/dev/null || true)
    if [ -n "$current_state" ] && [ "$lid_state" != "$current_state" ]; then
        lid_state="$current_state"
        logger -t lid-suspend "lid state: $lid_state"
        if [ "$lid_state" = "closed" ]; then
            logger -t lid-suspend "lid closed, suspending"
            systemctl suspend || logger -t lid-suspend "suspend request failed"
        fi
    fi
    sleep 1
done

#!/bin/sh
set -eu

uid=$(id -u)
if [ "$uid" = 0 ]; then
    echo 'Run make as your login user. Only the system files need sudo.' >&2
    exit 1
fi

gui=gui/$uid
agents=$HOME/Library/LaunchAgents
power=/Library/LaunchDaemons/local.lidguard.power.plist
bin=/Library/PrivilegedHelperTools
cycle=/Library/LaunchDaemons/local.lidguard.cycle.plist

disable_sleep() {
    if launchctl print system/local.lidguard.cycle >/dev/null 2>&1; then
        sudo launchctl bootout system/local.lidguard.cycle
    fi
    sudo rm -f "$cycle" "$bin/local.lidguard.cycle"
}

case "$1" in
enable-sleep)
    test ! -e "$cycle" && test ! -e "$bin/local.lidguard.cycle" || exit 1
    for job in system/local.lidguard.power "$gui/local.lidguard.display" "$gui/local.lidguard.input"; do
        launchctl print "$job" | grep -q 'state = running' || exit 1
    done
    ./panel check
    ./input status | grep 'inputClosed=0'
    sudo ./cycle check
    sudo install -o root -g wheel -m 755 cycle "$bin/local.lidguard.cycle"
    sudo install -o root -g wheel -m 644 local.lidguard.cycle.plist "$cycle"
    sudo launchctl bootstrap system "$cycle" || { disable_sleep; exit 1; }
    ;;
disable-sleep) disable_sleep ;;
install)
    if [ -e "$power" ]; then
        echo 'LidGuard is already installed.' >&2
        exit 1
    fi
    launchctl print "$gui" >/dev/null
    ./input status
    if ! ./panel check; then
        echo 'Expected an open hinge and a closed lid signal.' >&2
        exit 1
    fi
    mkdir -p "$agents"
    sudo mkdir -p "$bin"
    for tool in panel input; do
        sudo install -o root -g wheel -m 755 "$tool" "$bin/local.lidguard.$tool"
    done
    sudo install -o root -g wheel -m 644 local.lidguard.power.plist "$power"
    sudo launchctl bootstrap system "$power"
    for job in display input; do
        file=local.lidguard.$job.plist
        install -m 644 "$file" "$agents/$file"
        launchctl bootstrap "$gui" "$agents/$file"
    done
    ;;
uninstall)
    test -f "$bin/local.lidguard.panel" || exit 1
    sudo -v
    disable_sleep
    for job in display input; do
        if launchctl print "$gui/local.lidguard.$job" >/dev/null 2>&1; then
            launchctl bootout "$gui/local.lidguard.$job"
        fi
        rm -f "$agents/local.lidguard.$job.plist"
    done
    if sudo launchctl print system/local.lidguard.power >/dev/null 2>&1; then
        sudo launchctl bootout system/local.lidguard.power
    fi
    sudo rm -f "$power" "$bin/local.lidguard.panel" "$bin/local.lidguard.input"
    sudo pmset -a disablesleep 0
    ;;
*) exit 2 ;;
esac

#!/bin/bash
# Shared apt helper, sourced by 02-prep20.sh and 05-prep22.sh.
#
# Why a pin and not just a hold:
#   apt-mark hold stops `dist-upgrade` from touching a package, but
#   python-apt's is_upgradable() ignores hold, and do-release-upgrade refuses
#   while ANY package has a newer candidate -- held ones included. Pinning the
#   installed version at priority 1001 makes the candidate equal the installed
#   version, so the upgrader no longer sees the package as upgradable.
#
# apt's preferences format has NO comment syntax: a "//" or "#" line makes the
# file unparsable ("Invalid record ... no Package header"), and then EVERY apt
# command fails. Write stanzas only.
freeze_held_packages() {
    local pin=/etc/apt/preferences.d/pin-jetson-holds
    local tmpf=/etc/apt/preferences.d/.pin-jetson-holds.new
    local freeze_list p inst cand

    freeze_list=$(
        for p in $(apt-mark showhold); do
            inst=$(dpkg-query -W -f='${Version}' "$p" 2>/dev/null) || continue
            cand=$(apt-cache policy "$p" 2>/dev/null | awk '/Candidate:/{print $2; exit}')
            [ -n "$cand" ] && [ "$cand" != "$inst" ] && echo "$p $inst"
        done
    )

    if [ -z "$freeze_list" ]; then
        echo "no held package needs a version pin"
        # still prove apt reads its config (a stale bad prefs file breaks all of apt)
        if ! apt-cache policy >/dev/null 2>&1; then
            echo "FAILED: apt cannot read its configuration; refusing to continue"
            apt-cache policy 2>&1 | head -3
            return 1
        fi
        return 0
    fi

    echo "### freezing held packages that look upgradable:"
    echo "$freeze_list"
    printf '%s\n' "$freeze_list" | while read -r pkg ver; do
        printf 'Package: %s\nPin: version %s\nPin-Priority: 1001\n\n' "$pkg" "$ver"
    done > "$tmpf"
    mv -f "$tmpf" "$pin"
    echo "### wrote $pin"

    # prove it parses before continuing: an unparsable file kills all of apt
    if ! apt-cache policy >/dev/null 2>&1; then
        echo "FAILED: preferences file does not parse; removing it"
        rm -f "$pin"
        return 1
    fi
    return 0
}

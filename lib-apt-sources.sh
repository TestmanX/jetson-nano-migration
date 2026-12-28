#!/bin/bash
# Shared apt-source hygiene for release hops, sourced by 02-prep20.sh and
# 06-upgrade22.sh.
#
# apt/python-apt REJECT file names in sources.list.d that do not end in .list
# or .sources; a backup like "foo.list.pre20" placed next to the original makes
# do-release-upgrade abort with:
#   apt_pkg.Error: W:Ignoring file '*.list.pre20' ... invalid filename
# so backups live in /var/backups/jetson-sources, never inside sources.list.d.
disable_third_party_sources() {
    local suffix=${1:?backup suffix required (pre20 / pre22)}
    local backup=/var/backups/jetson-sources
    local f base

    mkdir -p "$backup"
    for f in /etc/apt/sources.list.d/*; do
        [ -f "$f" ] || continue
        case "$f" in
            *.list|*.sources) ;;
            *) mv -f "$f" "$backup/" && echo "moved out of sources.list.d: $(basename "$f")" ;;
        esac
    done
    for f in /etc/apt/sources.list.d/*.list; do
        [ -f "$f" ] || continue
        base=$(basename "$f")
        [ -f "$backup/$base.$suffix" ] || cp "$f" "$backup/$base.$suffix"
        sed -i -E 's/^deb(-src)? /# deb\1 /' "$f"
    done
}

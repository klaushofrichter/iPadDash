# Sourced by deploy.sh and the ipad-screenshots skill: turns an iPad name into
# the UDIDs of the matching iPads, one per line, over USB or Wi-Fi.
#   silver | black   the iPad with that color (both are iPad Airs, told apart
#                    by the front color the iPad reports)
#   all              every reachable iPad
#   <UDID prefix>    that iPad
#   (empty)          the only reachable iPad; an error if there are several
#
# Wi-Fi needs "Show this iPad when on Wi-Fi" (Finder, set once over USB) and the
# Mac on the same network. USB is used when an iPad is on both.

# "-n" for an iPad reachable only over Wi-Fi, nothing for one on USB; pass it,
# unquoted, to the libimobiledevice tools: ideviceinstaller $(ipad_link "$u") -u "$u"
ipad_link() {
    idevice_id -l | grep -qx "$1" || printf '%s' -n
}

# One value the device reports about itself: ipad_info UDID DeviceColor
ipad_info() {
    ideviceinfo $(ipad_link "$1") -u "$1" -k "$2" 2>/dev/null
}

ipad_color() {
    case $(ipad_info "$1" DeviceColor) in
        '#e1e4e3') echo silver ;;
        '#3b3b3c') echo black ;;
        *) echo unknown ;;
    esac
}

# Other devices (an iPhone on Wi-Fi) are left out. A device that doesn't answer is
# asked once more, then left out with a warning.
is_ipad() {
    class=$(ipad_info "$1" DeviceClass) || class=$(ipad_info "$1" DeviceClass) ||
        { echo "warning: $1 doesn't answer; left out" >&2; return 1; }
    [ "$class" = iPad ]
}

# The colors of our iPads that are not among these UDIDs, for "all".
missing_ipads() {
    colors=$(for u in "$@"; do ipad_color "$u"; done)
    for color in silver black; do
        echo "$colors" | grep -qx "$color" || echo "$color"
    done
}

select_ipads() {
    connected=$( (idevice_id -l; idevice_id -n) | sort -u | while read -r u; do if is_ipad "$u"; then echo "$u"; fi; done)
    [ -n "$connected" ] || { echo "error: no iPad connected over USB or Wi-Fi" >&2; return 1; }
    if [ -z "${1:-}" ] && [ "$(echo "$connected" | wc -l)" -gt 1 ]; then
        echo "error: several iPads connected; name one (silver, black or all):" >&2
        for u in $connected; do echo "  $(ipad_color "$u")  $u" >&2; done
        return 1
    fi
    found=""
    for u in $connected; do
        case ${1:-all} in
            all) found="$found $u" ;;
            silver | black) [ "$(ipad_color "$u")" = "$1" ] && found="$found $u" ;;
            *) case $u in "$1"*) found="$found $u" ;; esac ;;
        esac
    done
    [ -n "$found" ] || { echo "error: no connected iPad matches '$1'" >&2; return 1; }
    for u in $found; do echo "$u"; done
}

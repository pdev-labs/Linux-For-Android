#!/bin/sh
# Guest-side helper for `lfa display`.
#
# Runs inside a Linux guest (DISPLAY=:1, shared /tmp) and updates the
# per-user Xft DPI, XFCE xsettings/panel, LXQt panel, cursor size and the
# optional window/GTK theme for the requested profile.  It never calls
# Android tools and never needs root.
#
# Actions:
#   detect                 print geometry and suggested profile
#   apply [PROFILE] [DPI]  apply phone|desktop|auto (DPI 0/empty = automatic)
#   watch                  re-apply auto whenever the X geometry changes
#   status                 print the stored profile and live geometry

CONF="$HOME/.config/lfa-display.conf"
XRES="$HOME/.Xresources"
MANAGER="none"

cfg_get() {
    [ -r "$CONF" ] || return 0
    sed -n "s/^$1=//p" "$CONF" 2>/dev/null | tail -n 1
}

cfg_save() { # $1=profile, $2=resolved, $3=dpi, $4=geometry
    mkdir -p "$(dirname "$CONF")" 2>/dev/null || true
    {
        printf 'PROFILE=%s\n' "$1"
        printf 'RESOLVED=%s\n' "$2"
        printf 'DPI=%s\n' "$3"
        printf 'GEOMETRY=%s\n' "$4"
    } > "$CONF.lfa-tmp.$$" && mv -f "$CONF.lfa-tmp.$$" "$CONF"
}

detect_geometry() {
    _g=""
    if [ -n "${DISPLAY:-}" ] && command -v xdpyinfo >/dev/null 2>&1; then
        _g="$(xdpyinfo 2>/dev/null | awk '/dimensions:[[:space:]]*[0-9]+x[0-9]+/ {print $2; exit}')"
    fi
    if [ -z "$_g" ] && [ -n "${DISPLAY:-}" ] && command -v xrandr >/dev/null 2>&1; then
        _g="$(xrandr --current 2>/dev/null | awk '/\*/ {print $1; exit}')"
        case "$_g" in *+*) _g="${_g%%+*}" ;; esac
    fi
    printf '%s\n' "$_g"
}

current_dpi() {
    _cur=""
    if [ -n "${DISPLAY:-}" ] && command -v xrdb >/dev/null 2>&1; then
        _cur="$(xrdb -query 2>/dev/null | awk '/^Xft\.dpi:/ {print $2; exit}')"
    fi
    if [ -z "$_cur" ] && command -v xfconf-query >/dev/null 2>&1 && [ -n "${DISPLAY:-}" ]; then
        _cur="$(xfconf-query -c xsettings -p /Xft/DPI 2>/dev/null | awk '{print int($1/1024)}')"
    fi
    printf '%s\n' "${_cur:-0}"
}

suggest_profile() { # $1 = WxH
    _w="${1%x*}"
    _h="${1#*x}"
    case "$_w$_h" in ''|*[!0-9]*) echo phone; return 0 ;; esac
    if [ "$_w" -ge 1366 ] || [ "$_h" -ge 900 ]; then
        echo desktop
    else
        echo phone
    fi
}

dpi_for() { # $1=resolved profile, $2=geometry, $3=forced dpi (0/empty = auto)
    if [ -n "${3:-}" ] && [ "$3" != "0" ]; then
        printf '%s\n' "$3"
        return 0
    fi
    if [ "$1" = "phone" ]; then
        echo 192
        return 0
    fi
    _h="${2#*x}"
    case "$_h" in ''|*[!0-9]*) _h=1080 ;; esac
    if [ "$_h" -ge 2000 ]; then
        echo 144
    elif [ "$_h" -ge 1400 ]; then
        echo 120
    else
        echo 110
    fi
}

write_xresources() { # $1=dpi, $2=cursor
    mkdir -p "$(dirname "$XRES")" 2>/dev/null || true
    _tmp="$XRES.lfa-tmp.$$"
    {
        if [ -r "$XRES" ]; then
            awk '
                /^! >>> LFA display profile/ { skip=1; next }
                /^! <<< LFA display profile/ { skip=0; next }
                !skip { print }
            ' "$XRES"
        fi
        printf '! >>> LFA display profile (managed by lfa display)\n'
        printf 'Xft.dpi: %s\n' "$1"
        printf 'Xft.antialias: 1\n'
        printf 'Xft.hinting: 1\n'
        printf 'Xft.rgba: rgb\n'
        printf 'Xcursor.size: %s\n' "$2"
        printf '! <<< LFA display profile\n'
    } > "$_tmp" && mv -f "$_tmp" "$XRES"
}

xres_detect_manager() {
    if [ -n "${XDG_CURRENT_DESKTOP:-}" ]; then
        case "$XDG_CURRENT_DESKTOP" in
            *XFCE*) MANAGER="xfce"; return 0 ;;
            *LXQt*) MANAGER="lxqt"; return 0 ;;
            *LXDE*) MANAGER="lxde"; return 0 ;;
            *MATE*) MANAGER="mate"; return 0 ;;
        esac
    fi
    if command -v xfconf-query >/dev/null 2>&1 && \
       xfconf-query -c xfce4-panel -l >/dev/null 2>&1; then
        MANAGER="xfce"
    elif [ -f "$HOME/.config/lxqt/lxqt.conf" ] || \
         [ -f "$HOME/.config/lxqt/panel.conf" ]; then
        MANAGER="lxqt"
    elif command -v lxpanel >/dev/null 2>&1; then
        MANAGER="lxde"
    elif command -v mate-panel >/dev/null 2>&1; then
        MANAGER="mate"
    fi
}

pick_theme() { # $1 = profile; prints a theme that has an xfwm4 component
    _cand=""
    if [ "$1" = "phone" ]; then
        _cand="Adwaita Default"
    else
        _cand="Default Adwaita"
    fi
    for _t in $_cand; do
        if [ -d "/usr/share/themes/$_t/xfwm4" ] || \
           [ -d "$HOME/.themes/$_t/xfwm4" ]; then
            printf '%s\n' "$_t"
            return 0
        fi
    done
    return 1
}

apply_xfce() { # $1=profile, $2=dpi, $3=cursor, $4=font_pt, $5=panel, $6=icon, $7=theme
    if ! command -v xfconf-query >/dev/null 2>&1; then
        return 0
    fi
    xfconf-query -c xsettings -p /Xft/DPI -s $(( $2 * 1024 )) 2>/dev/null || true
    xfconf-query -c xsettings -p /Gtk/CursorThemeSize -s "$3" 2>/dev/null || true
    xfconf-query -c xsettings -p /Gtk/FontName -s "Sans $4" 2>/dev/null || true
    xfconf-query -c xfwm4 -p /general/title_font -s "Sans Bold $4" 2>/dev/null || true
    if [ -n "$7" ]; then
        xfconf-query -c xfwm4 -p /general/theme -s "$7" 2>/dev/null || true
        if [ -d "/usr/share/themes/$7/gtk-3.0" ] || \
           [ -d "$HOME/.themes/$7/gtk-3.0" ]; then
            xfconf-query -c xsettings -p /Net/ThemeName -s "$7" 2>/dev/null || true
            xfconf-query -c xsettings -p /Gtk/ThemeName -s "$7" 2>/dev/null || true
        fi
    fi
    xfconf-query -c xfce4-panel -p /panels/panel-1/size -s "$5" 2>/dev/null || true
    xfconf-query -c xfce4-panel -p /panels/panel-1/icon-size -s "$6" 2>/dev/null || true
    # Multi-panel layouts: adjust every panel property that already exists.
    _props="$(xfconf-query -c xfce4-panel -l 2>/dev/null | grep -E '^/panels/panel-[0-9]+/(size|icon-size)$' || true)"
    if [ -n "$_props" ]; then
        printf '%s\n' "$_props" | while IFS= read -r _p; do
            [ -n "$_p" ] || continue
            case "$_p" in
                */size) xfconf-query -c xfce4-panel -p "$_p" -s "$5" 2>/dev/null || true ;;
                */icon-size) xfconf-query -c xfce4-panel -p "$_p" -s "$6" 2>/dev/null || true ;;
            esac
        done
    fi
}

apply_lxqt() { # $1=dpi, $2=font_pt, $3=panel, $4=icon, $5=theme, $6=cursor
    _lq="$HOME/.config/lxqt"
    mkdir -p "$_lq" 2>/dev/null || true
    if [ -f "$_lq/panel.conf" ]; then
        sed -i -E "s/^([[:space:]]*size[[:space:]]*=).*/\1$3/" "$_lq/panel.conf" 2>/dev/null || true
        sed -i -E "s/^([[:space:]]*iconSize[[:space:]]*=).*/\1$4/" "$_lq/panel.conf" 2>/dev/null || true
    fi
    if [ -f "$_lq/lxqt.conf" ]; then
        if grep -q '^\[Qt\]' "$_lq/lxqt.conf" 2>/dev/null; then
            FONT_PT="$2" awk '
                /^\[/ { sec=$0 }
                sec == "[Qt]" && /^[[:space:]]*font[[:space:]]*=/ {
                    print "font=\"Sans," ENVIRON["FONT_PT"] ",-1,5,50,0,0,0,0,0\""
                    next
                }
                { print }
            ' "$_lq/lxqt.conf" > "$_lq/lxqt.conf.lfa-tmp.$$" && \
                mv -f "$_lq/lxqt.conf.lfa-tmp.$$" "$_lq/lxqt.conf" 2>/dev/null || true
        fi
    fi
    # Qt reads these in the next LXQt session; they apply live to Qt apps
    # started from a shell with the same variables.
    mkdir -p "$HOME/.config/environment.d" 2>/dev/null || true
    {
        printf 'QT_FONT_DPI=%s\n' "$1"
        printf 'XCURSOR_SIZE=%s\n' "$6"
    } > "$HOME/.config/environment.d/90-lfa-display.conf" 2>/dev/null || true
}

apply_profile() { # $1=requested profile, $2=forced dpi
    _req="${1:-$(cfg_get PROFILE)}"
    [ -n "$_req" ] || _req=auto
    _forced="${2:-}"
    [ -n "$_forced" ] || _forced="$(cfg_get FORCED_DPI)"
    case "$_forced" in ''|*[!0-9]*) _forced=0 ;; esac
    [ "$_forced" -ge 72 ] && [ "$_forced" -le 384 ] || _forced=0
    _geom="$(detect_geometry)"
    _resolved="$_req"
    if [ "$_req" = "auto" ]; then
        if [ -n "$_geom" ]; then
            _resolved="$(suggest_profile "$_geom")"
        else
            _resolved="phone"
        fi
    fi
    case "$_resolved" in phone|desktop) ;; *) _resolved="phone" ;; esac
    _dpi="$(dpi_for "$_resolved" "$_geom" "$_forced")"
    if [ "$_resolved" = "phone" ]; then
        _cursor=32; _font=11; _panel=40; _icon=32
    else
        _cursor=24; _font=9; _panel=30; _icon=20
    fi
    _theme="$(pick_theme "$_resolved" 2>/dev/null || true)"

    write_xresources "$_dpi" "$_cursor"
    xres_detect_manager
    case "$MANAGER" in
        xfce) apply_xfce "$_resolved" "$_dpi" "$_cursor" "$_font" "$_panel" "$_icon" "$_theme" ;;
        lxqt) apply_lxqt "$_dpi" "$_font" "$_panel" "$_icon" "$_theme" "$_cursor" ;;
        lxde|mate) : ;;
        *) : ;;
    esac
    cfg_save "$_req" "$_resolved" "$_dpi" "$_geom"
    # Keep FORCED_DPI across profile switches.
    if [ "$_forced" -gt 0 ]; then
        printf 'FORCED_DPI=%s\n' "$_forced" >> "$CONF"
    fi

    _applied="no-display"
    if [ -n "${DISPLAY:-}" ] && command -v xrdb >/dev/null 2>&1 && \
       xrdb -merge "$XRES" >/dev/null 2>&1; then
        _applied="yes"
    fi
    printf 'geometry=%s\n' "${_geom:-none}"
    printf 'profile=%s\n' "$_resolved"
    printf 'requested=%s\n' "$_req"
    printf 'dpi=%s\n' "$_dpi"
    printf 'cursor=%s\n' "$_cursor"
    printf 'manager=%s\n' "$MANAGER"
    printf 'theme=%s\n' "${_theme:-unchanged}"
    printf 'applied=%s\n' "$_applied"
}

watch_loop() {
    _last=""
    trap 'exit 0' TERM INT HUP
    while :; do
        _p="$(cfg_get PROFILE)"
        if [ -n "$_p" ] && [ "$_p" != "auto" ]; then
            exit 0
        fi
        _g="$(detect_geometry)"
        if [ -n "$_g" ] && [ "$_g" != "$_last" ]; then
            _last="$_g"
            apply_profile auto "" >/dev/null 2>&1 || true
        fi
        sleep 2
    done
}

detect_out() {
    _g="$(detect_geometry)"
    if [ "${LFA_DISPLAY_JSON:-0}" = "1" ]; then
        if [ -n "$_g" ]; then
            printf '{"geometry":"%s","suggested":"%s","current_dpi":%s}\n' \
                "$_g" "$(suggest_profile "$_g")" "$(current_dpi)"
        else
            printf '{"geometry":"none","suggested":"%s","current_dpi":0}\n' \
                "$(cfg_get RESOLVED)"
        fi
        return 0
    fi
    if [ -n "$_g" ]; then
        printf 'geometry=%s\n' "$_g"
        printf 'suggested=%s\n' "$(suggest_profile "$_g")"
        printf 'current_dpi=%s\n' "$(current_dpi)"
    else
        printf 'geometry=none\n'
        printf 'suggested=%s\n' "$(cfg_get RESOLVED)"
        printf 'current_dpi=0\n'
    fi
}

status_out() {
    printf 'stored_profile=%s\n' "$(cfg_get PROFILE)"
    printf 'stored_resolved=%s\n' "$(cfg_get RESOLVED)"
    printf 'stored_dpi=%s\n' "$(cfg_get DPI)"
    printf 'stored_geometry=%s\n' "$(cfg_get GEOMETRY)"
    detect_out
}

ACTION="${1:-detect}"
shift 2>/dev/null || true
case "$ACTION" in
    detect) detect_out ;;
    apply) apply_profile "${1:-}" "${2:-}" ;;
    watch) watch_loop ;;
    status) status_out ;;
    *) echo "lfa-display-guest: unknown action $ACTION" >&2; exit 2 ;;
esac

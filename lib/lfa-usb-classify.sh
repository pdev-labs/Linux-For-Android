#!/bin/bash
# USB device classification for `lfa usb detect` and `lfa usb run`.
#
# The list of devices and their descriptors already exists in the USB bridge
# directory: devices.tsv is built from Android's sysfs (no permission dialog)
# and scan-*.json / the cache hold full descriptors once `lfa usb scan` has
# run. Classification is therefore cheap and permission-free when the row is
# complete; `detect` only asks Termux:API for descriptors when it must.
#
# Kinds:
#   adb          an Android debug target; use `lfa adb`, not `lfa usb`
#   storage      mass storage; Android mounts it, so use the mounted files
#   serial       CDC ACM or a known USB-UART bridge; the tty bridge gives
#                /dev/ttyUSB0
#   libusb       HID / audio / video / printer / wireless / hub / DFU /
#                vendor / unknown; real /dev/bus/usb userspace access
#   unsupported  only a USB_DEVICE_<vid>:<pid>=skip override
#
# Nothing here claims a device except `lfa_usb_class_scan`, which calls the
# existing `lfa usb scan` path and releases the descriptor afterwards.

lfa_usb_class_bridge() {
    printf '%s' "${LFA_USB_BRIDGE:-${PREFIX:-}/tmp/lfa-usb}"
}

lfa_usb_class_conf_path() {
    printf '%s' "${LFA_USB_CONF:-$HOME/.config/linux-for-android/usb.conf}"
}

lfa_usb_class_conf_get() {  # $1 = key
    if declare -F lfa_usb_conf_get >/dev/null 2>&1; then
        lfa_usb_conf_get "${1:-}"
        return 0
    fi
    local _f
    _f="$(lfa_usb_class_conf_path)"
    [ -r "$_f" ] || return 0
    sed -n "s/^${1:-}=\"\(.*\)\"$/\\1/p" "$_f" 2>/dev/null | tail -n1
}

lfa_usb_class_conf_set() {  # $1 = key, $2 = value
    if declare -F lfa_usb_conf_set >/dev/null 2>&1; then
        lfa_usb_conf_set "${1:-}" "${2:-}"
        return $?
    fi
    local _f _key="${1:-}" _val="${2:-}"
    _f="$(lfa_usb_class_conf_path)"
    mkdir -p "$(dirname "$_f")" 2>/dev/null || return 1
    if grep -q "^${_key}=" "$_f" 2>/dev/null; then
        sed -i "s|^${_key}=.*|${_key}=\"${_val}\"|" "$_f" || return 1
    else
        printf '%s="%s"\n' "$_key" "$_val" >> "$_f" || return 1
    fi
}

lfa_usb_class_pad3() {
    local _v="${1:-}"
    case "$_v" in
        ''|*[!0-9]*) printf '%s' "$_v" ;;
        *) printf '%03d' "$((10#$_v))" ;;
    esac
}

lfa_usb_class_busdev() {  # print "BUS DEV" for a device path or short form
    if declare -F lfa_usb_bus_dev >/dev/null 2>&1; then
        lfa_usb_bus_dev "${1:-}"
        return $?
    fi
    local _in="${1:-}" _bus _dev
    case "$_in" in
        /dev/bus/usb/*/*) _in="${_in#/dev/bus/usb/}" ;;
    esac
    case "$_in" in
        */*) _bus="${_in%%/*}"; _dev="${_in#*/}" ;;
        *:*) _bus="${_in%%:*}"; _dev="${_in#*:}" ;;
        *-*) _bus="${_in%%-*}"; _dev="${_in#*-}" ;;
        *) return 1 ;;
    esac
    case "${_bus}${_dev}" in
        ''|*[!0-9]*) return 1 ;;
    esac
    printf '%s %s\n' "$(lfa_usb_class_pad3 "$_bus")" "$(lfa_usb_class_pad3 "$_dev")"
}

lfa_usb_class_row() {  # $1 = DEV; print the 14-column TSV row
    local _dev="${1:-}" _bd _bus _devn _tsv _row _cache
    [ -n "$_dev" ] || return 1
    _bd="$(lfa_usb_class_busdev "$_dev")" || return 1
    _bus="${_bd%% *}"
    _devn="${_bd##* }"
    _tsv="$(lfa_usb_class_bridge)/devices.tsv"

    # devices.tsv comes from sysfs and has no interfaces. Keep the row, but
    # only trust it for the kind decision when it also carries descriptors.
    if [ -s "$_tsv" ]; then
        _row="$(awk -F '\t' -v b="$_bus" -v d="$_devn" \
            '!/^#/ && NF >= 3 && $1 == b && $2 == d { print; exit }' "$_tsv" 2>/dev/null || true)"
        if [ -n "$_row" ] && [ -n "$(printf '%s' "$_row" | cut -f13)" ]; then
            printf '%s\n' "$_row"
            return 0
        fi
    fi

    if declare -F lfa_usb_cache_row >/dev/null 2>&1; then
        _cache="$(lfa_usb_cache_row "$_bus" "$_devn" 2>/dev/null || true)"
        if [ -n "$_cache" ]; then
            printf '%s\n' "$_cache"
            return 0
        fi
    fi

    _cache="$(lfa_usb_class_bridge)/scan-${_bus}-${_devn}.tsv"
    if [ -s "$_cache" ]; then
        head -n1 "$_cache"
        return 0
    fi

    # The same board re-enumerates as a new bus/device number after every
    # reset, so descriptors cached under the old number still belong to it.
    if [ -n "${_row:-}" ]; then
        local _v _p _hit
        _v="$(printf '%s' "$_row" | cut -f4)"
        _p="$(printf '%s' "$_row" | cut -f5)"
        _hit="$(lfa_usb_class_cache_vidpid "$_v" "$_p" 2>/dev/null || true)"
        if [ -n "$_hit" ]; then
            printf '%s\n' "$_hit" | awk -F '\t' -v b="$_bus" -v d="$_devn" \
                -v p="$(printf '%s' "$_row" | cut -f3)" \
                -v m="$(printf '%s' "$_row" | cut -f10)" \
                -v n="$(printf '%s' "$_row" | cut -f11)" \
                -v s="$(printf '%s' "$_row" | cut -f12)" \
                'BEGIN { OFS = "\t" } { $1 = b; $2 = d; $3 = p; $10 = m; $11 = n; $12 = s; print }'
            return 0
        fi
    fi

    [ -n "${_row:-}" ] && printf '%s\n' "$_row"
    return 0
}

lfa_usb_class_cache_dir() {
    printf '%s' "${LFA_USB_CACHE:-$HOME/.cache/linux-for-android/usb}"
}

# Descriptors cached for an earlier bus/device number of the same board.
lfa_usb_class_cache_vidpid() {  # $1 vid, $2 pid
    local _dir _f _hit=""
    [ -n "${1:-}" ] && [ -n "${2:-}" ] || return 1
    _dir="$(lfa_usb_class_cache_dir)"
    [ -d "$_dir" ] || return 1
    for _f in "$_dir"/dev-*.tsv; do
        [ -s "$_f" ] || continue
        _hit="$(awk -F '\t' -v v="$1" -v p="$2" \
            'NF >= 13 && $4 == v && $5 == p && $13 != "" { print; exit }' "$_f" 2>/dev/null || true)"
        if [ -n "$_hit" ]; then
            printf '%s\n' "$_hit"
            return 0
        fi
    done
    return 1
}

lfa_usb_class_paths() {
    local _tsv _row _p
    _tsv="$(lfa_usb_class_bridge)/devices.tsv"
    [ -s "$_tsv" ] || return 0
    while IFS= read -r _row; do
        case "$_row" in ''|'#'*) continue ;; esac
        _p="$(printf '%s' "$_row" | cut -f3)"
        [ -n "$_p" ] && printf '%s\n' "$_p"
    done < "$_tsv"
}

lfa_usb_class_count() {
    lfa_usb_class_paths | grep -c . 2>/dev/null || true
}

lfa_usb_class_name() {  # $1 = class hex
    case "${1:-}" in
        01) printf 'audio' ;;
        02) printf 'CDC' ;;
        03) printf 'HID' ;;
        05) printf 'physical' ;;
        06) printf 'image/PTP' ;;
        07) printf 'printer' ;;
        08) printf 'mass storage' ;;
        09) printf 'hub' ;;
        0a) printf 'CDC data' ;;
        0b) printf 'smartcard' ;;
        0d) printf 'content security' ;;
        0e) printf 'video' ;;
        0f) printf 'personal healthcare' ;;
        10) printf 'audio/video' ;;
        11) printf 'billboard' ;;
        12) printf 'Type-C bridge' ;;
        13) printf 'bulk display' ;;
        14) printf 'MCTP' ;;
        dc) printf 'diagnostic' ;;
        e0) printf 'wireless' ;;
        ef) printf 'misc' ;;
        fe) printf 'application-specific' ;;
        ff) printf 'vendor' ;;
        ''|00) printf 'unspecified' ;;
        *) printf 'class %s' "$1" ;;
    esac
}

# Human name for one interface descriptor: CLASS:SUB:PROTO.
lfa_usb_class_iface_name() {  # $1 class, $2 subclass, $3 protocol
    local _cls="${1:-}" _sub="${2:-}" _proto="${3:-}"
    case "$_cls" in
        01)
            case "$_sub" in
                01) printf 'audio control' ;;
                02) printf 'audio streaming' ;;
                03) printf 'MIDI' ;;
                *) printf 'audio' ;;
            esac ;;
        02)
            case "$_sub" in
                02) printf 'CDC ACM serial' ;;
                06) printf 'CDC Ethernet' ;;
                0e) printf 'CDC MBIM modem' ;;
                *) printf 'CDC communication' ;;
            esac ;;
        03)
            case "$_sub:$_proto" in
                01:01|00:01) printf 'HID keyboard' ;;
                01:02|00:02) printf 'HID mouse' ;;
                01:00) printf 'HID boot interface' ;;
                *) printf 'HID input' ;;
            esac ;;
        05) printf 'physical/force feedback' ;;
        06) printf 'still image (PTP/MTP)' ;;
        07) printf 'printer' ;;
        08)
            case "$_sub" in
                06) printf 'SCSI mass storage' ;;
                05) printf 'SFF-8070i mass storage' ;;
                04) printf 'UFI mass storage' ;;
                *) printf 'mass storage' ;;
            esac ;;
        09) printf 'hub' ;;
        0a) printf 'CDC data' ;;
        0b) printf 'smart card' ;;
        0d) printf 'content security' ;;
        0e)
            case "$_sub" in
                01) printf 'video control' ;;
                02) printf 'video streaming' ;;
                03) printf 'video interface collection' ;;
                *) printf 'video' ;;
            esac ;;
        0f) printf 'personal healthcare' ;;
        10) printf 'audio/video' ;;
        11) printf 'billboard' ;;
        12) printf 'USB Type-C bridge' ;;
        13) printf 'bulk display' ;;
        14) printf 'MCTP' ;;
        dc) printf 'diagnostic' ;;
        e0)
            case "$_sub:$_proto" in
                01:01|01:00) printf 'Bluetooth' ;;
                01:02) printf 'UWB radio' ;;
                *) printf 'wireless radio' ;;
            esac ;;
        ef) printf 'miscellaneous' ;;
        fe) printf 'application-specific (DFU/bootloader)' ;;
        ff)
            case "$_sub:$_proto" in
                42:01|42:02|42:03) printf 'ADB/fastboot' ;;
                *) printf 'vendor-specific' ;;
            esac ;;
        ''|00) printf 'unspecified' ;;
        *) printf 'class %s' "$_cls" ;;
    esac
}

# Render the TSV interface column (num:class:sub:proto:eps;...) as text.
lfa_usb_class_ifaces_text() {  # $1 = interface column
    local _ifaces="${1:-}" _if _rest _num _cls _sub _proto _eps _name
    local _out="" _sep=""
    local -a _arr=()
    [ -n "$_ifaces" ] || return 0
    IFS=';' read -r -a _arr <<< "$_ifaces"
    for _if in "${_arr[@]}"; do
        [ -n "$_if" ] || continue
        _num="${_if%%:*}"
        _rest="${_if#*:}"
        _cls="${_rest%%:*}"
        _rest="${_rest#*:}"
        _sub="${_rest%%:*}"
        _rest="${_rest#*:}"
        _proto="${_rest%%:*}"
        _rest="${_rest#*:}"
        _eps="${_rest%%:*}"
        case "$_eps" in ''|*[!0-9]*) _eps=0 ;; esac
        _name="$(lfa_usb_class_iface_name "$_cls" "$_sub" "$_proto")"
        _out="${_out}${_sep}${_num}: ${_name} (${_cls}/${_sub}/${_proto}, ${_eps} ep)"
        _sep="; "
    done
    printf '%s' "$_out"
}

# Vendor name for a four-digit USB vendor ID.
lfa_usb_class_vendor() {
    case "${1:-}" in
        0403) printf 'FTDI' ;;
        045e) printf 'Microsoft' ;;
        046d) printf 'Logitech' ;;
        0483) printf 'STMicroelectronics' ;;
        04d9) printf 'Holtek' ;;
        04e8) printf 'Samsung' ;;
        04f2) printf 'Chicony' ;;
        04f3) printf 'Elan' ;;
        050d) printf 'Belkin' ;;
        054c) printf 'Sony' ;;
        057e) printf 'Nintendo' ;;
        058f) printf 'Alcor Micro' ;;
        05ac) printf 'Apple' ;;
        05c6) printf 'Qualcomm' ;;
        05e3) printf 'Genesys Logic' ;;
        067b) printf 'Prolific' ;;
        06cb) printf 'Synaptics' ;;
        0781) printf 'SanDisk' ;;
        0951) printf 'Kingston' ;;
        0a12) printf 'Cambridge Silicon Radio' ;;
        0b05) printf 'ASUSTek' ;;
        0bda) printf 'Realtek' ;;
        0bc2) printf 'Seagate' ;;
        0c45) printf 'Microdia' ;;
        0e8d) printf 'MediaTek' ;;
        0f0d) printf 'Hori' ;;
        0fce) printf 'Sony Mobile' ;;
        1004) printf 'LG Electronics' ;;
        1058) printf 'Western Digital' ;;
        10c4) printf 'Silicon Labs' ;;
        12d1) printf 'Huawei' ;;
        13fe) printf 'Phison' ;;
        1532) printf 'Razer' ;;
        16c0) printf 'Van Ooijen Technische Informatica' ;;
        1782) printf 'Spreadtrum' ;;
        18d1) printf 'Google' ;;
        1a86) printf 'WCH (QinHeng)' ;;
        1b1c) printf 'Corsair' ;;
        1b4f) printf 'SparkFun' ;;
        1d6b) printf 'Linux Foundation' ;;
        1d50) printf 'OpenMoko' ;;
        1f75) printf 'Innostor' ;;
        20a0) printf 'Clay Logic' ;;
        2341) printf 'Arduino' ;;
        239a) printf 'Adafruit' ;;
        2717) printf 'Xiaomi' ;;
        28de) printf 'Valve' ;;
        2a03) printf 'Arduino SA' ;;
        2e8a) printf 'Raspberry Pi' ;;
        303a) printf 'Espressif' ;;
        8087) printf 'Intel' ;;
        *) return 1 ;;
    esac
}

# Well-known VID:PID pairs. These are only labels; the kind still comes from
# the descriptors, so an unknown board with the same chip is handled too.
lfa_usb_class_known_type() {  # $1 vid, $2 pid
    case "${1:-}:${2:-}" in
        1a86:5523) printf 'CH341 USB-UART bridge' ;;
        1a86:55d3) printf 'CH343 USB-UART bridge' ;;
        1a86:55d4) printf 'CH9102 USB-UART bridge' ;;
        1a86:7523) printf 'CH340 USB-UART bridge' ;;
        10c4:ea60|10c4:ea70|10c4:ea71) printf 'CP210x USB-UART bridge' ;;
        0403:6001) printf 'FT232R USB-UART bridge' ;;
        0403:6010) printf 'FT2232 USB-UART bridge' ;;
        0403:6011) printf 'FT4232 USB-UART bridge' ;;
        0403:6014) printf 'FT232H USB-UART bridge' ;;
        0403:6015) printf 'FT230X/FT231X USB-UART bridge' ;;
        067b:2303) printf 'PL2303 USB-UART bridge' ;;
        303a:1001) printf 'Espressif ESP32 USB-JTAG serial' ;;
        303a:*) printf 'Espressif ESP32 USB device' ;;
        2341:*|2a03:*) printf 'Arduino board (USB-UART or native USB)' ;;
        0483:df11) printf 'STM32 DFU bootloader' ;;
        0483:3748|0483:374b|0483:374e) printf 'ST-LINK debug probe' ;;
        0483:5740) printf 'STM32 Virtual COM port' ;;
        2e8a:0003) printf 'Raspberry Pi RP2040 bootloader (RPI-RP2)' ;;
        2e8a:*) printf 'Raspberry Pi RP2040 device' ;;
        03eb:2ff4|03eb:2ff0|03eb:2fee) printf 'AVR DFU bootloader (ATmega16U2)' ;;
        16c0:05dc) printf 'USBasp AVR programmer' ;;
        16c0:0483) printf 'Teensy AVR USB device' ;;
        18d1:4ee7|18d1:4ee2|18d1:4ee1) printf 'Android debug target (ADB)' ;;
        18d1:*) printf 'Android device (Google)' ;;
        04e8:6860|04e8:685c|04e8:6865) printf 'Android device (Samsung)' ;;
        2717:ff40|2717:ff48) printf 'Android device (Xiaomi)' ;;
        05ac:12a8) printf 'Apple iPhone/iPad (PTP)' ;;
        05ac:*) printf 'Apple USB device' ;;
        046d:c52b) printf 'Logitech Unifying receiver (keyboard/mouse)' ;;
        046d:c534|046d:c539) printf 'Logitech wireless receiver (keyboard/mouse)' ;;
        046d:c31c) printf 'USB HID keyboard (Logitech)' ;;
        046d:0a44) printf 'Logitech USB headset (audio)' ;;
        0781:5581|0781:5583|0781:5567) printf 'SanDisk USB storage' ;;
        0a12:0001) printf 'USB Bluetooth adapter (CSR)' ;;
        *) return 1 ;;
    esac
}

# Describe the whole device, not just the transport LFA will use.
lfa_usb_class_type() {  # $1 vid, $2 pid
    local _vid="${1:-}" _pid="${2:-}" _known _cls="${USB_CLASS:-}"
    local _first_cls="" _first_sub="" _first_proto="" _if _rest _icls _isub _iproto
    local -a _arr=()
    _known="$(lfa_usb_class_known_type "$_vid" "$_pid" 2>/dev/null || true)"
    if [ -n "$_known" ]; then
        printf '%s' "$_known"
        return 0
    fi
    if [ "${USB_KIND:-}" = "adb" ]; then
        printf 'Android debug target (ADB)'
        return 0
    fi
    if [ -n "${USB_IFACES:-}" ]; then
        IFS=';' read -r -a _arr <<< "$USB_IFACES"
        for _if in "${_arr[@]}"; do
            [ -n "$_if" ] || continue
            _icls="${_if%%:*}"
            _rest="${_if#*:}"
            _isub="${_rest%%:*}"
            _rest="${_rest#*:}"
            _iproto="${_rest%%:*}"
            if [ -z "$_first_cls" ] && [ "$_icls" != "00" ]; then
                _first_cls="$_icls"
                _first_sub="$_isub"
                _first_proto="$_iproto"
            fi
        done
    fi
    local _from_iface=0
    if [ -z "$_cls" ] || [ "$_cls" = "00" ]; then
        _cls="$_first_cls"
        _from_iface=1
    fi
    local _sub="${USB_CLASS_SUB:-}"
    local _proto="${USB_CLASS_PROTO:-}"
    if [ "$_from_iface" = "1" ]; then
        _sub="$_first_sub"
        _proto="$_first_proto"
    fi
    [ -n "$_sub" ] || _sub="$_first_sub"
    [ -n "$_proto" ] || _proto="$_first_proto"

    case "${USB_KIND:-}" in
        serial)
            printf 'USB serial adapter (CDC ACM)'
            return 0 ;;
        storage)
            if [ "$_cls" = "06" ]; then
                printf 'USB camera (PTP/MTP)'
            else
                printf 'USB mass storage'
            fi
            return 0 ;;
    esac

    case "$_cls" in
        01)
            if [ "$_sub" = "03" ]; then
                printf 'USB MIDI device'
            else
                printf 'USB audio device (headset/speaker/microphone)'
            fi ;;
        02)
            case "$_sub" in
                06) printf 'USB Ethernet adapter' ;;
                0e) printf 'USB WWAN/MBIM modem' ;;
                *) printf 'USB CDC serial device' ;;
            esac ;;
        03)
            case "$_sub:$_proto" in
                01:01|00:01) printf 'USB HID keyboard' ;;
                01:02|00:02) printf 'USB HID mouse' ;;
                *) printf 'USB HID input device' ;;
            esac ;;
        05) printf 'USB physical/force-feedback device' ;;
        06) printf 'USB camera (PTP/MTP)' ;;
        07) printf 'USB printer' ;;
        08) printf 'USB mass storage' ;;
        09) printf 'USB hub' ;;
        0a) printf 'USB CDC data interface' ;;
        0b) printf 'USB smart card reader' ;;
        0d) printf 'USB content-security device' ;;
        0e) printf 'USB video camera (webcam)' ;;
        0f) printf 'USB personal healthcare device' ;;
        10) printf 'USB audio/video device' ;;
        11) printf 'USB billboard device' ;;
        12) printf 'USB Type-C bridge' ;;
        13) printf 'USB bulk display device' ;;
        14) printf 'USB MCTP device' ;;
        dc) printf 'USB diagnostic device' ;;
        e0)
            case "$_sub:$_proto" in
                01:01|01:00) printf 'USB Bluetooth adapter' ;;
                *) printf 'USB wireless adapter' ;;
            esac ;;
        ef) printf 'USB miscellaneous device' ;;
        fe) printf 'USB application-specific device (DFU/bootloader)' ;;
        ff) printf 'Vendor-specific USB device' ;;
        ''|00) printf 'USB device' ;;
        *) printf '%s device' "$(lfa_usb_class_name "$_cls")" ;;
    esac
}

# Fill the descriptive fields from the values classify already read.
lfa_usb_class_finalize() {
    local _vid_l="" _pid_l=""
    if [ -n "${USB_VIDPID:-}" ]; then
        _vid_l="$(printf '%s' "${USB_VIDPID%%:*}" | tr 'A-F' 'a-f')"
        _pid_l="$(printf '%s' "${USB_VIDPID##*:}" | tr 'A-F' 'a-f')"
    fi
    USB_VENDOR="$(lfa_usb_class_vendor "$_vid_l" 2>/dev/null || true)"
    [ -n "$USB_VENDOR" ] || USB_VENDOR="${USB_MANUFACTURER:-}"
    [ -n "$USB_VENDOR" ] || USB_VENDOR="Unknown"
    USB_TYPE="$(lfa_usb_class_type "$_vid_l" "$_pid_l")"
    USB_IFACE_TEXT="$(lfa_usb_class_ifaces_text "${USB_IFACES:-}")"
}

# Reference table used by `lfa usb types`.
lfa_usb_class_types() {
    cat <<'USBTYPES'
LFA names every USB device from its class/subclass/protocol descriptors.
This is what it recognises and how it can use each one:

  TYPE                                  CLASS      LFA VIEW
  serial / USB-UART bridge              02, 0a     lfa usb tty
  mass storage                          08         Android mount, lfa usb storage
  PTP/MTP camera                        06         Android mount, lfa usb storage
  ADB / fastboot                         ff/42      lfa adb otg on
  HID keyboard, mouse, input            03         lfa usb attach (userspace)
  audio, headset, speaker, microphone   01         lfa usb attach (userspace)
  MIDI                                  01/03      lfa usb attach (userspace)
  webcam / video                        0e         lfa usb attach (userspace)
  printer                               07         lfa usb attach (userspace)
  Bluetooth / wireless radio            e0         lfa usb attach (userspace)
  smart card reader                     0b         lfa usb attach (userspace)
  Ethernet / MBIM modem                 02         lfa usb attach (userspace)
  hub                                   09         lfa usb attach (descriptors only)
  billboard, Type-C bridge              11, 12     lfa usb attach (userspace)
  vendor-specific / DFU / bootloader    ff, fe     lfa usb attach (userspace)
  application-specific / diagnostic     fe, dc     lfa usb attach (userspace)

Every attached device gets a real userspace USB port through termux-usb and
the libusb preload. Storage keeps the Android mount (or the raw BOT bridge),
serial keeps /dev/ttyUSB0, adb keeps `lfa adb`, and every other class uses
`lfa usb attach` with libusb or pyusb inside the guest. Android does not load
kernel USB class drivers inside proot, so ALSA audio, V4L2 webcam and CUPS
printer queues are not created; the raw device is still available to
userspace tools.

Known board and phone families are labelled by VID:PID even before a
descriptor scan: Espressif ESP32, Arduino, STM32/ST-LINK, RP2040, AVR/USBasp,
FTDI, CH34x/CH9102, CP210x, PL2303, Android phones, iPhone/iPad, Logitech
input receivers, and common storage and Bluetooth adapters.

Unknown devices are still identified by their class codes; run
`lfa usb info DEV` for the full report or `lfa usb scan DEV` for descriptors.
USBTYPES
}

lfa_usb_class_json_escape() {
    if declare -F lfa_usb_json_escape >/dev/null 2>&1; then
        lfa_usb_json_escape "${1:-}"
        return 0
    fi
    printf '%s' "${1:-}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' '
}

lfa_usb_class_set() {  # $1 kind, $2 reason, $3 use, $4 alt
    USB_KIND="${1:-unknown}"
    USB_REASON="${2:-}"
    USB_SUGGEST="${3:-}"
    USB_ALT="${4:-}"
}

# Classify one device. Sets:
#   USB_KIND USB_REASON USB_SUGGEST USB_ALT USB_PATH USB_VIDPID
#   USB_PRODUCT USB_MANUFACTURER USB_SERIAL USB_CLASS USB_IFACES USB_VERIFIED
lfa_usb_classify() {
    local _dev="${1:-}" _row _bus _devn _path _vid _pid _ver _cls _sub _proto
    local _man _prod _ser _ifaces _src _ov="" _vid_l _pid_l
    local _if _num _icls _isub _iproto _ieps _uart="" _esp_native="" _has_cdc=0 _has_msc=0
    local _has_hid=0 _has_adb=0 _has_vendor=0 _ifarr=()

    USB_KIND="unknown"
    USB_REASON=""
    USB_SUGGEST="lfa usb refresh"
    USB_ALT=""
    USB_PATH=""
    USB_VIDPID=""
    USB_PRODUCT=""
    USB_MANUFACTURER=""
    USB_SERIAL=""
    USB_CLASS=""
    USB_CLASS_SUB=""
    USB_CLASS_PROTO=""
    USB_USBVER=""
    USB_IFACES=""
    USB_VERIFIED=0
    USB_SOURCE=""
    USB_VENDOR=""
    USB_TYPE=""
    USB_IFACE_TEXT=""

    _row="$(lfa_usb_class_row "$_dev" 2>/dev/null || true)"
    if [ -z "$_row" ]; then
        USB_REASON="device is not in the cache"
        lfa_usb_class_finalize
        return 0
    fi

    # Tab is IFS whitespace, so `read` would collapse empty fields. Translate
    # to a non-whitespace separator to preserve manufacturer/product/serial
    # gaps exactly as the TSV stores them.
    IFS=$'\037' read -r _bus _devn _path _vid _pid _ver _cls _sub _proto \
        _man _prod _ser _ifaces _src \
        <<< "$(printf '%s' "$_row" | tr '\t' '\037')"
    USB_PATH="$_path"
    USB_PRODUCT="$_prod"
    # shellcheck disable=SC2034  # part of the public result of classify
    USB_MANUFACTURER="$_man"
    # shellcheck disable=SC2034  # part of the public result of classify
    USB_SERIAL="$_ser"
    USB_CLASS="$_cls"
    USB_CLASS_SUB="$_sub"
    USB_CLASS_PROTO="$_proto"
    USB_USBVER="$_ver"
    USB_IFACES="$_ifaces"
    USB_SOURCE="$_src"
    if [ -n "$_vid" ] && [ -n "$_pid" ]; then
        USB_VIDPID="${_vid}:${_pid}"
        if [ -n "$_ifaces" ]; then
            USB_VERIFIED=1
        fi
    fi
    _vid_l="$(printf '%s' "$_vid" | tr 'A-F' 'a-f')"
    _pid_l="$(printf '%s' "$_pid" | tr 'A-F' 'a-f')"

    # Per-device override wins over every heuristic.
    if [ -n "$_vid_l" ] && [ -n "$_pid_l" ]; then
        _ov="$(lfa_usb_class_conf_get "USB_DEVICE_${_vid_l}:${_pid_l}")"
        case "$_ov" in
            serial)
                lfa_usb_class_set serial "override ${_vid_l}:${_pid_l}" \
                    "lfa usb tty" "lfa usb flash"
                lfa_usb_class_finalize
                return 0 ;;
            storage)
                lfa_usb_class_set storage "override ${_vid_l}:${_pid_l}" \
                    "lfa usb storage" "lfa usb bot --probe"
                lfa_usb_class_finalize
                return 0 ;;
            libusb)
                lfa_usb_class_set libusb "override ${_vid_l}:${_pid_l}" \
                    "lfa usb attach" "lfa usb enable"
                lfa_usb_class_finalize
                return 0 ;;
            adb)
                lfa_usb_class_set adb "override ${_vid_l}:${_pid_l}" \
                    "lfa adb otg on" "lfa adb status"
                lfa_usb_class_finalize
                return 0 ;;
            skip)
                lfa_usb_class_set unsupported "override: skipped"
                lfa_usb_class_finalize
                return 0 ;;
        esac
    fi

    if [ -n "$_ifaces" ]; then
        IFS=';' read -r -a _ifarr <<< "$_ifaces"
        for _if in "${_ifarr[@]}"; do
            [ -n "$_if" ] || continue
            IFS=':' read -r _num _icls _isub _iproto _ieps <<< "$_if"
            [ -n "$_icls" ] || continue
            case "$_icls" in
                02|0a)
                    case "${_ieps:-2}" in
                        ''|*[!0-9]*) _has_cdc=1 ;;
                        *) [ "$_ieps" -ge 2 ] 2>/dev/null && _has_cdc=1 ;;
                    esac ;;
                08) _has_msc=1 ;;
                03) _has_hid=1 ;;
                ff)
                    _has_vendor=1
                    if [ "$_isub" = "42" ] && [ "$_iproto" = "01" ]; then
                        _has_adb=1
                    fi ;;
            esac
        done
    fi

    case "$_vid_l:$_pid_l" in
        303a:1001) _esp_native="Espressif USB-JTAG serial" ;;
        303a:*) _esp_native="Espressif USB serial" ;;
        1a86:7523) _uart="CH340" ;;
        1a86:5523) _uart="CH341" ;;
        1a86:55d3) _uart="CH343" ;;
        1a86:55d4) _uart="CH9102" ;;
        10c4:*) _uart="CP210x" ;;
        0403:*) _uart="FTDI" ;;
        067b:*) _uart="PL2303" ;;
        2341:*|2a03:*) _uart="Arduino" ;;
    esac

    case "$_cls" in
        08) _has_msc=1 ;;
        02) _has_cdc=1 ;;
        03) _has_hid=1 ;;
        01|07|09|0b|0d|0e|0f|10|dc|e0|11|12|13|14|fe) ;;
        06) ;;
        ff|00|'') ;;
    esac

    if [ "$_has_adb" = "1" ]; then
        lfa_usb_class_set adb "ADB interface ff/42/01" \
            "lfa adb otg on" "lfa adb status"
    elif [ "$_has_msc" = "1" ]; then
        lfa_usb_class_set storage "mass storage, class 08" \
            "lfa usb storage" "lfa usb bot --probe"
    elif [ -n "$_uart" ] || [ -n "$_esp_native" ] || [ "$_has_cdc" = "1" ]; then
        if [ -n "$_esp_native" ]; then
            lfa_usb_class_set serial "$_esp_native" \
                "lfa usb tty" "lfa usb flash"
        elif [ -n "$_uart" ]; then
            lfa_usb_class_set serial "$_uart USB-UART bridge" \
                "lfa usb tty" "lfa usb flash"
        else
            lfa_usb_class_set serial "CDC ACM serial interface" \
                "lfa usb tty" "lfa usb flash"
        fi
    elif [ "$_cls" = "06" ]; then
        lfa_usb_class_set storage "image/PTP device" \
            "lfa usb storage" "lfa usb bot --probe"
    elif [ "$_has_hid" = "1" ]; then
        lfa_usb_class_set libusb "HID interface; userspace claim" \
            "lfa usb attach" "lfa usb info"
    elif [ "$_cls" = "ff" ] && [ -z "$_ifaces" ]; then
        lfa_usb_class_set unknown "vendor device without descriptors" \
            "lfa usb scan -i NAME"
        USB_REASON="vendor device without descriptors; run lfa usb scan"
        USB_SUGGEST="lfa usb scan"
    elif [ "$_cls" = "ff" ] || [ "$_has_vendor" = "1" ]; then
        lfa_usb_class_set libusb "vendor-specific interface; userspace access" \
            "lfa usb attach" "lfa usb info"
    else
        lfa_usb_class_set libusb \
            "$(lfa_usb_class_name "$_cls") device; userspace USB access" \
            "lfa usb attach" "lfa usb info"
    fi

    lfa_usb_class_finalize
    return 0
}

# True when the cached row cannot be trusted for a kind decision.
lfa_usb_class_scan_needed() {
    local _ifaces="${USB_IFACES:-}" _cls="${USB_CLASS:-}" _vidpid="${USB_VIDPID:-}"
    [ -n "$_vidpid" ] || return 0
    [ -n "$_ifaces" ] && return 1
    case "$_cls" in
        08|02|03|06) return 1 ;;
        ff|00|'') return 0 ;;
        *) return 1 ;;
    esac
}

lfa_usb_class_scan_allowed() {  # $1 = auto|always|never
    case "${1:-auto}" in
        never) return 1 ;;
        always) return 0 ;;
    esac
    case "$(lfa_usb_class_conf_get USB_SCAN_UNKNOWN)" in
        0|off|no|false|disabled) return 1 ;;
    esac
    return 0
}

lfa_usb_class_pick_instance() {
    local -a _insts=()
    local _saved=""
    if declare -F lfa_usb_conf_instance >/dev/null 2>&1; then
        _saved="$(lfa_usb_conf_instance 2>/dev/null || true)"
    fi
    if [ -n "$_saved" ]; then
        printf '%s\n' "$_saved"
        return 0
    fi
    if declare -F pd_instances >/dev/null 2>&1; then
        mapfile -t _insts < <(pd_instances 2>/dev/null)
    else
        mapfile -t _insts < <(ls -1 "${PREFIX:-}/var/lib/proot-distro/installed-rootfs" 2>/dev/null)
    fi
    if [ "${#_insts[@]}" -eq 1 ]; then
        printf '%s\n' "${_insts[0]}"
    fi
}

lfa_usb_class_scan() {  # $1 = DEV, $2 = instance (optional)
    local _dev="${1:-}" _inst="${2:-}"
    declare -F lfa_usb_scan >/dev/null 2>&1 || return 1
    [ -n "$_dev" ] || return 1
    if [ -n "$_inst" ]; then
        lfa_usb_scan "$_dev" -i "$_inst" >/dev/null 2>&1 || return 1
    else
        lfa_usb_scan "$_dev" >/dev/null 2>&1 || return 1
    fi
    lfa_usb_refresh >/dev/null 2>&1 || true
    return 0
}

lfa_usb_class_record_decision() {  # $1 kind, $2 reason, $3 device
    local _f
    _f="$(lfa_usb_class_bridge)/last-decision.env"
    {
        printf 'USB_LAST_KIND="%s"\n' "${1:-}"
        printf 'USB_LAST_REASON="%s"\n' "${2:-}"
        printf 'USB_LAST_DEVICE="%s"\n' "${3:-}"
        printf 'USB_LAST_AT="%s"\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    } > "$_f" 2>/dev/null || true
}

lfa_usb_class_detect_usage() {
    cat <<'DETECTHELP'
Usage: lfa usb detect [DEV] [options]

Search the live device list and print what each device is and which view to
use. No persistent claim: the device is only read when descriptors are needed.

  --json                  machine-readable array
  --scan                  always read full descriptors (permission dialog)
  --no-scan               never claim; classify from the cached row only
  --wait[=SECONDS]        wait for a device to appear (default 30)
  --watch                 keep watching add/remove events
  -n, --interval N        watch poll interval (default 3)
  -c, --count N           stop watching after N events
  -i, --instance NAME     guest used for a descriptor scan
  -h, --help              show this help

Exit: 0 a device was identified, 2 none found, 3 usage error.
DETECTHELP
}

lfa_usb_class_detect_hints() {
    echo "No USB device is visible to Termux:API." >&2
    echo "  - plug the device into the OTG adapter" >&2
    echo "  - accept Android's \"Allow access to USB device\" for Termux" >&2
    echo "  - check the bridge: lfa usb status" >&2
    echo "  - wait for hotplug: lfa usb detect --wait 60" >&2
}

lfa_usb_detect() {
    local _json=0 _scan="auto" _wait=0 _watch=0 _interval=3 _count=0
    local _inst="" _one="" _dev _i _n _first=1
    local -a _devs=()

    while [ $# -gt 0 ]; do
        case "$1" in
            -j|--json) _json=1; shift ;;
            --scan) _scan="always"; shift ;;
            --no-scan) _scan="never"; shift ;;
            --wait) _wait="${USB_DETECT_WAIT:-30}"; shift ;;
            --wait=*) _wait="${1#*=}"; shift ;;
            --watch|monitor) _watch=1; shift ;;
            -n|--interval)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _interval="$2"; shift 2 ;;
            -c|--count)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _count="$2"; shift 2 ;;
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            -h|--help) lfa_usb_class_detect_usage; return 0 ;;
            --) shift; _one="${1:-}"; break ;;
            -*) echo "Unknown option: $1" >&2; lfa_usb_class_detect_usage >&2; return 3 ;;
            *) _one="$1"; shift ;;
        esac
    done
    case "$_wait" in ''|*[!0-9]*) _wait=30 ;; esac
    case "$_interval" in ''|*[!0-9]*) _interval=3 ;; esac
    case "$_count" in ''|*[!0-9]*) _count=0 ;; esac

    if [ "$_watch" = "1" ]; then
        lfa_usb_watch --interval "$_interval" --count "$_count"
        return $?
    fi

    lfa_usb_refresh >/dev/null 2>&1 || true
    if [ "$_wait" -gt 0 ]; then
        _n=0
        while [ "$_n" -lt "$_wait" ]; do
            [ "$(lfa_usb_class_count)" -gt 0 ] && break
            sleep 1
            _n=$((_n + 1))
            lfa_usb_refresh >/dev/null 2>&1 || true
        done
    fi

    if [ -n "$_one" ]; then
        if declare -F lfa_usb_normalize_dev >/dev/null 2>&1; then
            _one="$(lfa_usb_normalize_dev "$_one")"
        elif [ -n "${_one##*/*}" ] && [ "${_one#/dev/}" = "$_one" ]; then
            case "$_one" in
                */*) _one="/dev/bus/usb/${_one%%/*}/${_one##*/}" ;;
            esac
        fi
        _devs=("$_one")
    else
        mapfile -t _devs < <(lfa_usb_class_paths)
    fi
    if [ "${#_devs[@]}" -eq 0 ]; then
        lfa_usb_class_detect_hints
        return 2
    fi

    # A descriptor scan needs a guest. Use the configured one, or the only
    # installed instance; never prompt here.
    [ -n "$_inst" ] || _inst="$(lfa_usb_class_pick_instance)"
    if lfa_usb_class_scan_allowed "$_scan" && [ -n "$_inst" ]; then
        for _dev in "${_devs[@]}"; do
            lfa_usb_classify "$_dev"
            if lfa_usb_class_scan_needed; then
                lfa_usb_class_scan "$_dev" "$_inst" || true
                lfa_usb_classify "$_dev"
            fi
        done
    fi

    if [ "$_json" = "1" ]; then
        printf '['
        for _dev in "${_devs[@]}"; do
            lfa_usb_detect_one "$_dev" 1 "$_first"
            _first=0
        done
        printf ']\n'
        return 0
    fi

    echo "Found ${#_devs[@]} device(s)"
    echo ""
    for _dev in "${_devs[@]}"; do
        lfa_usb_detect_one "$_dev" 0 1
    done
    return 0
}

# Print one classified device. $1 DEV, $2 json, $3 first-json
lfa_usb_detect_one() {
    local _dev="$1" _json="${2:-0}" _first="${3:-1}" _bd _bus _devn _line
    if declare -F lfa_usb_normalize_dev >/dev/null 2>&1; then
        _dev="$(lfa_usb_normalize_dev "$_dev")"
    fi
    lfa_usb_classify "$_dev"
    if [ "$_json" = "1" ]; then
        _bd="$(lfa_usb_class_busdev "$_dev" 2>/dev/null || true)"
        _bus="${_bd%% *}"
        _devn="${_bd##* }"
        [ "$_first" = "1" ] || printf ','
        printf '{"bus":"%s","dev":"%s","path":"%s","vid":"%s","pid":"%s","vendor":"%s","product":"%s","usb_version":"%s","class":"%s","subclass":"%s","protocol":"%s","class_name":"%s","type":"%s","kind":"%s","reason":"%s","suggest":"%s","alt":"%s","verified":%s,"source":"%s","interfaces_text":"%s"}' \
            "$(lfa_usb_class_json_escape "$_bus")" \
            "$(lfa_usb_class_json_escape "$_devn")" \
            "$(lfa_usb_class_json_escape "$USB_PATH")" \
            "$(lfa_usb_class_json_escape "${USB_VIDPID%%:*}")" \
            "$(lfa_usb_class_json_escape "${USB_VIDPID##*:}")" \
            "$(lfa_usb_class_json_escape "$USB_VENDOR")" \
            "$(lfa_usb_class_json_escape "$USB_PRODUCT")" \
            "$(lfa_usb_class_json_escape "$USB_USBVER")" \
            "$(lfa_usb_class_json_escape "$USB_CLASS")" \
            "$(lfa_usb_class_json_escape "$USB_CLASS_SUB")" \
            "$(lfa_usb_class_json_escape "$USB_CLASS_PROTO")" \
            "$(lfa_usb_class_json_escape "$(lfa_usb_class_name "$USB_CLASS")")" \
            "$(lfa_usb_class_json_escape "$USB_TYPE")" \
            "$(lfa_usb_class_json_escape "$USB_KIND")" \
            "$(lfa_usb_class_json_escape "$USB_REASON")" \
            "$(lfa_usb_class_json_escape "$USB_SUGGEST")" \
            "$(lfa_usb_class_json_escape "$USB_ALT")" \
            "$([ "$USB_VERIFIED" = "1" ] && printf true || printf false)" \
            "$(lfa_usb_class_json_escape "$USB_SOURCE")" \
            "$(lfa_usb_class_json_escape "$USB_IFACE_TEXT")"
        return 0
    fi
    _bd="$(lfa_usb_class_busdev "$_dev" 2>/dev/null || true)"
    if [ -n "$_bd" ]; then
        _line="$(lfa_usb_line_for "${_bd%% *}" "${_bd##* }" 2>/dev/null || true)"
        if [ -n "$_line" ]; then
            printf '%s\n' "$_line"
        else
            printf 'Bus %s Device %s: ID %s %s\n' "${_bd%% *}" "${_bd##* }" \
                "${USB_VIDPID:-$USB_PATH}" "${USB_PRODUCT:-Unknown device}"
        fi
    else
        printf '%s\n' "$_dev"
    fi
    printf '  type:      %s' "$USB_KIND"
    [ -n "$USB_REASON" ] && printf ' (%s)' "$USB_REASON"
    printf '\n'
    printf '  device:    %s\n' "${USB_TYPE:-USB device}"
    [ -n "$USB_CLASS" ] && printf '  class:     %s\n' "$(lfa_usb_class_desc)"
    [ -n "$USB_VENDOR" ] && printf '  vendor:    %s\n' "$USB_VENDOR"
    [ -n "$USB_IFACE_TEXT" ] && printf '  interfaces: %s\n' "$USB_IFACE_TEXT"
    [ -n "$USB_SUGGEST" ] && printf '  use:       %s\n' "$USB_SUGGEST"
    [ -n "$USB_ALT" ] && printf '  alt:       %s\n' "$USB_ALT"
    if [ "$USB_VERIFIED" = "1" ]; then
        printf '  verified:  yes (descriptors)\n'
    else
        printf '  verified:  no (run: lfa usb scan -i NAME)\n'
    fi
    if [ "$(lfa_usb_class_conf_get USB_TYPE_MODE)" = "session" ]; then
        printf '  auto:      on (session start)\n'
    else
        printf '  auto:      off (lfa usb auto on -i NAME)\n'
    fi
    printf '\n'
}

lfa_usb_class_usage() {
    cat <<'CLASSHELP'
Usage: lfa usb detect [DEV] [options]
       lfa usb info [DEV] [options]
       lfa usb run [DEV] [options] -- CMD...
       lfa usb auto on|off|status
       lfa usb types

  detect   search and identify every device: serial, storage, libusb, adb,
           HID, audio, video, printer, wireless, hub, vendor/DFU, unknown
  info     full report for any device, including interfaces and action
  types    reference table of every USB class LFA recognises
  run      classify and run one command under the right view
  auto     opt-in: classify at session start (`lfa shell` serial support)

detect options: --json --scan --no-scan --wait[=N] --watch -i NAME
info options:   --json --scan --no-scan -i NAME
run options:    --kind K --baud N --no-scan --dry-run --json -i NAME
                -u USER --root -d DEV --boot --
  --boot        serial only: put the chip in download mode before CMD
                (unmodified esp32 tools then only need the port)
auto options:   -i NAME, -b/--baud N

Overrides in ~/.config/linux-for-android/usb.conf:
  USB_DEVICE_<vid>:<pid>=serial|storage|libusb|adb|skip
CLASSHELP
}

lfa_usb_class_command_string() {  # $1 label, rest args
    local _label="$1"
    shift
    printf '%s' "$_label"
    [ $# -gt 0 ] && printf ' %q' "$@"
}

lfa_usb_run_guest() {  # $1 instance, $2 root|user, $3 user, rest command
    local _inst="$1" _mode="$2" _user="$3"
    shift 3
    local -a _userargs=() _storage=()
    [ -n "$_inst" ] || return 1
    if [ "$_mode" = "root" ]; then
        _userargs=()
    else
        _userargs=(--user "$_user")
    fi
    if declare -F lfa_usb_storage_binds >/dev/null 2>&1; then
        LFA_STORAGE_BIND="$(lfa_usb_storage_binds 2>/dev/null || true)"
        [ -n "$LFA_STORAGE_BIND" ] && export LFA_STORAGE_BIND
    fi
    if declare -F lfa_storage_args >/dev/null 2>&1; then
        mapfile -t _storage < <(lfa_storage_args "$_inst")
    fi
    if [ $# -eq 0 ]; then
        set -- /bin/bash -l
    fi
    # shellcheck disable=SC2046,SC2086  # pd_login_flags is a word list
    proot-distro login "${_storage[@]}" $(pd_login_flags) "$_inst" \
        "${_userargs[@]}" --shared-tmp -- "$@"
}

lfa_usb_run() {
    local _kind="" _baud="" _inst="" _user="" _root=0 _dev="" _dry=0 _json=0
    local _scan="auto" _cmdstr="" _sel="" _i _n _boot=0
    local -a _cmd=() _args=() _base=() _devs=()

    while [ $# -gt 0 ]; do
        case "$1" in
            -d|--device)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _dev="$2"; shift 2 ;;
            --kind)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _kind="$2"; shift 2 ;;
            -b|--baud)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _baud="$2"; shift 2 ;;
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            -u|--user)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _user="$2"; shift 2 ;;
            --root) _root=1; shift ;;
            --scan) _scan="always"; shift ;;
            --no-scan) _scan="never"; shift ;;
            --dry-run) _dry=1; shift ;;
            --boot) _boot=1; shift ;;
            -j|--json) _json=1; shift ;;
            -h|--help) lfa_usb_class_usage; return 0 ;;
            --) shift; _cmd=("$@"); break ;;
            -*) echo "Unknown option: $1" >&2; lfa_usb_class_usage >&2; return 2 ;;
            *) _dev="$1"; shift ;;
        esac
    done

    case "$_kind" in
        ''|serial|storage|libusb|adb|skip|unsupported) ;;
        *) echo "Invalid --kind '$_kind': serial, storage, libusb, adb, skip." >&2; return 2 ;;
    esac
    case "$_baud" in
        ''|*[!0-9]*) [ -z "$_baud" ] || { echo "[!] --baud must be a number." >&2; return 2; } ;;
    esac

    if [ -z "$_inst" ]; then
        _inst="$(lfa_usb_class_pick_instance)"
    fi
    if [ -z "$_dev" ]; then
        lfa_usb_refresh >/dev/null 2>&1 || true
        mapfile -t _devs < <(lfa_usb_class_paths)
        case "${#_devs[@]}" in
            0)
                lfa_usb_class_detect_hints
                return 1 ;;
            1)
                _dev="${_devs[0]}" ;;
            *)
                if [ -t 0 ]; then
                    echo "Several USB devices are attached:" >&2
                    _n=0
                    for _i in "${_devs[@]}"; do
                        _n=$((_n + 1))
                        printf '  %d) %s\n' "$_n" "$_i" >&2
                    done
                    printf 'Choose [1-%d]: ' "$_n" >&2
                    read -r _sel || true
                    case "$_sel" in
                        ''|*[!0-9]*) echo "[!] No device selected." >&2; return 2 ;;
                        *) [ "$_sel" -ge 1 ] 2>/dev/null && [ "$_sel" -le "$_n" ] 2>/dev/null || {
                               echo "[!] No such device." >&2; return 2; } ;;
                    esac
                    _dev="${_devs[$((_sel - 1))]}"
                else
                    echo "[!] Several USB devices are attached; pass a DEV." >&2
                    for _i in "${_devs[@]}"; do
                        printf '    %s\n' "$_i" >&2
                    done
                    return 2
                fi ;;
        esac
    fi

    if declare -F lfa_usb_normalize_dev >/dev/null 2>&1; then
        _dev="$(lfa_usb_normalize_dev "$_dev")"
    elif [ -z "${_dev##*/*}" ] && [ "${_dev#/dev/}" = "$_dev" ]; then
        _dev="/dev/bus/usb/${_dev%%/*}/${_dev##*/}"
    fi
    lfa_usb_classify "$_dev"
    if [ -n "$_kind" ]; then
        lfa_usb_class_set "$_kind" "override --kind $_kind"
    elif lfa_usb_class_scan_allowed "$_scan" && [ -n "$_inst" ] && lfa_usb_class_scan_needed; then
        lfa_usb_class_scan "$_dev" "$_inst" || true
        lfa_usb_classify "$_dev"
    fi

    case "$USB_KIND" in
        serial|storage|libusb|unknown)
            if [ -z "$_inst" ]; then
                echo "[!] No guest instance is selected." >&2
                echo "    Pass -i NAME, or install one first: lfa add" >&2
                return 2
            fi ;;
    esac

    if [ -z "$_user" ] && [ "$_root" = "0" ]; then
        _user="$(lfa_appimage_user "$_inst" 2>/dev/null || echo user)"
    fi

    case "$USB_KIND" in
        serial)
            [ -n "$_baud" ] || _baud="$(lfa_usb_class_conf_get USB_TTY_BAUD)"
            [ -n "$_baud" ] || _baud=115200
            _base=(-i "$_inst")
            if [ "$_root" = "1" ]; then _base+=(--root); else _base+=(-u "$_user"); fi
            _base+=(-b "$_baud")
            _args=("${_base[@]}")
            [ ${#_cmd[@]} -gt 0 ] && _args+=(-- "${_cmd[@]}")
            _cmdstr="$(lfa_usb_class_command_string "lfa usb tty" "${_args[@]}")"
            if [ "$_dry" = "1" ] || [ "$_json" = "1" ]; then
                lfa_usb_class_emit_action serial "$_dev" "$_cmdstr" "$_json"
                return 0
            fi
            # Every serial session exports the pyserial shim; python tools
            # (esptool, Lazy-ESP32, PlatformIO) then see the bridged node.
            if [ "$_boot" = "1" ]; then
                lfa_usb_tty --action boot "${_base[@]}" || return $?
            fi
            lfa_usb_tty "${_args[@]}" ;;
        storage)
            [ ${#_cmd[@]} -gt 0 ] || _cmd=(/bin/bash -l)
            _cmdstr="$(lfa_usb_class_command_string \
                "proot-distro login ... $_inst" "${_cmd[@]}")"
            if [ "$_dry" = "1" ] || [ "$_json" = "1" ]; then
                lfa_usb_class_emit_action storage "$_dev" "$_cmdstr" "$_json"
                return 0
            fi
            lfa_usb_run_guest "$_inst" \
                "$([ "$_root" = 1 ] && echo root || echo user)" "$_user" "${_cmd[@]}" ;;
        adb)
            echo "[i] $_dev is an Android debug target (ADB interface)." >&2
            echo "    Use: lfa adb otg on   (wired USB through termux-adb)" >&2
            return 3 ;;
        unsupported|skip)
            echo "[i] $_dev is skipped by an override: $USB_REASON" >&2
            echo "    Remove the USB_DEVICE_...=skip line to use it." >&2
            echo "    Report: lfa usb info $_dev" >&2
            return 3 ;;
        unknown)
            echo "[i] $_dev is a vendor device without descriptors: $USB_REASON" >&2
            echo "    Read them once: lfa usb scan -i $_inst -d $_dev" >&2
            echo "    Report: lfa usb info $_dev" >&2
            return 3 ;;
        *)
            _args=(-i "$_inst")
            if [ "$_root" = "1" ]; then _args+=(--root); else _args+=(-u "$_user"); fi
            [ ${#_cmd[@]} -gt 0 ] && _args+=(-- "${_cmd[@]}")
            _cmdstr="$(lfa_usb_class_command_string "lfa usb attach" "${_args[@]}")"
            if [ "$_dry" = "1" ] || [ "$_json" = "1" ]; then
                lfa_usb_class_emit_action libusb "$_dev" "$_cmdstr" "$_json"
                return 0
            fi
            lfa_usb_attach "${_args[@]}" ;;
    esac
}

lfa_usb_class_emit_action() {  # $1 kind, $2 dev, $3 command, $4 json
    if [ "${4:-0}" = "1" ]; then
        printf '{"kind":"%s","device":"%s","command":"%s"}\n' \
            "$(lfa_usb_class_json_escape "$1")" \
            "$(lfa_usb_class_json_escape "$2")" \
            "$(lfa_usb_class_json_escape "$3")"
    else
        printf 'kind: %s\n' "$1"
        printf 'device: %s\n' "$2"
        printf 'command: %s\n' "$3"
    fi
}

lfa_usb_auto_mode() {
    local _what="${1:-status}" _inst="" _baud=""
    [ $# -gt 0 ] && shift || true
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _inst="$2"; shift 2 ;;
            -b|--baud)
                [ $# -ge 2 ] || { echo "[!] Missing value for $1." >&2; return 2; }
                _baud="$2"; shift 2 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    case "$_what" in
        on|enable)
            [ -n "$_inst" ] || _inst="$(lfa_usb_class_pick_instance)"
            if [ -z "$_inst" ]; then
                echo "[!] No guest instance selected. Pass -i NAME." >&2
                return 2
            fi
            lfa_usb_class_conf_set USB_INSTANCE "$_inst" || return 1
            [ -n "$_baud" ] && lfa_usb_class_conf_set USB_TTY_BAUD "$_baud"
            lfa_usb_class_conf_set USB_TYPE_MODE session || return 1
            if declare -F lfa_usb_write_auto_wrapper >/dev/null 2>&1; then
                lfa_usb_write_auto_wrapper >/dev/null 2>&1 || true
            fi
            echo "[*] USB type detection: session auto is on."
            echo "    Every LFA session classifies the attached device."
            echo "    serial:  lfa shell gets /dev/ttyUSB0"
            echo "    libusb:  /dev/bus/usb is injected as before"
            echo "    storage: the Android mount is bound; nothing is claimed"
            echo "    Android asks once per device; 'always allow' stops repeats." ;;
        off|disable)
            lfa_usb_class_conf_set USB_TYPE_MODE off || return 1
            echo "[*] USB type detection: session auto is off."
            echo "    detect/run still work; sessions use the old libusb-only behavior." ;;
        status|st|'')
            local _mode _auto _saved _over
            _mode="$(lfa_usb_class_conf_get USB_TYPE_MODE)"
            [ -n "$_mode" ] || _mode=off
            _auto="$(lfa_usb_class_conf_get USB_AUTO)"
            [ -n "$_auto" ] || _auto=0
            _saved="$(lfa_usb_class_conf_get USB_INSTANCE)"
            [ -n "$_saved" ] || _saved="$(lfa_usb_class_pick_instance)"
            echo "USB device type detection"
            echo "  mode:      $_mode (session start)"
            echo "  usb auto:  $_auto (libusb view, lfa usb enable)"
            echo "  instance:  ${_saved:-none (pass -i NAME)}"
            echo "  serial baud: $(lfa_usb_class_conf_get USB_TTY_BAUD | grep -E '^[0-9]+$' || echo 115200)"
            _over="$(grep '^USB_DEVICE_' "$(lfa_usb_class_conf_path)" 2>/dev/null || true)"
            if [ -n "$_over" ]; then
                echo "  overrides:"
                printf '%s\n' "$_over" | sed 's/^/    /'
            else
                echo "  overrides: none"
            fi
            if [ -r "$(lfa_usb_class_bridge)/last-decision.env" ]; then
                echo "  last decision:"
                sed 's/^/    /' "$(lfa_usb_class_bridge)/last-decision.env"
            else
                echo "  last decision: none yet"
            fi ;;
        *) echo "Usage: lfa usb auto on|off|status [-i NAME] [-b BAUD]" >&2; return 2 ;;
    esac
}

lfa_usb_auto_cmd() {
    case "${1:-status}" in
        --)
            shift
            lfa_usb_auto -- "$@" ;;
        on|enable|off|disable|status|st|'')
            lfa_usb_auto_mode "$@" ;;
        *)
            # Keep the old internal entry point usable by the launchers.
            lfa_usb_auto "$@" ;;
    esac
}

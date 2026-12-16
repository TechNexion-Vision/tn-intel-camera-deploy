#!/usr/bin/env bash
#
# launch_video_pipeline_ptl.sh - preview VLS-GM2 GMSL cameras on Panther Lake.
#
#   launch_video_pipeline_ptl.sh -ls                     list cameras and whether each is connected
#   launch_video_pipeline_ptl.sh vlsgm2-N [WxH] [UYVY]   preview one camera (default 1280x720)
#
# The camera is set up with media-ctl and streamed with v4l2-ctl into GStreamer.
# The Camera HAL (icamerasrc) is not used. Only GMSL links that have a camera
# get a route, so any camera may be left unplugged. Cameras on the same CSI2
# port that run at the same time must use the same size.
#
# Camera numbering: vlsgm2-1..4 are GMSL links A-D on IPU7 CSI2 port 0,
#                   vlsgm2-5..8 are GMSL links A-D on IPU7 CSI2 port 2.
#
# Media graph of one camera on GMSL link L (0-3), stream number = L:
#   sensor -> serializer -> deserializer pad 4+L -> CSI2 pad 0 -> CSI2 pad 1+L -> capture

set -eu

CSI_PORTS=(0 2)
LINKS_PER_PORT=4
FIRST_LINK_PAD=4        # deserializer pads 0-3 are CSI outputs, pads 4-7 are GMSL links A-D
MBUS_FORMAT=UYVY8_1X16

die() { echo "ERROR: $*" >&2; exit 1; }

usage() {
    cat >&2 <<EOF
Usage:
  $(basename "$0") -ls                     list cameras and whether each is connected
  $(basename "$0") vlsgm2-N [WxH] [UYVY]   preview one camera (default 1280x720)
EOF
    exit 2
}

# Routing on kernel 6.17 needs media-ctl newer than Ubuntu 24.04's (1.26).
# The camera deb installs one here; otherwise use the media-ctl in PATH.
MEDIA_CTL=/usr/libexec/ipu7-camera-ptl/media-ctl
[[ -x $MEDIA_CTL ]] || MEDIA_CTL=media-ctl

mc() { "$MEDIA_CTL" -d "$MEDIA_DEV" "$@"; }

# ---------------------------------------------------------------------------
# Reading the media graph
# ---------------------------------------------------------------------------

find_media_dev() {
    local dev
    for dev in /dev/media*; do
        if "$MEDIA_CTL" -d "$dev" -p 2>/dev/null | grep -q 'driver *intel-ipu7'; then
            echo "$dev"
            return
        fi
    done
    die "no IPU7 media device found"
}

# Print what pad $2 of entity $1 is linked to, as "entity name:pad".
# $3 is "<-" for what feeds a sink pad, or "->" for what a source pad feeds.
linked() {
    mc -p -e "$1" | awk -v pad="pad$2:" -v dir="$3" '
        $1 == pad           { here = 1; next }
        $1 ~ /^pad[0-9]+:/  { here = 0 }
        here && $1 == dir   { print }' |
        sed -E 's/^[[:space:]]*(<-|->) "([^"]+)":([0-9]+).*/\2:\3/'
}

# Look up the entities of the camera on CSI2 port $1, GMSL link $2.
# Sets CSI, DES, SER, SER_PAD, SENSOR, SENSOR_PAD and CAPTURE.
# Returns 1 when no camera is attached to that link.
find_camera() {
    local port=$1 link=$2 found
    CSI="Intel IPU7 CSI2 $port"
    DES= SER= SER_PAD= SENSOR= SENSOR_PAD= CAPTURE=

    found=$(linked "$CSI" 0 "<-")                          # e.g. "max9x a:0"
    DES=${found%:*}
    [[ -n $DES ]] || return 1

    found=$(linked "$DES" $((FIRST_LINK_PAD + link)) "<-")  # e.g. "max9x c-0:2"
    SER=${found%:*} SER_PAD=${found##*:}
    [[ -n $SER ]] || return 1

    found=$(linked "$SER" 0 "<-")                          # e.g. "vlsgm2 c-0:0"
    SENSOR=${found%:*} SENSOR_PAD=${found##*:}

    found=$(linked "$CSI" $((1 + link)) "->")              # e.g. "Intel IPU7 ISYS Capture 2:0"
    CAPTURE=${found%:*}

    [[ -n $SENSOR ]]
}

# Print the GMSL links of CSI2 port $1 that have a camera, e.g. "2 3".
connected_links() {
    local port=$1 link links=()
    for ((link = 0; link < LINKS_PER_PORT; link++)); do
        if find_camera "$port" "$link"; then
            links+=("$link")
        fi
    done
    echo "${links[@]}"
}

# Print the active routes of entity $1, one per line, e.g. "6/0 -> 0/2".
active_routes() {
    mc -p -e "$1" | awk '/\[ACTIVE\]/ { print $1, $2, $3 }'
}

# ---------------------------------------------------------------------------
# Configuring the camera
# ---------------------------------------------------------------------------

# Without kernel patch 0021, max9x leaves a GMSL link that failed to lock
# enabled in the MAX96724 LINK_CTRL register (0x06, bit L = link L). While such
# a link is enabled, the MAX96724 sends no video from any link. Clear the
# enable bit of every link without a camera. With the patch this does nothing.
disable_empty_links() {
    local des=$1 connected=$2 link subdev i2c bus addr old new
    local empty_mask=0xf
    for link in $connected; do
        empty_mask=$((empty_mask & ~(1 << link)))
    done
    ((empty_mask)) || return 0

    # The deserializer's I2C device, e.g. "1-0027" = bus 1, address 0x27.
    for subdev in /sys/class/video4linux/v4l-subdev*; do
        if [[ $(<"$subdev/name") == "$des" ]]; then
            i2c=$(basename "$(readlink -f "$subdev/device")")
        fi
    done
    [[ -n ${i2c:-} ]] || die "cannot find the I2C device of '$des'"
    bus=${i2c%-*} addr=0x${i2c#*-}

    [[ $(i2ctransfer -f -y "$bus" w2@"$addr" 0x00 0x0d r1) == 0xa2 ]] ||
        die "'$des' is not a MAX96724"

    old=$(i2ctransfer -f -y "$bus" w2@"$addr" 0x00 0x06 r1)
    new=$((old & ~empty_mask))
    ((new != old)) || return 0
    printf "Disabling empty GMSL links of '%s': LINK_CTRL 0x%02x -> 0x%02x\n" "$des" "$old" "$new"
    i2ctransfer -f -y "$bus" w3@"$addr" 0x00 0x06 "$new"
}

# Route every connected link of CSI2 port $1 through the deserializer and CSI2.
# Link L becomes stream L. Routes can only change while no camera of the port
# is streaming, so routes that are already correct are left alone.
route_links() {
    local port=$1 connected=$2 link des_routes=() csi_routes=()
    for link in $connected; do
        des_routes+=("$((FIRST_LINK_PAD + link))/0 -> 0/$link")
        csi_routes+=("0/$link -> $((1 + link))/$link")
    done

    find_camera "$port" "${connected%% *}"    # sets CSI and DES
    if [[ "$(active_routes "$DES")" == "$(printf '%s\n' "${des_routes[@]}")" &&
          "$(active_routes "$CSI")" == "$(printf '%s\n' "${csi_routes[@]}")" ]]; then
        return
    fi

    echo "Routing GMSL links [$connected] of '$DES' to '$CSI'"
    for link in $connected; do
        find_camera "$port" "$link"
        mc -R "\"$SER\" [0/0 -> $SER_PAD/0 [1]]"
    done
    mc -R "\"$DES\" [$(join_routes "${des_routes[@]}")]" ||
        die "cannot route '$DES'; is another camera of CSI2 port $port streaming?"
    mc -R "\"$CSI\" [$(join_routes "${csi_routes[@]}")]"
}

# "a -> b" "c -> d"  =>  "a -> b [1], c -> d [1]"
join_routes() {
    local route out=
    for route in "$@"; do
        out+="${out:+, }$route [1]"
    done
    echo "$out"
}

# Give every connected link of CSI2 port $1 the size WIDTHxHEIGHT. The
# deserializer keeps one format for its output pad, shared by all streams of
# the port, and a camera only starts when every routed stream and capture node
# of the port matches it. So all cameras of a port must use the same size.
# A camera that is running already ($3 is this camera's link) is left alone
# when it has the size, and is an error otherwise.
set_port_formats() {
    local port=$1 connected=$2 own_link=$3 link
    for link in $connected; do
        find_camera "$port" "$link"
        if capture_in_use; then
            [[ $link != "$own_link" ]] ||
                die "this camera is already running"
            link_has_size "$link" ||
                die "the camera on GMSL link $link of CSI2 port $port runs at another size; cameras of one port must use the same size"
            continue
        fi
        set_formats "$link"
    done
}

# Return 0 when a process has the capture node of the last find_camera open.
capture_in_use() {
    fuser -s "$(mc -e "$CAPTURE")"
}

# Return 0 when the CSI2 output of GMSL link $1 already has WIDTHxHEIGHT.
link_has_size() {
    [[ $(mc --get-v4l2 "\"$CSI\":$((1 + $1))/$1") == *"/${WIDTH}x${HEIGHT} "* ]]
}

# Set WIDTHxHEIGHT on every pad from the sensor to the capture node of GMSL
# link $1. Uses the entities found by the last find_camera call.
set_formats() {
    local link=$1 fmt="[fmt:$MBUS_FORMAT/${WIDTH}x${HEIGHT} field:none]" pad
    for pad in \
        "\"$SENSOR\":$SENSOR_PAD" \
        "\"$SER\":0/0" \
        "\"$SER\":$SER_PAD/0" \
        "\"$DES\":$((FIRST_LINK_PAD + link))/0" \
        "\"$DES\":0/$link" \
        "\"$CSI\":0/$link" \
        "\"$CSI\":$((1 + link))/$link"; do
        mc -V "$pad $fmt"
    done
    v4l2-ctl -d "$(mc -e "$CAPTURE")" \
        --set-fmt-video="width=$WIDTH,height=$HEIGHT,pixelformat=UYVY"
}

# Link the CSI2 output of every connected link of CSI2 port $1 to its capture
# node. Links cannot change while a camera of the port streams, so all of them
# are linked now, not only this camera's.
link_captures() {
    local port=$1 connected=$2 link
    for link in $connected; do
        find_camera "$port" "$link"
        mc -l "\"$CSI\":$((1 + link)) -> \"$CAPTURE\":0 [1]"
    done
}

# Use DISPLAY/XAUTHORITY from the desktop terminal. Over SSH, take them from
# the Xwayland of the user who ran sudo.
find_display() {
    [[ -n ${DISPLAY:-} && -n ${XAUTHORITY:-} ]] && return
    local user=${SUDO_USER:-} xwayland
    [[ -n $user && $user != root ]] || die "set DISPLAY and XAUTHORITY"
    xwayland=$(ps -u "$user" -o args= | awk '
        $1 ~ /Xwayland$/ { for (i = 3; i < NF; i++) if ($i == "-auth") print $2, $(i + 1) }')
    [[ -n $xwayland ]] || die "no desktop session of $user; log in on the board's screen"
    read -r DISPLAY XAUTHORITY <<<"$xwayland"
    export DISPLAY XAUTHORITY
    echo "Using desktop display $DISPLAY of $user"
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

list_cameras() {
    local port link cam=0
    for port in "${CSI_PORTS[@]}"; do
        for ((link = 0; link < LINKS_PER_PORT; link++)); do
            cam=$((cam + 1))
            if find_camera "$port" "$link"; then
                printf 'vlsgm2-%d  CSI2 port %d  link %d  connected      %s -> %s\n' \
                    "$cam" "$port" "$link" "$SENSOR" "$(mc -e "$CAPTURE")"
            else
                printf 'vlsgm2-%d  CSI2 port %d  link %d  not connected\n' "$cam" "$port" "$link"
            fi
        done
    done
}

preview_camera() {
    local name=$1 number port link connected video
    number=${name#vlsgm2-}
    port=${CSI_PORTS[(number - 1) / LINKS_PER_PORT]}
    link=$(((number - 1) % LINKS_PER_PORT))

    find_camera "$port" "$link" ||
        die "$name (CSI2 port $port, link $link) is not connected; see '$(basename "$0") -ls'"
    find_display

    connected=$(connected_links "$port")
    disable_empty_links "$DES" "$connected"
    route_links "$port" "$connected"
    set_port_formats "$port" "$connected" "$link"
    link_captures "$port" "$connected"

    find_camera "$port" "$link"
    video=$(mc -e "$CAPTURE")

    echo "$name: $SENSOR -> $SER -> $DES -> $CSI -> $video"
    echo "Previewing ${WIDTH}x${HEIGHT} UYVY; press Ctrl-C to stop"
    v4l2-ctl -d "$video" --stream-mmap --stream-to=- |
        gst-launch-1.0 -q fdsrc fd=0 \
            ! rawvideoparse format=uyvy width="$WIDTH" height="$HEIGHT" framerate=30/1 \
            ! queue ! videoconvert ! xvimagesink sync=false
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

[[ $# -ge 1 ]] || usage

# media-ctl, v4l2-ctl and i2ctransfer need root.
[[ $EUID -eq 0 ]] || exec sudo -E "$0" "$@"

MEDIA_DEV=$(find_media_dev)

case $1 in
    -ls)
        list_cameras
        ;;
    vlsgm2-[1-8])
        resolution=${2:-1280x720}
        format=${3:-UYVY}
        [[ $resolution =~ ^([0-9]+)x([0-9]+)$ ]] || usage
        WIDTH=${BASH_REMATCH[1]} HEIGHT=${BASH_REMATCH[2]}
        [[ $format == UYVY ]] || die "only UYVY is supported"
        preview_camera "$1"
        ;;
    *)
        usage
        ;;
esac

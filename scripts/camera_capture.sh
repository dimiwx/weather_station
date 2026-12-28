#!/bin/bash
# Whole-sky camera: one photo every 5 minutes, day and night (day only, 04-18 UTC, until 2026-12-26).
#
# - Day settings: automatic exposure with HDR, as before. They can't go beyond 0.06 s, so they run out of light
#   about a quarter of an hour after sunset.
# - Night settings take over when a day photo comes out too dark, and the day ones return when the sky needs less
#   than half a second again. No clock or sunset time is involved.
# - At night the exposure is set by hand (20 s at the lowest gain suits clouds lit by the city) and follows the
#   brightness of each photo, up to 60 s at gain 8. A photo that is far off is retaken at once, at most twice.
# - The camera can do one thing at a time: a lightning photo (lightning_detector2.py) fails during an exposure.

IMG_DIR="/home/dimitris/weather_station/whole_sky_camera"
PERIOD_S=300
KEEP=600                               # newest regular photos kept (~2 days, ~500 MB); THUNDER* are never deleted
LOG="/home/dimitris/camera_capture.log" # one line per photo
LOG_LINES=5000                         # beyond this, the log is cut to its newest half
SHOT="$IMG_DIR/.shot.jpg"              # hidden, so the dashboard never sees a photo that may be retaken
BEST="$IMG_DIR/.best.jpg"

mkdir -p "$IMG_DIR"

say() {   # print a status line in the window and add it to the log
    echo "$(date '+%F %T') $*" | tee -a "$LOG"
}

day_photo() {
    timeout 60 libcamera-still --width 2304 --height 1296 --metering matrix --ev -2.0 --autofocus-mode auto --hdr --quality 100 --lens-position -100.0 --awb daylight --nopreview -o "$SHOT"
}

night_photo() {   # night_photo <shutter in microseconds> <gain>
    timeout $(( $1 / 1000000 + 40 )) libcamera-still --immediate --width 2304 --height 1296 --shutter "$1" --gain "$2" --awbgains 2.0,2.0 --autofocus-mode manual --lens-position 0 --denoise cdn_off --quality 93 --nopreview -o "$SHOT"
}

# assess <photo> <day|night>: prints "<mode to use now> <retake? 0|1> <night shutter> <night gain> <median brightness>"
assess() {
    python3 - "$1" "$2" <<'PY'
import math, sys
from PIL import Image

TARGET = 130               # wanted median brightness (0-255); the median ignores small bright lights
MIN_E, MAX_E = 0.1, 480    # exposure limits in gain-seconds (480 = 60 s at gain 8)
DAY_BELOW = 0.5            # the day settings return when the sky needs less than this
# Median brightness of a night photo against its exposure relative to the others (measured 2026-12-26)
CURVE = [(0, 0.05), (14, 1.12), (28, 2.24), (58, 5.6), (98, 11.2), (152, 22.4), (206, 44.8), (250, 100), (255, 150)]


def light(m):
    for (m0, e0), (m1, e1) in zip(CURVE, CURVE[1:]):
        if m <= m1:
            f = (m - m0) / (m1 - m0)
            return e0 + f * (e1 - e0) if m1 <= 14 else math.exp(math.log(e0) + f * math.log(e1 / e0))
    return CURVE[-1][1]


im = Image.open(sys.argv[1])
exif = im._getexif()
seconds, iso = float(exif[33434]), float(exif[34855])
im.draft("L", (576, 324))
hist = im.convert("L").resize((288, 162)).histogram()
half, count, median = sum(hist) / 2, 0, 0
for median, n in enumerate(hist):
    count += n
    if count >= half:
        break

now = seconds * iso / 100
want = now * light(TARGET) / light(median)
if sys.argv[2] == "day":
    want *= 2              # HDR photos come out twice as bright as night ones at the same exposure
    mode = "night" if seconds >= 0.055 and median < 90 else "day"
    retake = mode == "night"
else:
    mode = "day" if want < DAY_BELOW else "night"
    want = min(max(want, MIN_E), MAX_E)
    retake = mode == "day" or not 0.6 <= want / now <= 1.7
want = min(max(want, MIN_E), MAX_E)

# Longer first (to 20 s), then more gain (to 4), then longer again: long exposures smear moving clouds and stars
if want <= 20 * 1.12:
    shutter, gain = want / 1.12, 1      # the sensor's lowest gain is really 1.12
elif want <= 80:
    shutter, gain = 20, want / 20
elif want <= 240:
    shutter, gain = want / 4, 4
else:
    shutter, gain = 60, want / 60
print(mode, int(retake), int(shutter * 1e6), round(gain, 2), median)
PY
}

MODE=day
SHUTTER=20000000
GAIN=1
while true; do
    START=$SECONDS
    rm -f -- "$SHOT" "$BEST"
    for attempt in 1 2 3; do
        TIMESTAMP=$(date +"%d-%m-%Y_%H:%M:%S")
        USED=$MODE
        if [ "$MODE" = day ]; then day_photo; else night_photo "$SHUTTER" "$GAIN"; fi
        if [ ! -s "$SHOT" ]; then
            say "no photo (camera busy?)"
            break
        fi
        mv -f -- "$SHOT" "$BEST"
        BEST_TIME=$TIMESTAMP
        VERDICT=$(assess "$BEST" "$USED") || { say "could not assess the photo; settings unchanged"; break; }
        read -r MODE RETAKE SHUTTER GAIN MEDIAN <<< "$VERDICT"
        say "$USED photo, brightness $MEDIAN; next: $MODE$([ "$MODE" = night ] && echo " $((SHUTTER / 1000)) ms, gain $GAIN")"
        [ "$RETAKE" = 1 ] || break
    done
    [ -s "$BEST" ] && mv -- "$BEST" "$IMG_DIR/$BEST_TIME.jpg"

    # Delete the oldest regular photos
    NON_THUNDER_IMAGES=$(ls -t "$IMG_DIR"/*.jpg 2>/dev/null | grep -v "/THUNDER")
    if [ "$(echo "$NON_THUNDER_IMAGES" | wc -l)" -gt "$KEEP" ]; then
        echo "$NON_THUNDER_IMAGES" | tail -n +$((KEEP + 1)) | xargs rm --
    fi

    if [ "$(wc -l < "$LOG")" -gt "$LOG_LINES" ]; then
        tail -n $((LOG_LINES / 2)) "$LOG" > "$LOG.tmp" && mv -- "$LOG.tmp" "$LOG"
    fi

    REST=$(( PERIOD_S - (SECONDS - START) ))
    sleep $(( REST > 30 ? REST : 30 ))
done

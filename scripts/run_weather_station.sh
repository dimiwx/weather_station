#!/bin/bash

# Launches the weather station's scripts, each in its own terminal window.
#
# It runs at every boot from the desktop's autostart (~/.config/autostart/weather-station.desktop), once the
# desktop has logged in (automatic login), because gnome-terminal needs the desktop's display. The old systemd
# service (weatherstation.service) ran before the display existed, so every terminal failed with "Cannot open
# display"; it is disabled since 2026-12-11. You can also run this by hand from a desktop terminal.
#
# If the station's scripts are already running, it lists them and launches nothing, so a second launch can't
# start a second copy of every writer. Use --force to launch anyway.
#
# NOTE: This script uses 'gnome-terminal'. If you use a different terminal emulator (like konsole, xterm,
# terminator), you will need to replace 'gnome-terminal' with the appropriate command for your system.

cd "$HOME" || exit 1

# Started from the desktop there is no terminal to show messages, so they go to a log
if [ ! -t 1 ]; then
    exec >> "$HOME/run_weather_station.log" 2>&1
fi
echo "=== $(date '+%Y-%m-%d %H:%M:%S') ==="

# Only interpreters running the scripts count, not e.g. an editor that has one open
running=$(pgrep -u "$USER" -af '^(/usr/bin/)?(python[0-9.]*|bash) ([^ ]*/)?(wind\.py|auto_usb_logger\.sh|usb_weather_logger_dual\.py|auto_plotly\.py|timeseries_plotly_optimised\.py|auto_telegram\.sh|notif_telegram\.py)( |$)')
if [ -n "$running" ] && [ "$1" != "--force" ]; then
    echo "The station's scripts are already running, so nothing was launched (use --force to launch anyway):"
    echo "$running"
    exit 1
fi

# ngrok and the uploaders need the network; give it up to a minute after login
for _ in $(seq 60); do
    ip route | grep -q '^default' && break
    sleep 1
done
ip route | grep -q '^default' || echo "No network after 60 s; launching anyway."

failed=0
launch() {   # launch <window title> <command>
    echo "Launching $1..."
    if ! gnome-terminal --title="$1" -- /bin/bash -c "$2; exec /bin/bash"; then
        echo "  FAILED: no terminal for $1"
        failed=1
    fi
}

echo "--- Launching Weather Station Scripts in New Terminals ---"
launch "Wind Data" "python wind.py"
launch "ESP32 Logger" "bash auto_usb_logger.sh"
launch "Air Quality" "python air_quality.py"
launch "Rainfall" "python rainfall2.py"
launch "Lightning Detection" "bash auto_lightning.sh"
launch "Camera Capture" "bash camera_capture.sh"
launch "Satellite Download" "bash download_satellite2.sh"
launch "WU Upload" "python upload_WU.py"
launch "Ngrok Tunnel" "ngrok http --url=weather-krini.ngrok.io 8050"

cd weather_station || exit 1
launch "Plotly Graphs" "python auto_plotly.py"
launch "Telegram Notifier" "bash auto_telegram.sh"

if [ "$failed" = 1 ]; then
    echo "--- Some scripts could NOT be launched (see above). ---"
    exit 1
fi
echo "--- All scripts have been launched in separate terminals. ---"

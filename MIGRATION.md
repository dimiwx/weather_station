# Migrating the weather station to Raspberry Pi OS Trixie (64-bit)

This inventory was taken read-only on 2026-09-25. The source system is a Raspberry Pi 4 Model B (Rev 1.2) running Raspberry Pi OS **Bullseye** arm64 (image 2024-10-22), with Python 3.9.2, kernel 6.1.21-v8+, and hostname `raspberrypi` at IP `192.168.1.11`.

The steps are:

1. Fix or note the issues listed first.
2. Run the backup checklist on the old Pi.
3. Flash Trixie.
4. Run `restore.sh`.

---

## Read these first: issues that affect the migration

1. **The station has not collected data since 2026-08-14 18:01.** No station processes are running. At boot, `weatherstation.service` runs `~/run_weather_station.sh`, which tries to open each script in a `gnome-terminal` window. No desktop exists at that point, so every launch fails with `Cannot open display` and the unit still exits `0/SUCCESS`. For this reason `restore.sh` does **not** copy that design. It creates one systemd service for each process instead (see [Restore](#restore-on-the-new-pi)).
   The Aug 14 outage started with an unclean power-off: the live CSV ends in 85 NUL bytes right after the `2026-08-14 15:00:42` row. `restore.sh` strips them from the restored copy, and the backup keeps the original untouched.
2. **No ESP32 data has arrived since late May, and the boards can't log after a reset.** The last BME280 row is from 2026-05-24 14:24, and the last light, UV, MCP9808 and LM393 rows are from 2026-05-27 06:59. The ESP32s report over **USB serial**, read by `~/usb_weather_logger_dual.py` (last edited 2026-05-30). Nothing launches that script. The probe on 2026-09-25 found:
   - **UV/light/rain board: alive**, on USB port `1-1.4` (currently `ttyUSB3`). It runs a "USB/SENSOR MODE" firmware with Wi-Fi off, and prints `Time not set yet (no valid UTC). Not writing CSV.` every 5 s. It writes no data until its clock is set, and nothing on the Pi sets it. The clock used to be set by Thonny, whose config has `sync_time = True` and `local_rtc = True`, so it was set to **Athens local time**. Every reset or power loss wipes the clock, and logging stops until someone reconnects with Thonny. The probe itself reset this board.
   - **Temperature board (BME280 + MCP9808): on USB port `1-1.2`, powered, but not logging.** Its place was found by elimination. Opening its port produced no output, not even the ROM boot message that the identical UV board printed. During the Modbus poll, though, it sent back `84 84 84 …` as the request went out. That is garbled echo at the wrong baud rate, so something on the board's serial line is alive. The most likely states are:
     - sitting at an idle MicroPython prompt (its program crashed or ended), or
     - stuck in the old Wi-Fi firmware's silent `while not wlan.isconnected()` loop.

     The Modbus bytes may also have interrupted whatever it was running, which is harmless: it wasn't producing data, and a reset restores it. To see which, open `/dev/ttyUSB2` at 115200 in Thonny, or press its EN/RST button while listening. A live ESP32 always prints `ets … rst:` on reset.
   - **Neither board's current firmware is saved on the Pi.** `~/main_temp.py` and `~/main_rad.py` are the old Wi-Fi versions. Backup step 4 pulls the firmware off the board that still works.

   `restore.sh` runs the logger as `ws-esp32` on `/dev/ws-esp32-rad` and `/dev/ws-esp32-temp`, with `--input-tz Europe/Athens` to match Thonny's local-time clock. Before 2026-09-29 the script's default was `Europe/Rome`, an hour off; it's now `Europe/Athens`. The Wi-Fi/TCP path (`listen.py`, sending to `192.168.1.6`) is not restored.
3. **The `ttyUSB` numbers swap between boots.** The two CP2102 adapters (`10c4:ea60`) both report the serial `0001`, and the two FT232R adapters (`0403:6001`) both report `A5069RR4`. So `/dev/serial/by-id` can't tell either pair apart, and only the physical USB port can. The FT232Rs also log `Unable to read latency timer: -32`, which is typical of clone chips. The numbers are assigned by whichever driver loads first. On the boot where `wind.py` was written, the CP2102s came up first, which made the vane `ttyUSB2` and the anemometer `ttyUSB3`. On the current boot the FTDI driver won, `ttyUSB3` is now an ESP32, and even the old launcher would poll the wrong devices. Identified on 2026-09-25:

   | USB port | Adapter | Now | Device | How identified |
   |---|---|---|---|---|
   | `1-1.1` | FT232R | `ttyUSB0` | **Wind vane** | Modbus: register 0 = 2 (sector E), register 1 = 90° |
   | `1-1.3` | FT232R | `ttyUSB1` | **Anemometer** | Modbus: register 0 = 0 (speed × 10, calm) |
   | `1-1.4` | CP2102 | `ttyUSB3` | **ESP32 UV/light/rain board** | Its own serial output |
   | `1-1.2` | CP2102 | `ttyUSB2` | **ESP32 temperature board** | By elimination; echoes input, prints nothing |

   The `USB_PORTS` table in `restore.sh` holds this mapping. On the new Pi, udev creates `/dev/ws-windvane`, `/dev/ws-anemometer`, `/dev/ws-esp32-rad` and `/dev/ws-esp32-temp`. Since 2026-09-29, `~/wind.py` and `~/usb_weather_logger_dual.py` on the old Pi address the devices by their `/dev/serial/by-path/…usb-0:1.X…` names. Those are stable across boots, and on the same Pi 4 hardware they're identical after the migration. **Keep every device in the same USB socket** on the new Pi.
4. **There is no working off-site backup.** `~/drive_backup.py` uploads `~/weather_station/weather_station.db`, which is the stale 4.8 MB copy last written in Aug 2025, not the live `~/weather_station.db` (1.8 GB). It isn't scheduled either. An rclone `gdrive:` remote is configured, but it's only ever mounted by hand.
5. **Secrets are in git history and in plain-text source files.** Earlier commits in this repo contain the Telegram bot token, so revoke it in @BotFather and put the new token in `.env`. The following files hardcode credentials: `upload_WU.py` (Weather Underground station key), `weather_station/nowcast.py` (Gemini key), `weather_station/timeseries_plotly.py`, `wind_wunder.py`, and `main_temp.py`/`main_rad.py` (Wi-Fi). The backup keeps them as they are, so treat the backup drive as sensitive.

---

## Current system inventory

### Apt packages you added

`apt-mark showmanual` lists 393 packages. 304 of them date from the 2024-10-22 image, and most of the rest are routine upgrades. The packages you actually added are:

| Group | Packages | On Trixie |
|---|---|---|
| Used by the station | `python3-ephem`, `python3-usb`, `python3-configobj`, `libnetcdf-dev`, `libfreetype6-dev`, `rclone`, `ngrok` (third-party repo), `git` | Install (`libfreetype6-dev` → `libfreetype-dev`) |
| Hardware (manual, but part of the image) | `i2c-tools`, `python3-smbus`, `python3-rpi.gpio`, `pigpio` (disabled), `python3-gpiozero`, `python3-picamera2`, `libcamera-apps` | Install (`python3-rpi-lgpio` replaces RPi.GPIO, `rpicam-apps` replaces libcamera-apps) |
| Tools | `ffmpeg`, `imagemagick`, `libimage-exiftool-perl`, `sqlitebrowser`, `gdal-bin`, `hdparm`, `net-tools`, `p7zip-full`, `unzip`, `onboard` | Optional (`INSTALL_EXTRAS=1`) |
| Only used by the broken launcher | `gnome-terminal` | Not needed |
| Installed but unused | `postgresql` (only the default `postgres` database), `nginx` (default page on :80), `weewx` (purged; leftovers remain in `/usr/local/lib/python3.9/dist-packages` and `/etc/systemd/system/weewx.service`), `libpolkit-gobject-1-dev` | Skip |
| Remote access | `teamviewer-host` (repo), `anydesk` (service currently failing), `nomachine` (.deb), `claude-desktop` (repo) | Reinstall by hand if you want them |

The third-party apt repos in use are `ngrok-agent.s3.amazonaws.com buster main`, `linux.teamviewer.com`, and `downloads.claude.ai/claude-desktop`.

### Python

- **There are no virtualenvs or conda installs.** The only `pyvenv.cfg` on the system belongs to Thonny's MicroPython tool, under `~/.cache/pipkin`.
- Everything is installed with `pip --user` into `~/.local/lib/python3.9`: 123 packages, with the full list saved to `system/pip-user-freeze.txt` in the backup. Trixie ships Python 3.13, so these can't be reused. Several pins are too old for 3.13, for example `numpy==2.0.2`.
- **Packages the station scripts actually import:** dash, plotly, pandas, numpy, matplotlib, scipy, xarray, netCDF4, cartopy, cdsapi, MetPy, python-telegram-bot, python-dotenv, google-generativeai, SQLAlchemy, requests, imageio, ephem, Pillow, Adafruit-Blinka + adafruit-circuitpython-pm25, RPi.GPIO, smbus, pyserial, minimalmodbus (wind), modbus-tk (DFRobot rain library), and PyDrive2 (`drive_backup.py`).
- **Installed but not needed:** `board==1.0`, an unrelated PyPI package that shadows Blinka's `board` module and must not be reinstalled. Also `RPi-AS3935`, `opencv-python`, `openmeteo-requests`, `psycopg2-binary`, `DateTime`, and `bluezero` (which isn't installed, so `listen_BLE.py` can't run today).
- `requirements.txt` and `Procfile` in this repo are for the old Heroku deployment and don't describe the Pi.

### Crontab (user `dimitris`; root has none)

| Schedule (local time) | Script | Log |
|---|---|---|
| 04:30, 10:30 | `plot_skewt.py` | `cron.log` |
| 08:00 | `get_anomaly.py` | `cron.log` |
| every 30 min | `upload_database_weather_station.py` | `cron.log` |
| 08:00, 12:30, 17:00, 20:00 | `nowcast.py` | none |
| 07:00, 19:00 | `7-day_forecast.py` | none |

Every entry runs `/usr/bin/python3 /home/dimitris/weather_station/<script>` with cwd `~`. Because the DB uploader uses a relative path, the live database is `~/weather_station.db`. `restore.sh` keeps that behaviour and only swaps in the venv's Python.

### Systemd services you created

- `weatherstation.service`: enabled, broken (see the first issue above), and not restored.
- `weewx.service`: disabled, left over from the purged package.
- `anydesk.service` and `teamviewerd.service` come from vendor packages.
- There are no user units, no `rc.local` additions, and no desktop autostart entries. LightDM autologin for `dimitris` is on.

### Boot config (`/boot/config.txt` → `/boot/firmware/config.txt` on Trixie)

These are the non-default lines:

```
dtparam=i2c_arm=on        # I²C bus 1
dtparam=spi=off
camera_auto_detect=0
dtoverlay=imx708          # Camera Module 3 (Wide), set explicitly
enable_uart=0             # GPIO14 is used by the fan
dtoverlay=gpio-fan,gpiopin=14,temp=80000
gpu_mem=256               # has no effect with KMS; not carried over
hdmi_force_hotplug=1
```

`/etc/modules` loads `i2c-dev`. The `dimitris` user is in the `i2c`, `gpio`, `spi`, `dialout` and `video` groups.

### Hardware map

| Sensor | Bus | Address / pin / port | Script |
|---|---|---|---|
| PMSA003I | I²C-1 | `0x12` | `~/air_quality.py` |
| SEN0575 rain gauge (I²C mode) | I²C-1 | `0x1D` | `~/rainfall2.py` + `DFRobot_RainfallSensor.py` |
| AS3935 lightning | I²C-1 + IRQ | `0x03` (below the range `i2cdetect` scans), IRQ on physical pin 11 = GPIO17 (`GPIO.BOARD`) | `~/lightning_detector2.py` + `DFRobot_AS3935_Lib.py` |
| ESP32 UV/light/rain board | USB CP2102, 115200 baud | USB port `1-1.4` (**verified**) | `~/usb_weather_logger_dual.py` |
| ESP32 temperature board (BME280, MCP9808) | USB CP2102, 115200 baud | USB port `1-1.2` (by elimination; not logging) | `~/usb_weather_logger_dual.py` |
| Anemometer (Modbus RTU, slave 1, 4800 baud, register 0 = m/s × 10) | USB FT232R | USB port `1-1.3` (**verified**) | `~/wind.py` |
| Wind vane (Modbus RTU, slave 1, 4800 baud, register 0 = sector, register 1 = degrees) | USB FT232R | USB port `1-1.1` (**verified**) | `~/wind.py` |
| Camera Module 3 Wide | CSI | `imx708` overlay | `~/camera_capture.sh` (`libcamera-still`) |
| Case fan | GPIO14 | `gpio-fan` overlay, on at 80 °C | n/a |
| ESP32 legacy path | Wi-Fi TCP | firmware still sends to `192.168.1.6:12345` | `listen.py` (not restored) |

### Breadboard wiring (rain gauge and lightning detector)

Both sensors share I²C bus 1 through a breadboard: nine wires from the sensors to the breadboard, five from the breadboard to the Pi. Pin numbers are physical. Pin 1 is at the end of the header farthest from the USB ports, in the inner row.

| Breadboard row | SEN0575 rain gauge | AS3935 lightning (SEN0290) | Raspberry Pi 4 |
|---|---|---|---|
| Power | `+` | `VCC` / `+` | pin 1 (3.3 V) |
| Ground | `-` | `GND` / `-` | pin 9 (any GND pin works) |
| Data (SDA) | `D/T` | `SDA` / `D` | pin 3 (GPIO2) |
| Clock (SCL) | `C/R` | `SCL` / `C` | pin 5 (GPIO3) |
| Interrupt | none | `IRQ` | pin 11 (GPIO17) |

- Unplug the Pi's power before moving any wires.
- Use 3.3 V, not 5 V: the AS3935 board's signals are as high as its supply, and 5 V can damage the Pi's pins.
- Leave the small switches on both sensors as they are; they set the address and mode the scripts expect.
- SDA, SCL and IRQ are confirmed: both sensors answered every read on 2026-12-28 after being rewired, and the IRQ wire was checked by eye. Which 3.3 V and GND pins are actually used wasn't recorded; pins 1 and 9 are the suggested ones.
- To check: `raspi-gpio get 2,3` should show both lines at `level=1` when idle. Both stuck at 0 means a wiring fault (as on 2026-12-27). `i2cdetect -y 1` should show the gauge at `1d`; it doesn't scan `0x03`, so test the AS3935 with `python3 -c "import smbus; print(smbus.SMBus(1).read_byte_data(0x03, 0))"`, which prints a number if it answers.
- After rewiring without a reboot, start `rainfall2.py` and `auto_lightning.sh` again if they have stopped.

### ngrok

- Version 3.39.11, installed at `/usr/local/bin/ngrok` from the `ngrok` apt package.
- Config is `~/.config/ngrok/ngrok.yml` (version 3). It contains only the authtoken.
- The tunnel is started by hand with `ngrok http --url=weather-krini.ngrok.io 8050`, which serves the Dash app on port 8050.

### Where the data and secrets live

| Path | Size | What |
|---|---|---|
| `~/weather_station.db` | 1.8 GB | **Live** SQLite DB, table `station_readings` |
| `~/weather_station/weather_station_data.csv` | 23 MB | Live CSV that every writer appends to (current period, since 2026-04-01) |
| `~/weather_station/raw_data_months/` | 98 MB | Archived monthly CSVs |
| `~/weather_station/temp_anomaly_map/`, `upper_air_soundings/`, `satellite_latest/`, `whole_sky_camera/`, `nowcasts/`, `7-day_forecast/` | ≈ 530 MB | Generated products |
| `~/weather_station/*.nc` | 43 MB | T850 climatology for 1975–2005 (slow to download again) |
| `~/weather_station/.git` | 500 MB | Repo, with a lot of work not yet committed |
| `~/*.py`, `~/*.sh` | small | **Live sensor scripts**, DFRobot/Adafruit libraries, ESP32 firmware (`main_*.py`, `boot.py`, `*.bin`) |
| `~/weather_station/.env` | — | `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` |
| `~/.config/ngrok/ngrok.yml` | — | ngrok authtoken |
| `~/.cdsapirc` | — | Copernicus CDS key (`get_anomaly.py`) |
| `~/.config/rclone/rclone.conf` | — | Google Drive remote `gdrive:` |
| `~/client_secrets.json` | — | Google OAuth client for PyDrive2 |
| `~/.ssh/` | — | SSH keys |
| `/etc/wpa_supplicant/wpa_supplicant.conf` | — | Wi-Fi credentials |

Including everything, `/home/dimitris` is 4.6 GB, of which `.cache` is 505 MB.

---

## What is different on Trixie

- **The boot config moves** to `/boot/firmware/config.txt`.
- **Python is 3.13 and follows PEP 668**, so `pip install --user` into the system Python is blocked. `restore.sh` creates `~/.venvs/weather-station` with `--system-site-packages`. The heavy scientific stack (numpy, pandas, scipy, matplotlib, cartopy, netCDF4, xarray) comes from apt, which avoids hour-long builds on the Pi. Only packages that apt doesn't have or ships too old come from pip.
- **GPIO:** the `RPi.GPIO` module is provided by `python3-rpi-lgpio`, a drop-in replacement built on lgpio. The AS3935 IRQ edge detection should work unchanged, but test it.
- **Camera:** `libcamera-*` has been renamed to `rpicam-*`. `restore.sh` adds a `libcamera-still` → `rpicam-still` symlink if the old name is missing, so `camera_capture.sh` keeps working.
- **Networking is NetworkManager**, so `wpa_supplicant.conf` isn't used. Set up Wi-Fi in Raspberry Pi Imager, or with `nmcli`.
- **Services:** each long-running process gets its own `ws-*.service` unit, grouped under `weather-station.target`. The units have `Restart=always` and need no display or gnome-terminal, which replaces the `auto_*.sh` / `auto_plotly.py` restart loops.

---

## Identify the USB devices (before migrating)

**Done on 2026-09-25.** The results are in the table under issue 3 and in `USB_PORTS` in `restore.sh`. Repeat these steps only if you re-cable anything.

Run them on the old Pi with no station scripts running, since the ports must be free. The commands use the stable `/dev/serial/by-path` names, so they work whatever the `ttyUSB` numbers are on a given boot.

```bash
bp() { echo /dev/serial/by-path/platform-fd500000.pcie-pci-0000:01:00.0-usb-0:$1:1.0-port0; }
```

**1. Poll the ports that aren't known ESP32s as wind sensors.** This sends the same Modbus requests `wind.py` sends every 31 s:

```bash
for u in 1.1 1.2 1.3; do python3 - "$(bp $u)" "1-$u" <<'EOF'
import sys, minimalmodbus
i = minimalmodbus.Instrument(sys.argv[1], 1); i.serial.baudrate = 4800; i.serial.timeout = 1
for reg in (0, 1):
    try: print(sys.argv[2], f"register {reg} =", i.read_register(reg, 0))
    except Exception as e: print(sys.argv[2], f"register {reg}: no answer ({type(e).__name__})")
EOF
done
```

Read the results like this:

- The **vane** answers with the sector (0–7) on register 0 and the angle (0–359) on register 1. The values change when you turn the vane.
- The **anemometer** answers on register 0 with speed × 10, which changes when you spin the cups.
- A port that doesn't answer valid Modbus is the **temperature ESP32**, or nothing. `InvalidResponseError` means bytes came back, so a device is there. `NoResponseError` means nothing answered at all.

Garbled bytes at the wrong baud rate can occasionally look like Ctrl-C to a MicroPython board and stop its program. That's harmless, and a reset brings it back.

**2. Check the temperature ESP32** on port `1-1.2`. Listen while you press the board's EN/RST button:

```bash
python3 -c "import serial,sys,time; s=serial.Serial(sys.argv[1],115200,timeout=1); t=time.time()
while time.time()-t<30: l=s.readline(); l and print(l.decode('utf-8','replace').rstrip())" "$(bp 1.2)"
```

A live ESP32 prints `ets … rst:…` after the reset, whatever firmware it runs. Then:

- **CSV lines or "Time not set yet"** mean the board runs the USB firmware.
- **Nothing after the boot messages** points to the old Wi-Fi firmware, stuck waiting for Wi-Fi.
- **No boot messages at all** means the ESP32 itself is dead.

**3. Record the results** in `USB_PORTS` at the top of `restore.sh`. Then update the `/dev/serial/by-path/…` port lines in `~/wind.py` and the `DEFAULT_PORT_*` lines in `~/usb_weather_logger_dual.py`.

---

## Backup checklist (run on the old Pi)

Use an **ext4** USB drive if you can. exFAT also works, and `restore.sh` fixes secret permissions either way. Avoid FAT32: it caps files at 4 GB, and the DB keeps growing. Replace `BACKUP` with the drive's label.

```bash
B=/media/dimitris/BACKUP/pi-backup-$(date +%F)
mkdir -p "$B/system" "$B/home"
```

- [ ] **1. Commit or stash repo work if you want it in git.** This is optional, because the rsync below captures the working tree anyway. Strip the hardcoded keys first.
- [ ] **2. Copy the home directory.** This includes dotfiles and secrets, but skips the cache and the live DB, which gets its own step:
  ```bash
  rsync -aHAX --info=progress2 --exclude='.cache/' --exclude='/weather_station.db' /home/dimitris/ "$B/home/"
  ```
- [ ] **3. Make a consistent copy of the live SQLite DB** using SQLite's online backup API, which is safe even if cron writes during the copy:
  ```bash
  python3 -c "import sqlite3; s=sqlite3.connect('/home/dimitris/weather_station.db'); d=sqlite3.connect('$B/home/weather_station.db'); s.backup(d); d.close(); print('ok')"
  python3 -c "import sqlite3; print(sqlite3.connect('$B/home/weather_station.db').execute('pragma integrity_check').fetchone())"
  ```
- [ ] **4. Pull the ESP32 firmware off the working board.** The USB-mode firmware exists only on the board itself. `mpremote` stops the running program to do the copy, and the final `reset` restarts it. After the reset the clock is lost again; it was already unset, so nothing changes. You can also use Thonny's file browser to copy it:
  ```bash
  pip3 install --user mpremote
  P=/dev/serial/by-path/platform-fd500000.pcie-pci-0000:01:00.0-usb-0:1.4:1.0-port0   # UV/light/rain board
  mkdir -p "$B/home/esp32_firmware/rad"
  ~/.local/bin/mpremote connect "$P" fs ls
  for f in $(~/.local/bin/mpremote connect "$P" fs ls | awk 'NR>1 && $2 ~ /\.py$/ {print $2}'); do
      ~/.local/bin/mpremote connect "$P" fs cp ":$f" "$B/home/esp32_firmware/rad/$f"
  done
  ~/.local/bin/mpremote connect "$P" reset
  ```
  Repeat this for the temperature board if step 2 of [Identify the USB devices](#identify-the-usb-devices-before-migrating) shows that it's alive.
- [ ] **5. Save the system state** that isn't in the home directory:
  ```bash
  crontab -l                          > "$B/system/crontab.txt"
  apt-mark showmanual                 > "$B/system/apt-manual.txt"
  pip3 list --user --format=freeze    > "$B/system/pip-user-freeze.txt"
  cp /boot/config.txt /boot/cmdline.txt /etc/systemd/system/weatherstation.service "$B/system/"
  cp /etc/apt/sources.list.d/*.list "$B/system/"
  sudo cp /etc/wpa_supplicant/wpa_supplicant.conf "$B/system/" && sudo chown dimitris: "$B/system/wpa_supplicant.conf"
  ls -l /dev/serial/by-path/ /dev/serial/by-id/ > "$B/system/usb-serial-map.txt"
  i2cdetect -y 1                      > "$B/system/i2cdetect.txt"
  ```
- [ ] **6. Check the backup:**
  ```bash
  du -sh "$B/home" "$B/home/weather_station.db"   # expect ≈ 4 GB and ≈ 1.8 GB
  ls "$B/home/weather_station/.env" "$B/home/.config/ngrok/ngrok.yml" "$B/home/.cdsapirc" "$B/system/crontab.txt"
  ```
- [ ] **7. Lock down the backup** with `chmod -R go-rwx "$B"`. It contains tokens and keys.
- [ ] **8. Optionally copy it off-site** with `rclone copy "$B" gdrive:pi-backups/$(basename "$B") --progress`.
- [ ] **9. Write down the physical setup.** Label each USB cable with its device and socket, following the `USB_PORTS` table you filled in. Photograph the GPIO header wiring.
- [ ] **10. Keep the old SD card unchanged** until the new system has been collecting data for a few days.

---

## Restore (on the new Pi)

1. Flash **Raspberry Pi OS (64-bit) Trixie** with Raspberry Pi Imager. In the customisation settings:
   - Set the **username to `dimitris`**, because every script hardcodes `/home/dimitris`.
   - Set up Wi-Fi.
   - Enable SSH.
   - Set the locale to `Europe/Athens`.
2. Plug every USB-serial device into the same socket it used on the old Pi, following the table under issue 3 and `USB_PORTS` in `restore.sh`. Then plug in the backup drive and run:
   ```bash
   B=/media/dimitris/BACKUP/pi-backup-YYYY-MM-DD
   bash "$B/home/weather_station/restore.sh" "$B"
   ```
   The script:
   1. Installs the apt packages.
   2. Enables I²C.
   3. Adds the camera and fan overlays.
   4. Adds udev rules for the USB-serial devices, from `USB_PORTS`.
   5. Restores the station files and secrets.
   6. Builds the venv.
   7. Installs and configures ngrok.
   8. Checks that `wind.py` uses stable port names (`by-path` or `/dev/ws-*`), switching an old `ttyUSB` copy to `/dev/ws-*`. Then writes and enables the `ws-*` services. If `wind.py` couldn't be switched, `ws-wind` is left disabled.
   9. Restores the crontab.

   It's safe to run again. It prints anything that failed at the end. Set `INSTALL_EXTRAS=0` to skip the optional tools.
3. **Reboot.** This is needed for the overlays and group changes, and brings every service up.
4. Verify:
   ```bash
   systemctl list-units 'ws-*'                       # all should be active (running)
   journalctl -u ws-wind -u ws-lightning -f          # watch sensor output
   journalctl -u ws-esp32 -f                         # "Time not set yet" until the clock is set, see step 5
   i2cdetect -y 1                                    # expect 12 and 1d
   ls -l /dev/ws-*                                   # one symlink per USB_PORTS entry
   tail -f ~/weather_station/weather_station_data.csv
   curl -sI http://localhost:8050 | head -1
   ```
   Everyday operation: `sudo systemctl restart weather-station.target` restarts everything, and `sudo systemctl stop ws-telegram` stops a single service.
5. **Set the ESP32 clocks.** Until the clock-setting gap below is fixed, stop the logger with `sudo systemctl stop ws-esp32`. Connect to each board once in Thonny, which is set to sync the clock to local time, close Thonny, then run `sudo systemctl start ws-esp32`. Repeat this after every power cut.
6. If `restore.sh` warned that `ws-wind` wasn't enabled, set `anemometer_port = '/dev/ws-anemometer'` and `wind_vane_port = '/dev/ws-windvane'` in `~/wind.py` by hand, then run `sudo systemctl enable --now ws-wind`.

## Open questions to settle before cut-over

- **How should the ESP32 clocks be set?** This is the real reason ESP32 logging is fragile. The USB firmware won't log until its clock is valid, and today only Thonny sets it. Any reset or power cut stops ESP32 data until someone connects by hand. There are three ways to fix it:
  - The logger sends the Pi's UTC time to the board when it connects. This needs a small firmware change to accept a time line on stdin.
  - The firmware accepts that time line and stores it in the RTC.
  - An RTC module (DS3231) on each board keeps the time through resets.

  If the time is set from the Pi in **UTC**, switch the `ws-esp32` unit to `--input-tz UTC`.
- **What is the temperature ESP32 on `1-1.2` running?** It's powered and echoes input, but prints nothing and didn't log on reset (see issue 2 at the top). Step 2 of [Identify the USB devices](#identify-the-usb-devices-before-migrating) answers this. If it's on the old Wi-Fi firmware, it needs the USB firmware from the UV board, adapted for BME280 + MCP9808.
- **Why does the UV/light/rain board's serial output contain junk?** Twice in 150 s, a burst of 64 bytes of junk came through right before a message. It could be electrical noise on the cable, or a brown-out. Worth watching once logging resumes.
- **One missing board stops that board's feed until the next restart.** If one ESP32 port is missing at startup, the logger drops that reader thread, and the other board keeps logging. That board's feed only comes back when the service restarts.
- **Should `drive_backup.py` back up the live `~/weather_station.db` on a schedule,** or should `rclone copy` do it? At 1.8 GB and growing, Google Drive quota may be the constraint.
- **Do you still want `postgresql`, `nginx`, AnyDesk, TeamViewer or NoMachine?** The station doesn't need any of them, so `restore.sh` doesn't install them.

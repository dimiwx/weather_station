import time
import gc
from machine import Pin, SoftI2C
import bme280_float

gc.collect()

"""
ESP32 USB logger (no Wi-Fi):
- BME280 (I2C) + MCP9808 (I2C)
- Prints one CSV line every N seconds over USB serial

CSV format (9 columns):
1 timestamp from the board's clock (Athens local time once Thonny has set it, 2000-01-01... until then). Since
  2026-12-11 the Pi's logger stamps each row with the Pi's own time, so the board's clock doesn't matter.
2 bme_temp_C
3 bme_rh_pct
4 bme_pres_hPa
5-8 empty
9 mcp_temp_C

Changes of 2026-12-11:
- While the BME280 is missing, it is looked for again every BME_RETRY_CYCLES cycles. Before, it was only looked
  for at power-up, so a sensor missing then stayed missing until the board was restarted. After BME_LOST_AFTER
  failed reads in a row it counts as missing, so when it answers again it is initialised afresh (calibration
  data included, in case it was replaced). Each change is printed once, not an error line every cycle.
- An MCP9808 read that fails or gives exactly 0.00 (what an I2C glitch on this board gives) is repeated once,
  50 ms later. A genuine 0.00 reads about 0 again and is kept; the Pi's logger also filters 0.00 glitches.
- The I2C clock is 50 kHz instead of 100 kHz, for more margin on the long cable to the sensors (slower edges
  tolerate more cable capacitance and weaker pull-ups). It won't cure the BME280's dropouts when it gets wet.
"""

# ----------------------------
# CONFIG
# ----------------------------
SCL_PIN = 22
SDA_PIN = 21
I2C_FREQ = 50_000           # 100_000 until 2026-12-11 (see above)

MCP9808_ADDR = 0x18
BME_ADDR_CANDIDATES = (0x76, 0x77)
BME_CHIP_ID = 0x60          # register 0xD0 of a BME280 (a BMP280, which has no humidity, gives 0x58)
BME_RETRY_CYCLES = 5        # while the BME280 is missing, look for it every this many cycles (~9 min)
BME_LOST_AFTER = 3          # failed reads in a row before the BME280 counts as missing

MEASUREMENT_PERIOD_S = 110  # as your original

i2c = SoftI2C(scl=Pin(SCL_PIN), sda=Pin(SDA_PIN), freq=I2C_FREQ)


def find_bme():
    """(address, BME280 object) of a BME280 that answers, or (None, None)."""
    for addr in BME_ADDR_CANDIDATES:
        try:
            if i2c.readfrom_mem(addr, 0xD0, 1)[0] != BME_CHIP_ID:
                continue
            return addr, bme280_float.BME280(i2c=i2c, address=addr)
        except Exception:
            continue
    return None, None


def read_mcp9808_temperature(i2c_bus, addr):
    """
    MCP9808 temperature register 0x05 (2 bytes).
    Temp (°C) = (raw & 0x0FFF) / 16.0, subtract 256 if sign bit set.
    """
    try:
        data = i2c_bus.readfrom_mem(addr, 0x05, 2)
    except OSError as e:
        print("MCP9808 read error:", e)
        return None

    temp_raw = (data[0] << 8) | data[1]
    temp = (temp_raw & 0x0FFF) / 16.0
    if temp_raw & 0x1000:
        temp -= 256
    return temp


def strip_unit(s, unit):
    """
    bme280_float returns strings like '24.6C', '1013.2hPa', '45.2%'.
    This removes the unit safely.
    """
    if s is None:
        return ""
    s = str(s).strip()
    if s.endswith(unit):
        s = s[: -len(unit)]
    return s.strip()


def get_timestamp_local():
    """
    Returns timestamp as 'YYYY-MM-DD HH:MM:SS' using time.localtime().

    In MicroPython, localtime() is just the device RTC: Athens local time once Thonny has set it, counting from
    2000-01-01 after a power cycle until then. The Pi's logger stamps rows with its own time (since 2026-12-11).
    """
    t = time.localtime()
    return "{:04d}-{:02d}-{:02d} {:02d}:{:02d}:{:02d}".format(t[0], t[1], t[2], t[3], t[4], t[5])


def main(max_cycles=None):
    """The measurement loop (max_cycles: only for testing off the board)."""
    print("I2C addresses found:", [hex(a) for a in i2c.scan()])
    bme_addr, bme = find_bme()
    if bme is None:
        print("ERROR: BME280 not found at 0x76/0x77. Check wiring/address. "
              "Looking for it again every {} cycles.".format(BME_RETRY_CYCLES))
    else:
        print("Using BME280 address:", hex(bme_addr))
    bme_failures = 0

    print("Starting measurement loop (USB serial CSV output)...")
    cycle = 0
    while max_cycles is None or cycle < max_cycles:
        cycle += 1
        ts = get_timestamp_local()

        # --- BME280 ---
        if bme is None and cycle % BME_RETRY_CYCLES == 0:
            bme_addr, bme = find_bme()
            if bme is not None:
                print("BME280 found at {}: reading it again".format(hex(bme_addr)))
        bme_temp = ""
        bme_hum = ""
        bme_pres = ""
        if bme is not None:
            try:
                # Many BME280 libs: (temp, pressure, humidity)
                t_str, p_str, h_str = bme.values
                bme_temp = strip_unit(t_str, "C")
                bme_pres = strip_unit(p_str, "hPa")
                bme_hum  = strip_unit(h_str, "%")
                bme_failures = 0
            except Exception as e:
                print("BME280 read error:", e)
                bme_failures += 1
                if bme_failures >= BME_LOST_AFTER:
                    print("BME280 lost after {} failed reads in a row; looking for it again every {} cycles"
                          .format(BME_LOST_AFTER, BME_RETRY_CYCLES))
                    bme = None
                    bme_failures = 0

        # --- MCP9808 ---
        mcp_temp = read_mcp9808_temperature(i2c, MCP9808_ADDR)
        if mcp_temp is None or mcp_temp == 0.0:
            # A bus glitch fails or reads exactly 0.00; read once more. A genuine 0.00 reads about 0 again.
            time.sleep_ms(50)
            again = read_mcp9808_temperature(i2c, MCP9808_ADDR)
            if again is not None:
                mcp_temp = again
        mcp_temp_str = "{:.2f}".format(mcp_temp) if mcp_temp is not None else ""

        # --- CSV row (9 columns) ---
        # timestamp, bme_temp, bme_hum, bme_pres, "", "", "", "", mcp_temp
        csv_row = "{},{},{},{},,,,,{}".format(ts, bme_temp, bme_hum, bme_pres, mcp_temp_str)

        # The first USB packet after the long pause sometimes arrives corrupted (64 garbage bytes; once the end of
        # the output was lost instead). When the CSV row was printed alone, that destroyed it. Throwaway lines before
        # and after the row take the hit; the Pi logger ignores lines starting with "PAD". (2026-11-22)
        print("PAD " + "-" * 96)
        print(csv_row)
        print("PAD " + "-" * 96)

        gc.collect()
        if max_cycles is None:
            time.sleep(MEASUREMENT_PERIOD_S)


if __name__ == "__main__":
    main()

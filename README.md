# uConsole CM5 — Hacker Gadgets AIO v2 Setup

Modular, OS-aware installation and diagnostics script for the **Hacker Gadgets AIO v2 Board** on the **ClockworkPi uConsole with Raspberry Pi CM5 Lite**.

Support my work here: https://linktr.ee/majorfinding

Tested and optimized for:
- **Parrot Security OS 7.5 (`echo` / Debian 13 base, ARM64)**
- **Debian 13 (`trixie`, ARM64)**

## Why a Dedicated Setup Repo (Instead of a Fork)?

- **Always up-to-date upstream `aiov2_ctl` (slim core + tray):** The script clones or updates the official `hackergadgets/aiov2_ctl` repository directly and runs `sudo python3 ./aiov2_ctl.py --install --only core,tray --yes` so it stays non-interactive and installs only the CLI, power rails, and tray without pulling in the full experimental *uConsole Ops* suite.
- **Theoretical preflight (`--dry-run`):** Checks OS, CM5 `gpiomem*` permissions, user groups, GitHub reachability, and simulates **all** APT packages upfront via `apt-get install --simulate` without touching a single file.
- **Clean CM5 GPIO access without Root GUI or SUID hacks:** Installs the proper `udev` rule for `/dev/gpiomem*` (`rpi-gpiomem`) + `gpio` group. No unsafe `chmod u+s /usr/bin/pinctrl` and no brittle `sudoers.d` rules.
- **Native Debian/Parrot packages first:** Uses native APT packages `pinctrl`, `python3-pyqt6`, `python3-pil`, and `python3-pystray` on Parrot 7.5 (`echo`) / Debian 13 instead of global `pip --break-system-packages` overrides.
- **Modular app selection & battery savings:** SDR++, GPS (`gps-client`), ADS-B (`adsb-radar`), and LoRa (Meshtastic) can be enabled individually; both `gps-client` and `adsb-radar` are lightweight native C apps requiring zero background daemons, while `gpsd` and `meshtasticd` remain disabled on boot so only the internal USB rail (for the AC1200 Wi-Fi card) stays active at startup.
- **Zero-autostart smart menu launchers (`aio-launch` + Polkit):** Clicking SDR++, GPS Client, ADSB Radar, or Meshtastic in the LXQt Start Menu automatically toggles the required GPIO power rail (and scoped `systemd` service where needed) in the right order—and powers the rail back off when closing the app (with an RF antenna safety popup for LoRa).

---

## Quick Start on the uConsole

### 1. Clone the repository
```bash
git clone https://github.com/majorfinding/uconsole-cm5-aio-setup.git ~/uconsole-cm5-aio-setup
cd ~/uconsole-cm5-aio-setup
chmod +x install.sh
```

### 2. Recommended: Run the theoretical dry-run (`--dry-run`) first
Verifies all dependencies for your current OS via `apt-get install --simulate` **without installing or modifying anything**:

```bash
# Refresh package lists first (no system upgrade):
sudo apt update

# Dry-run with interactive module selection:
./install.sh --dry-run

# Or dry-run directly with specific modules (e.g. SDR + GPS, without Meshtastic):
./install.sh --dry-run --with-sdr --with-gps
```

### 3. Run the actual installation (as regular user, NOT with `sudo`)
```bash
# Interactive selection menu:
./install.sh

# Or directly via flags:
./install.sh --with-sdr --with-gps

# Foundation only (aiov2_ctl + GPIO permissions, no optional apps):
./install.sh --no-apps

# Existing system — add only Polkit rule, RTL-SDR udev rule, aio-launch & Start Menu wrappers:
./install.sh --launchers-only
```

---

## All CLI Options

| Option | Description |
| :--- | :--- |
| `--dry-run` | Full preflight check + `apt-get install --simulate` (modifies nothing) |
| `--check` | Hardware, CM5 `gpiomem*`, group & upstream diagnostics only |
| `--launchers-only` | Installs only the scoped Polkit rule, RTL-SDR `udev` rule, CM5 RP1 `gpiochip` fix for `meshtasticd`, `/usr/local/bin/aio-launch` & Start Menu wrappers for already-installed apps |
| `--with-sdr` | Installs `rtl-sdr`, `sdrpp-brown` (if in repo) + DVB-T blacklist + RTL-SDR `udev` rule |
| `--with-gps` | Installs native `gps-client` (ak-rex, fallback: `pygpsclient`) + `gpsd` / `gpsd-clients` (autostart & auto-scan disabled) |
| `--with-adsb` | Installs standalone `adsb-radar` (ak-rex, zero background daemons; fallback: `readsb` + `tar1090`) |
| `--with-lora` | Automatically adds the official Meshtastic OBS repo (`Debian_13`/`Debian_12`), installs `meshtasticd` + `meshtastic-mui` (`meshtastic-ui` & Web UI), auto-configures CM5 RP1 `gpiochip` & disables autostart for RF safety |
| `--all` | Selects all 4 optional modules |
| `--no-apps` | Installs foundation only (`aiov2_ctl`, hardware tools & GPIO permissions) |

---

## Disclaimer

This script modifies system packages, APT repositories, user groups, `udev` rules, and hardware interfaces (GPIO/I2C/SPI/RF). Always review the script, run `./install.sh --dry-run` first, and back up important data before applying changes.

You are solely responsible for operating RF hardware (SDR, LoRa/Meshtastic) in compliance with local regulations and for ensuring proper antennas are connected before transmitting.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

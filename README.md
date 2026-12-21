# uConsole CM5 — Hacker Gadgets AIO v2 Setup

Modular, OS-aware installation and diagnostics script for the **Hacker Gadgets AIO v2 Board** on the **ClockworkPi uConsole with Raspberry Pi CM5 Lite**.

Support my work here: https://linktr.ee/majorfinding

Tested and optimized for:
- **Parrot Security OS 7.5 (`echo` / Debian 13 base, ARM64)**
- **Debian 13 (`trixie`, ARM64)**

## Why a Dedicated Setup Repo (Instead of a Fork)?

- **Always up-to-date upstream `aiov2_ctl`:** The script clones or updates the official `hackergadgets/aiov2_ctl` repository directly — no stale fork to rebase manually.
- **Theoretical preflight (`--dry-run`):** Checks OS, CM5 `gpiomem*` permissions, user groups, GitHub reachability, and simulates **all** APT packages upfront via `apt-get install --simulate` without touching a single file.
- **Clean CM5 GPIO access without Root GUI or SUID hacks:** Installs the proper `udev` rule for `/dev/gpiomem*` (`rpi-gpiomem`) + `gpio` group. No unsafe `chmod u+s /usr/bin/pinctrl` and no brittle `sudoers.d` rules.
- **Native Debian/Parrot packages first:** Uses native APT packages `pinctrl`, `python3-pyqt6`, `python3-pil`, and `python3-pystray` on Parrot 7.5 (`echo`) / Debian 13 instead of global `pip --break-system-packages` overrides.
- **Modular app selection & battery savings:** SDR++, GPS (PyGPSClient), ADS-B (tar1090), and LoRa (Meshtastic) can be enabled individually; background daemons (`gpsd`, `readsb`, `meshtasticd`) are disabled on boot so only the internal USB rail (for the AC1200 Wi-Fi card) stays active at startup.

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
```

---

## All CLI Options

| Option | Description |
| :--- | :--- |
| `--dry-run` | Full preflight check + `apt-get install --simulate` (modifies nothing) |
| `--check` | Hardware, CM5 `gpiomem*`, group & upstream diagnostics only |
| `--with-sdr` | Installs `rtl-sdr`, `sdrpp-brown` (if in repo) + DVB-T blacklist |
| `--with-gps` | Installs `gpsd`, `gpsd-clients`, `pygpsclient` (disables `gpsd` auto-scan) |
| `--with-adsb` | Installs `readsb` + `tar1090` (autostart disabled to save battery) |
| `--with-lora` | Automatically adds the official Meshtastic OBS repo (`Debian_13`/`Debian_12`) & installs `meshtasticd` + `meshtastic-mui` (autostart disabled for RF safety) |
| `--all` | Selects all 4 optional modules |
| `--no-apps` | Installs foundation only (`aiov2_ctl`, hardware tools & GPIO permissions) |

---

## Disclaimer

This script modifies system packages, APT repositories, user groups, `udev` rules, and hardware interfaces (GPIO/I2C/SPI/RF). Always review the script, run `./install.sh --dry-run` first, and back up important data before applying changes.

You are solely responsible for operating RF hardware (SDR, LoRa/Meshtastic) in compliance with local regulations and for ensuring proper antennas are connected before transmitting.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

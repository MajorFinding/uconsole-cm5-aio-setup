#!/usr/bin/env bash
# ==============================================================================
# uConsole CM5 + Hacker Gadgets AIO v2 — Modular Installer & Dry-Run Checker
# Repository: https://github.com/majorfinding/uconsole-cm5-aio-setup
# Target OS: Parrot Security OS (e.g. 7.5 "echo" / Debian 13 base) & Debian 13 (Trixie)
# 2026:12:26T17:15
# Key advantages over manual forum guides:
#  - Automatic OS & Debian-base detection (Parrot "echo" -> Debian 13 / Trixie)
#  - Real --dry-run simulation (apt-get install --simulate) before modifying anything
#  - Uses native APT packages (no --break-system-packages needed on Parrot 7.5 / Trixie)
#  - Always pulls the latest official upstream hackergadgets/aiov2_ctl repository
#  - Clean CM5 gpiomem udev rules + "gpio" group (NO unsafe SUID bit on pinctrl!)
#  - Modular app selection (SDR++, GPS, ADS-B, LoRa) without forced background daemons
#  - Battery-friendly boot defaults (USB on for AC1200; SDR/GPS/LoRa off until toggled)
#  - Smart menu launchers (aio-launch + Polkit): toggle rails & services automatically with zero autostart daemon
# ==============================================================================

set -euo pipefail

# --- Colors & Output Helpers --------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

info()  { printf "${CYAN}[INFO]${RESET}  %s\n" "$*"; }
ok()    { printf "${GREEN}[OK]${RESET}    %s\n" "$*"; }
warn()  { printf "${YELLOW}[WARN]${RESET}  %s\n" "$*"; }
err()   { printf "${RED}[ERROR]${RESET} %s\n" "$*" >&2; }
step()  { printf "\n${BOLD}=== %s ===${RESET}\n" "$*"; }

# --- Configuration & Default Flags -------------------------------------------
AIOV2_UPSTREAM_REPO="https://github.com/hackergadgets/aiov2_ctl.git"
AIOV2_CLONE_DIR="${HOME}/aiov2_ctl"
UDEV_RULE_FILE="/etc/udev/rules.d/99-uconsole-gpio.rules"
RTL_UDEV_RULE_FILE="/etc/udev/rules.d/20-rtlsdr.rules"
POLKIT_RULE_FILE="/etc/polkit-1/rules.d/50-uconsole-aio-services.rules"
AIO_LAUNCH_BIN="/usr/local/bin/aio-launch"
RTL_BLACKLIST_FILE="/etc/modprobe.d/blacklist-rtlsdr.conf"
MESHTASTIC_KEYRING="/usr/share/keyrings/meshtastic-obs-archive-keyring.gpg"
MESHTASTIC_LIST_FILE="/etc/apt/sources.list.d/meshtastic-obs.list"

DRY_RUN=0
CHECK_ONLY=0
LAUNCHERS_ONLY=0
AUTO_YES=0
NON_INTERACTIVE=0
NO_APPS=0

WITH_SDR=0
WITH_GPS=0
WITH_ADSB=0
WITH_LORA=0

OS_ID="unknown"
OS_VERSION="unknown"
OS_CODENAME="unknown"
DEBIAN_BASE="unknown"
MESHTASTIC_OBS_DIST="Debian_13"
MESHTASTIC_REPO_BASE="https://download.opensuse.org/repositories/network:/Meshtastic:/beta/Debian_13"
NEED_MESHTASTIC_REPO=0
APT_UPDATED=0
NEEDS_REBOOT=0

usage() {
  cat <<'EOF'
Usage: ./install.sh [OPTIONS]

Modes:
  --dry-run        Theoretical preflight (checks OS, permissions, repo & simulates all APT
                   packages; modifies NOTHING on your system!)
  --check          Run system, hardware & permissions diagnostics only (no APT simulation)
  --launchers-only Install only Polkit rule, RTL-SDR udev rule, /usr/local/bin/aio-launch &
                   Start Menu wrappers for already-installed apps (no APT / no boot-rail reset)

Modular App Selection (omit these flags for an interactive selection menu):
  --with-sdr       RTL-SDR tools + DVB-T blacklist + SDR++ (sdrpp-brown, if in APT repo)
  --with-gps       gps-client (native C app, fallback: PyGPSClient) + gpsd (autostart OFF)
  --with-adsb      adsb-radar (standalone C/LVGL app, fallback: readsb + tar1090)
  --with-lora      Meshtastic (meshtastic-mui / meshtasticd; autostart disabled)
  --all            Select all 4 optional app modules
  --no-apps        Install foundation only (hardware tools, GPIO permissions & aiov2_ctl)

Additional Options:
  -y, --yes        Auto-confirm prompts (for non-interactive runs)
  -h, --help       Show this help message

Examples:
  ./install.sh --dry-run --with-sdr --with-gps
  ./install.sh --with-sdr --with-gps --with-adsb
  ./install.sh --launchers-only
  ./install.sh --no-apps
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run)        DRY_RUN=1 ;;
      --check)          CHECK_ONLY=1; DRY_RUN=1 ;;
      --launchers-only) LAUNCHERS_ONLY=1; NON_INTERACTIVE=1 ;;
      --with-sdr)       WITH_SDR=1; NON_INTERACTIVE=1 ;;
      --with-gps)       WITH_GPS=1; NON_INTERACTIVE=1 ;;
      --with-adsb)      WITH_ADSB=1; NON_INTERACTIVE=1 ;;
      --with-lora)      WITH_LORA=1; NON_INTERACTIVE=1 ;;
      --all)            WITH_SDR=1; WITH_GPS=1; WITH_ADSB=1; WITH_LORA=1; NON_INTERACTIVE=1 ;;
      --no-apps)        NO_APPS=1; NON_INTERACTIVE=1 ;;
      -y|--yes)         AUTO_YES=1 ;;
      -h|--help)        usage; exit 0 ;;
      *)                err "Unknown option: $1"; usage; exit 1 ;;
    esac
    shift
  done
}

# --- Safety Check: Never run as root -----------------------------
require_non_root_user() {
  if [[ "${EUID}" -eq 0 ]]; then
    err "Please run this script as a REGULAR user (do NOT run sudo ./install.sh)!"
    err "Reason: Autostart (~/.config/autostart) and hardware groups are configured for your user."
    err "The script invokes sudo internally only for the exact steps that require root."
    exit 1
  fi
}

# --- OS & Debian Base Detection ---------------------------------------------
detect_os() {
  step "1. System & OS Detection"

  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_ID="${ID:-unknown}"
    OS_VERSION="${VERSION:-unknown}"
    OS_CODENAME="${VERSION_CODENAME:-unknown}"
  fi

  case "${OS_CODENAME}" in
    echo|trixie)    DEBIAN_BASE="debian13-trixie" ;;
    lory|bookworm)  DEBIAN_BASE="debian12-bookworm" ;;
    *)
      if [[ -r /etc/debian_version ]]; then
        local deb_ver
        deb_ver="$(cat /etc/debian_version)"
        case "${deb_ver}" in
          13*|trixie*)   DEBIAN_BASE="debian13-trixie" ;;
          12*|bookworm*) DEBIAN_BASE="debian12-bookworm" ;;
          *)             DEBIAN_BASE="debian-other (${deb_ver})" ;;
        esac
      fi
      ;;
  esac

  case "${DEBIAN_BASE}" in
    debian13-trixie)   MESHTASTIC_OBS_DIST="Debian_13" ;;
    debian12-bookworm) MESHTASTIC_OBS_DIST="Debian_12" ;;
    *)                 MESHTASTIC_OBS_DIST="Debian_13" ;;
  esac
  MESHTASTIC_REPO_BASE="https://download.opensuse.org/repositories/network:/Meshtastic:/beta/${MESHTASTIC_OBS_DIST}"

  info "User:         ${USER} (Groups: $(id -nG))"
  info "Distribution: ${OS_ID} — ${OS_VERSION} (Codename: ${OS_CODENAME})"
  info "Debian Base:  ${DEBIAN_BASE}"
  info "Kernel/Arch:  $(uname -r) ($(uname -m))"

  if [[ "$(uname -m)" != "aarch64" ]]; then
    warn "Architecture is not aarch64 (ARM64) — some uConsole/CM5 packages may be unavailable."
  fi
}

# --- Hardware, Kernel & Permissions Preflight ------------------------------------
preflight_checks() {
  step "2. Hardware, CM5 GPIO & Permissions Diagnostics"

  # 1) Check /dev/gpiomem* & /dev/gpiochip*
  if ls /dev/gpiomem* >/dev/null 2>&1; then
    local gpiomem_sample
    gpiomem_sample="$(ls -l /dev/gpiomem0 2>/dev/null || ls -l /dev/gpiomem* | head -n 1)"
    ok "CM5/RP1 gpiomem detected: ${gpiomem_sample}"
  else
    warn "No /dev/gpiomem* found — is the uConsole CM5 kernel running properly?"
  fi

  # 2) Check user group memberships
  local missing_groups=()
  for grp in gpio dialout i2c spi plugdev; do
    if getent group "${grp}" >/dev/null 2>&1; then
      if ! id -nG "${USER}" | tr ' ' '\n' | grep -qx "${grp}"; then
        missing_groups+=("${grp}")
      fi
    fi
  done

  if [[ ${#missing_groups[@]} -eq 0 ]]; then
    ok "User '${USER}' is already in all required hardware groups."
  else
    warn "User '${USER}' is missing groups: ${missing_groups[*]} (will be added during install)."
  fi

  # 3) Warn about legacy unsafe SUID bit on pinctrl or leftover sudoers rule
  if [[ -x /usr/bin/pinctrl && -u /usr/bin/pinctrl ]]; then
    warn "Legacy SUID bit detected on /usr/bin/pinctrl! Unnecessary with 'gpio' group + gpiomem rules."
    warn "Recommended cleanup: sudo chmod u-s /usr/bin/pinctrl"
  fi
  if [[ -f /etc/sudoers.d/aiov2_ctl ]]; then
    warn "Legacy /etc/sudoers.d/aiov2_ctl found — not needed with clean gpio permissions."
  fi

  # 4) Quick check of /boot/firmware/config.txt
  local cfg="/boot/firmware/config.txt"
  if [[ -r "${cfg}" ]]; then
    grep -q "i2c_arm=on" "${cfg}" && ok "config.txt: dtparam=i2c_arm=on active" || warn "config.txt: dtparam=i2c_arm=on missing (recommended for AIO RTC)"
    grep -q "spi1-1cs" "${cfg}"   && ok "config.txt: dtoverlay=spi1-1cs active (LoRa SPI1)" || warn "config.txt: dtoverlay=spi1-1cs not found"
  fi

  # 5) Check reachability of upstream hackergadgets/aiov2_ctl
  if command -v git >/dev/null 2>&1; then
    if git ls-remote --exit-code "${AIOV2_UPSTREAM_REPO}" HEAD >/dev/null 2>&1; then
      ok "GitHub upstream reachable: ${AIOV2_UPSTREAM_REPO}"
    else
      warn "GitHub upstream (${AIOV2_UPSTREAM_REPO}) currently unreachable — check network connection!"
    fi
  else
    warn "'git' is not installed yet (included in base package plan)."
  fi
}

# --- Interactive Module Selection -------------------------------------------------
ask_yes_no() {
  local prompt="$1"
  local default_ans="$2" # y or n
  local reply=""
  if [[ "${AUTO_YES}" -eq 1 ]]; then
    [[ "${default_ans}" == "y" ]]
    return
  fi
  if [[ "${default_ans}" == "y" ]]; then
    read -r -p "${prompt} [Y/n]: " reply
    reply="${reply:-y}"
  else
    read -r -p "${prompt} [y/N]: " reply
    reply="${reply:-n}"
  fi
  [[ "${reply}" =~ ^[JjYy]$ ]]
}

select_modules() {
  if [[ "${NON_INTERACTIVE}" -eq 1 || "${CHECK_ONLY}" -eq 1 ]]; then
    return
  fi

  step "3. Modular App Selection"
  info "The foundation (hardware tools, GPIO permissions, aiov2_ctl CLI & tray GUI) is always checked/installed."
  info "Select which optional AIO v2 app modules you want to install:"
  echo ""

  if ask_yes_no "  [1/4] RTL-SDR & SDR++ (rtl-sdr, DVB-T blacklist, sdrpp-brown)" "y"; then WITH_SDR=1; fi
  if ask_yes_no "  [2/4] GPS (gps-client + gpsd without auto-scan)" "y"; then WITH_GPS=1; fi
  if ask_yes_no "  [3/4] ADS-B Flight Tracking (adsb-radar — standalone, zero background daemons)" "n"; then WITH_ADSB=1; fi
  if ask_yes_no "  [4/4] LoRa / Meshtastic (meshtastic-mui, autostart OFF)" "n"; then WITH_LORA=1; fi
}

# --- Check whether an APT package has a valid installation candidate -----
apt_has_candidate() {
  local pkg="$1"
  local cand
  cand="$(LC_ALL=C apt-cache policy "${pkg}" 2>/dev/null | awk '/Candidate:/ && !f {print $2; f=1}')"
  [[ -n "${cand}" && "${cand}" != "(none)" ]]
}

# --- Configure Official Meshtastic OBS APT Repository ---
ensure_meshtastic_repo() {
  if [[ "${WITH_LORA}" -ne 1 ]]; then
    return
  fi

  if apt_has_candidate "meshtasticd"; then
    ok "Package 'meshtasticd' is already available in your APT sources."
    return
  fi

  NEED_MESHTASTIC_REPO=1

  if [[ "${DRY_RUN}" -eq 1 ]]; then
    if command -v curl >/dev/null 2>&1; then
      if curl -fsSI --connect-timeout 8 "${MESHTASTIC_REPO_BASE}/Release.key" >/dev/null 2>&1; then
        ok "Official Meshtastic OBS repo (${MESHTASTIC_OBS_DIST}) reachable: ${MESHTASTIC_REPO_BASE}"
      else
        warn "Official Meshtastic OBS repo (${MESHTASTIC_REPO_BASE}) currently unreachable — check network connection!"
      fi
    fi
    info "Dry-run: Official Meshtastic OBS repo (${MESHTASTIC_OBS_DIST}) is not configured yet and will NOT be written during dry-run. A real install adds it automatically and installs 'meshtasticd' + 'meshtastic-mui'."
    return
  fi

  step "Configure Official Meshtastic OBS APT Repository"
  if ! command -v curl >/dev/null 2>&1 || ! command -v gpg >/dev/null 2>&1; then
    sudo apt-get update
    sudo apt-get install -y curl ca-certificates gnupg
  fi

  sudo install -d -m 0755 /usr/share/keyrings
  curl -fsSL "${MESHTASTIC_REPO_BASE}/Release.key" \
    | gpg --dearmor \
    | sudo tee "${MESHTASTIC_KEYRING}" >/dev/null
  sudo chmod 644 "${MESHTASTIC_KEYRING}"
  printf 'deb [signed-by=%s] %s/ /\n' "${MESHTASTIC_KEYRING}" "${MESHTASTIC_REPO_BASE}" \
    | sudo tee "${MESHTASTIC_LIST_FILE}" >/dev/null

  sudo apt-get update
  APT_UPDATED=1

  if apt_has_candidate "meshtasticd"; then
    NEED_MESHTASTIC_REPO=0
    ok "Official Meshtastic OBS repo (${MESHTASTIC_OBS_DIST}) configured successfully ('meshtasticd' available)."
  else
    warn "Meshtastic OBS repo was added, but 'meshtasticd' still has no candidate — check repo/network."
  fi
}

# --- Build dynamic package list for the current OS -------------------
declare -a APT_PACKAGES=()
declare -a MISSING_OPTIONAL=()
NEED_PIP_PYSTRAY=0
NEED_PIPX_PYGPSCLIENT=0

build_package_plan() {
  step "4. Build package plan for ${OS_ID} (${OS_CODENAME})"

  local base_pkgs=(
    git curl i2c-tools pciutils usbutils nvme-cli hdparm
    build-essential dkms
    python3 python3-pyqt6 python3-pil
  )

  for p in "${base_pkgs[@]}"; do
    if apt_has_candidate "${p}"; then
      APT_PACKAGES+=("${p}")
    else
      warn "Base package '${p}' has no APT candidate (check repos / apt update)."
    fi
  done

  # pinctrl: Already provided by raspi-utils-core on CM5/RPi images (avoids file overwrite conflict with ak-rex pinctrl)
  if command -v pinctrl >/dev/null 2>&1; then
    ok "pinctrl is already available ($(command -v pinctrl)) — skipping duplicate APT package."
  elif apt_has_candidate "raspi-utils-core"; then
    APT_PACKAGES+=("raspi-utils-core")
  elif apt_has_candidate "pinctrl"; then
    APT_PACKAGES+=("pinctrl")
  else
    warn "Neither 'raspi-utils-core' nor 'pinctrl' found as an APT candidate."
  fi

  # Python GPIO bindings: Debian 13 / Parrot 7.5 uses python3-libgpiod (fallback: python3-gpiod)
  if apt_has_candidate "python3-libgpiod"; then
    APT_PACKAGES+=("python3-libgpiod")
  elif apt_has_candidate "python3-gpiod"; then
    APT_PACKAGES+=("python3-gpiod")
  fi

  # python3-pystray: Prefer native APT package (available on Parrot 7.5 / Trixie!)
  if apt_has_candidate "python3-pystray"; then
    APT_PACKAGES+=("python3-pystray")
    ok "python3-pystray is natively available via APT (no pip workaround needed)."
  else
    NEED_PIP_PYSTRAY=1
    warn "python3-pystray not found via APT — scheduling pipx/user fallback."
  fi

  # Optional Module 1: SDR
  if [[ "${WITH_SDR}" -eq 1 ]]; then
    for p in rtl-sdr sdrpp-brown; do
      if apt_has_candidate "${p}"; then
        APT_PACKAGES+=("${p}")
      else
        MISSING_OPTIONAL+=("${p} (SDR)")
      fi
    done

    # Parrot echo-backports fix: if installed libasound2t64 is newer than default candidate, pin matching libasound2-dev
    if apt_has_candidate "sdrpp-brown"; then
      local alsa_inst alsa_dev_policy alsa_dev_cand
      alsa_inst="$(LC_ALL=C apt-cache policy libasound2t64 2>/dev/null | awk '/Installed:/ && !f {print $2; f=1}')"
      alsa_dev_policy="$(LC_ALL=C apt-cache policy libasound2-dev 2>/dev/null || true)"
      alsa_dev_cand="$(awk '/Candidate:/ && !f {print $2; f=1}' <<< "${alsa_dev_policy}")"
      if [[ -n "${alsa_inst}" && "${alsa_inst}" != "(none)" && -n "${alsa_dev_cand}" && "${alsa_inst}" != "${alsa_dev_cand}" ]]; then
        if [[ "${alsa_dev_policy}" == *"${alsa_inst}"* ]]; then
          APT_PACKAGES+=("libasound2-dev=${alsa_inst}")
          ok "ALSA backports detected: pinning 'libasound2-dev=${alsa_inst}' to match installed libasound2t64 (avoids sdrpp-brown conflict)."
        fi
      fi
    fi
  fi

  # Optional Module 2: GPS (prefer native ak-rex gps-client via APT; fallback: PyGPSClient via pipx)
  if [[ "${WITH_GPS}" -eq 1 ]]; then
    for p in gpsd gpsd-clients; do
      if apt_has_candidate "${p}"; then
        APT_PACKAGES+=("${p}")
      else
        MISSING_OPTIONAL+=("${p} (GPS)")
      fi
    done
    if apt_has_candidate "gps-client"; then
      APT_PACKAGES+=("gps-client")
      ok "Native gps-client (ak-rex) available via APT — zero Python/pipx overhead needed."
    else
      for p in python3-tk python3-pil.imagetk pipx; do
        if apt_has_candidate "${p}"; then
          APT_PACKAGES+=("${p}")
        else
          MISSING_OPTIONAL+=("${p} (GPS fallback)")
        fi
      done
      NEED_PIPX_PYGPSCLIENT=1
      info "gps-client not in APT repo — fallback: installing PyGPSClient cleanly isolated via pipx + python3-tk."
    fi
  fi

  # Optional Module 3: ADS-B (prefer standalone ak-rex adsb-radar via APT; fallback: readsb + tar1090)
  if [[ "${WITH_ADSB}" -eq 1 ]]; then
    if apt_has_candidate "adsb-radar"; then
      APT_PACKAGES+=("adsb-radar")
      ok "Standalone adsb-radar (ak-rex) available via APT — no readsb/tar1090/lighttpd stack needed."
    else
      for p in readsb tar1090; do
        if apt_has_candidate "${p}"; then
          APT_PACKAGES+=("${p}")
        else
          MISSING_OPTIONAL+=("${p} (ADS-B fallback)")
        fi
      done
    fi
  fi

  # Optional Module 4: LoRa / Meshtastic (meshtastic-mui strictly requires meshtasticd)
  if [[ "${WITH_LORA}" -eq 1 ]]; then
    if apt_has_candidate "meshtasticd"; then
      APT_PACKAGES+=("meshtasticd")
      if apt_has_candidate "meshtastic-mui"; then
        APT_PACKAGES+=("meshtastic-mui")
      else
        MISSING_OPTIONAL+=("meshtastic-mui (LoRa/Meshtastic)")
      fi
    else
      MISSING_OPTIONAL+=("meshtasticd (LoRa/Meshtastic)")
      if apt_has_candidate "meshtastic-mui"; then
        MISSING_OPTIONAL+=("meshtastic-mui (LoRa/Meshtastic -> meshtasticd)")
        warn "Skipped in dry-run for now (meshtasticd will be installed once the official Meshtastic ${MESHTASTIC_OBS_DIST} OBS repo is added during the real run)."
      fi
    fi
  fi

  info "Planned APT packages (${#APT_PACKAGES[@]}): ${APT_PACKAGES[*]}"
  if [[ ${#MISSING_OPTIONAL[@]} -gt 0 ]]; then
    warn "Not yet in current APT cache (skipped in dry-run): ${MISSING_OPTIONAL[*]}"
    warn "Note: sdrpp-brown/gps-client/adsb-radar use the ak-rex APT repo; meshtasticd is fetched automatically from the official Meshtastic OBS repo during a real install."
  fi
}

# --- Theoretical Dry-Run (--dry-run) via apt-get --simulate ----------------
run_dry_run_simulation() {
  step "5. THEORETICAL DRY-RUN (NOTHING will be installed or modified!)"

  if [[ ${#APT_PACKAGES[@]} -eq 0 ]]; then
    err "No APT packages in plan — please run 'sudo apt update' first."
    exit 1
  fi

  info "Simulating APT dependency resolution via 'apt-get install --simulate'..."
  if apt-get install --simulate "${APT_PACKAGES[@]}"; then
    ok "APT simulation SUCCESSFUL: Zero broken dependencies or package conflicts found!"
  else
    err "APT simulation FAILED! Review conflicts above before running the real install."
    exit 1
  fi

  echo ""
  info "Planned actions during a real run (without --dry-run):"
  echo "  • Ensure CM5 GPIO udev rule: ${UDEV_RULE_FILE} (gpiomem* & gpiochip* -> group gpio)"
  echo "  • Add user '${USER}' to hardware groups (gpio, dialout, i2c, spi, plugdev)"
  echo "  • Clone/update upstream: ${AIOV2_UPSTREAM_REPO} -> ${AIOV2_CLONE_DIR}"
  echo "  • Install via: sudo python3 ./aiov2_ctl.py --install --only core,tray --yes"
  echo "  • Configure boot rails: USB=on (for AC1200), GPS/SDR/LORA=off (battery-saving)"
  echo "  • Create non-root tray autostart: ~/.config/autostart/aiov2_ctl.desktop"
  [[ "${WITH_SDR}"  -eq 1 ]] && echo "  • SDR: Write DVB-T blacklist (${RTL_BLACKLIST_FILE})"
  [[ "${WITH_SDR}"  -eq 1 || "${WITH_ADSB}" -eq 1 ]] && echo "  • RTL-SDR USB permissions: Write udev rule (${RTL_UDEV_RULE_FILE}) for SDR++ & adsb-radar"
  [[ "${WITH_GPS}"  -eq 1 ]] && echo "  • GPS: Disable gpsd boot autostart & USBAUTO (no boot-time USB/pin scan)"
  [[ "${WITH_ADSB}" -eq 1 ]] && echo "  • ADS-B: Standalone adsb-radar (zero background daemon); disable any legacy readsb/tar1090/lighttpd autostart"
  [[ "${WITH_LORA}" -eq 1 && "${NEED_MESHTASTIC_REPO}" -eq 1 ]] && echo "  • LoRa: Add official Meshtastic OBS repo (${MESHTASTIC_OBS_DIST}) + GPG key & install meshtasticd + meshtastic-mui"
  [[ "${WITH_LORA}" -eq 1 ]] && echo "  • LoRa: Disable meshtasticd.service autostart & configure CM5 RP1 gpiochip in /etc/meshtasticd/config.yaml"
  echo "  • Menu integration: Install Polkit rule (${POLKIT_RULE_FILE}), /usr/local/bin/aio-launch & LXQt .desktop launchers"
  echo ""
  ok "Dry-run complete. ZERO files were modified."
  info "To perform the actual installation, re-run the same command WITHOUT '--dry-run'."
}

# --- Actual Installation -------------------------------------------------------
configure_gpio_permissions() {
  step "5. Configure CM5 GPIO Permissions (udev) & User Groups"

  sudo groupadd -f gpio
  sudo tee "${UDEV_RULE_FILE}" >/dev/null <<'EOF'
# ClockworkPi uConsole CM5 (RP1) — Non-root GPIO & pinctrl access for group "gpio"
SUBSYSTEM=="rpi-gpiomem", KERNEL=="gpiomem*", GROUP="gpio", MODE="0660"
KERNEL=="gpiomem*", GROUP="gpio", MODE="0660"
SUBSYSTEM=="gpio", KERNEL=="gpiochip*", GROUP="gpio", MODE="0660"
EOF

  sudo udevadm control --reload-rules
  sudo udevadm trigger

  for grp in gpio dialout i2c spi plugdev; do
    if getent group "${grp}" >/dev/null 2>&1; then
      if ! id -nG "${USER}" | tr ' ' '\n' | grep -qx "${grp}"; then
        sudo usermod -aG "${grp}" "${USER}"
        NEEDS_REBOOT=1
        info "Added user '${USER}' to group '${grp}'."
      fi
    fi
  done

  ok "GPIO udev rule active (no unsafe SUID bit on pinctrl needed)."
}

install_packages() {
  step "6. Install Packages (APT)"

  # Clean up any previously half-configured ak-rex pygpsclient .deb (logname bug)
  if [[ "${WITH_GPS}" -eq 1 ]]; then
    local pygps_state
    pygps_state="$(dpkg-query -W -f='${Status}' pygpsclient 2>/dev/null || true)"
    if [[ -n "${pygps_state}" && "${pygps_state}" != "deinstall ok config-files" ]]; then
      sudo apt-get purge -y pygpsclient 2>/dev/null || sudo dpkg --purge --force-remove-reinstreq pygpsclient 2>/dev/null || true
    fi
  fi

  if [[ "${APT_UPDATED}" -eq 0 ]]; then
    sudo apt-get update
    APT_UPDATED=1
  fi
  sudo apt-get install -y "${APT_PACKAGES[@]}"

  if [[ "${NEED_PIP_PYSTRAY}" -eq 1 ]]; then
    warn "Installing pystray fallback via pip3 (--user)..."
    sudo apt-get install -y python3-pip
    pip3 install --user --break-system-packages pystray
  fi

  if [[ "${NEED_PIPX_PYGPSCLIENT}" -eq 1 ]] && command -v pipx >/dev/null 2>&1; then
    info "Installing PyGPSClient cleanly isolated via pipx..."
    pipx ensurepath || true
    if [[ -x "${HOME}/.local/bin/pygpsclient" ]]; then
      pipx upgrade pygpsclient || true
    else
      pipx install pygpsclient || warn "pipx install pygpsclient failed — please check manually."
    fi
    if [[ -x "${HOME}/.local/bin/pygpsclient" ]]; then
      mkdir -p "${HOME}/.local/share/applications"
      cat > "${HOME}/.local/share/applications/pygpsclient.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=PyGPSClient
Comment=GNSS / GPS Diagnostic & Tracking GUI
Exec=${HOME}/.local/bin/pygpsclient
Icon=utilities-system-monitor
Terminal=false
Categories=Utility;Science;
EOF
    fi
  fi

  ok "All selected packages have been installed."
}

install_aiov2_ctl() {
  step "7. Install Latest Official aiov2_ctl"

  if [[ -d "${AIOV2_CLONE_DIR}/.git" ]]; then
    info "Updating existing repo in ${AIOV2_CLONE_DIR}..."
    git -C "${AIOV2_CLONE_DIR}" pull --ff-only
  else
    info "Cloning ${AIOV2_UPSTREAM_REPO} into ${AIOV2_CLONE_DIR}..."
    git clone "${AIOV2_UPSTREAM_REPO}" "${AIOV2_CLONE_DIR}"
  fi

  (
    cd "${AIOV2_CLONE_DIR}"
    sudo python3 ./aiov2_ctl.py --install --only core,tray --yes
  )

  # Ensure non-root LXQt/XDG tray autostart
  mkdir -p "${HOME}/.config/autostart"
  cat > "${HOME}/.config/autostart/aiov2_ctl.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=AIO v2 Control Panel
Comment=Hacker Gadgets uConsole AIO v2 Power Rails & Telemetry
Exec=/usr/local/bin/aiov2_ctl --gui
Icon=hardware
Terminal=false
Categories=System;Utility;
EOF

  ok "aiov2_ctl & non-root tray autostart configured."
}

configure_battery_friendly_defaults() {
  step "8. Battery-Friendly Boot Defaults & Service Configuration"

  # Boot rails: Internal USB rail ON (for AC1200 in Step 6), RF modules OFF
  if command -v aiov2_ctl >/dev/null 2>&1; then
    sudo aiov2_ctl --boot-rail USB on  || true
    sudo aiov2_ctl --boot-rail GPS off || true
    sudo aiov2_ctl --boot-rail LORA off || true
    sudo aiov2_ctl --boot-rail SDR off || true
    sudo aiov2_ctl USB on || true
    ok "Boot rails configured: USB=on (AC1200), GPS/SDR/LORA=off."
  fi

  # SDR: Blacklist DVB-T kernel modules
  if [[ "${WITH_SDR}" -eq 1 ]]; then
    sudo tee "${RTL_BLACKLIST_FILE}" >/dev/null <<'EOF'
blacklist dvb_usb_rtl28xxu
blacklist rtl2832
blacklist rtl2830
EOF
    ok "RTL-SDR DVB-T blacklist written (${RTL_BLACKLIST_FILE})."
  fi

  # GPS: Disable gpsd boot auto-scan & autostart (prevents USB/pin conflicts)
  if [[ "${WITH_GPS}" -eq 1 ]]; then
    if [[ -f /etc/default/gpsd ]]; then
      sudo sed -i 's/^USBAUTO=.*/USBAUTO="false"/' /etc/default/gpsd || true
    fi
    sudo systemctl disable --now gpsd.service gpsd.socket 2>/dev/null || true
    ok "gpsd autostart & USBAUTO disabled (starts on demand only)."
  fi

  # ADS-B: Disable any legacy readsb, tar1090 & lighttpd autostart
  if [[ "${WITH_ADSB}" -eq 1 ]]; then
    sudo systemctl disable --now readsb.service tar1090.service lighttpd.service 2>/dev/null || true
    ok "Any legacy ADS-B services (readsb/tar1090/lighttpd) disabled on boot (adsb-radar uses no daemons)."
  fi

  # LoRa: Disable meshtasticd autostart (RF safety without antenna!) & set CM5 RP1 gpiochip
  if [[ "${WITH_LORA}" -eq 1 ]]; then
    sudo systemctl disable --now meshtasticd.service 2>/dev/null || true
    ok "meshtasticd.service autostart disabled (start only after attaching antenna & 'aiov2_ctl LORA on')."
  fi
}

configure_meshtastic_cm5_gpiochip() {
  local cfg="/etc/meshtasticd/config.yaml"
  [[ -f "${cfg}" ]] || return 0

  local rp1_chip=""
  if command -v gpiodetect >/dev/null 2>&1; then
    rp1_chip="$(gpiodetect 2>/dev/null | awk '/pinctrl-rp1/ { gsub(/^gpiochip/, "", $1); print $1; exit }')"
  fi
  if [[ -z "${rp1_chip}" ]]; then
    local p
    for p in /sys/bus/gpio/devices/gpiochip*; do
      [[ -r "${p}/label" ]] || continue
      if grep -q "pinctrl-rp1" "${p}/label" 2>/dev/null; then
        rp1_chip="${p##*gpiochip}"
        break
      fi
    done
  fi
  [[ -n "${rp1_chip}" ]] || return 0

  sudo python3 - "${cfg}" "${rp1_chip}" <<'PYEOF'
import re, sys
cfg_path, chip = sys.argv[1], sys.argv[2]
with open(cfg_path, "r", encoding="utf-8") as f:
    lines = f.readlines()

lora_idx = None
for i, line in enumerate(lines):
    if re.match(r"^Lora:\s*(#.*)?$", line):
        lora_idx = i
        break

if lora_idx is None:
    sys.exit(0)

end_idx = len(lines)
for j in range(lora_idx + 1, len(lines)):
    if re.match(r"^[A-Za-z0-9_-]+:\s*", lines[j]):
        end_idx = j
        break

chip_line = f"  gpiochip: {chip}\n"
replaced = False
for k in range(lora_idx + 1, end_idx):
    if re.match(r"^\s*#?\s*gpiochip\s*:", lines[k]):
        lines[k] = chip_line
        replaced = True
        break

if not replaced:
    insert_at = lora_idx + 1
    for k in range(lora_idx + 1, end_idx):
        if re.match(r"^\s*Module\s*:", lines[k]):
            insert_at = k + 1
            break
    lines.insert(insert_at, chip_line)

with open(cfg_path, "w", encoding="utf-8") as f:
    f.writelines(lines)
PYEOF
  sudo systemctl reset-failed meshtasticd.service 2>/dev/null || true
  ok "Configured CM5 RP1 gpiochip (${rp1_chip}) in /etc/meshtasticd/config.yaml."
}

detect_installed_apps_for_launchers() {
  if [[ "${WITH_SDR}" -eq 0 && "${WITH_GPS}" -eq 0 && "${WITH_ADSB}" -eq 0 && "${WITH_LORA}" -eq 0 ]]; then
    info "Mode --launchers-only: Auto-detecting already installed AIO apps..."
    if command -v sdrpp >/dev/null 2>&1 || command -v rtl_test >/dev/null 2>&1; then WITH_SDR=1; fi
    if command -v gps-client >/dev/null 2>&1 || [[ -x "${HOME}/.local/bin/pygpsclient" ]] || command -v pygpsclient >/dev/null 2>&1 || command -v gpsd >/dev/null 2>&1; then WITH_GPS=1; fi
    if command -v adsb-radar >/dev/null 2>&1 || command -v readsb >/dev/null 2>&1 || [[ -d /usr/local/share/tar1090 ]] || [[ -d /usr/share/tar1090 ]]; then WITH_ADSB=1; fi
    if command -v meshtastic-ui >/dev/null 2>&1 || command -v meshtastic-mui >/dev/null 2>&1 || command -v meshtasticd >/dev/null 2>&1; then WITH_LORA=1; fi
  fi
}

configure_launchers_and_polkit() {
  step "9. Polkit Rule, RTL-SDR udev Permissions & Smart Menu Launchers (aio-launch)"

  # 1) RTL-SDR USB permissions (udev) for SDR++ & adsb-radar
  if [[ "${WITH_SDR}" -eq 1 || "${WITH_ADSB}" -eq 1 ]]; then
    sudo tee "${RTL_UDEV_RULE_FILE}" >/dev/null <<'EOF'
# Hacker Gadgets AIO v2 — RTL-SDR USB device permissions (SDR++ & adsb-radar)
SUBSYSTEM=="usb", ATTRS{idVendor}=="0bda", ATTRS{idProduct}=="2838", GROUP="plugdev", MODE="0666"
SUBSYSTEM=="usb", ATTRS{idVendor}=="0bda", ATTRS{idProduct}=="2832", GROUP="plugdev", MODE="0666"
EOF
    sudo udevadm control --reload-rules
    sudo udevadm trigger
    ok "RTL-SDR USB udev rule active (${RTL_UDEV_RULE_FILE})."
  fi

  # 1b) CM5 RP1 gpiochip auto-fix for Meshtastic (/etc/meshtasticd/config.yaml)
  if [[ "${WITH_LORA}" -eq 1 ]]; then
    configure_meshtastic_cm5_gpiochip
  fi

  # 2) Scoped Polkit rule: allow group 'gpio' to manage ONLY AIO services
  sudo install -d -m 0755 /etc/polkit-1/rules.d
  sudo tee "${POLKIT_RULE_FILE}" >/dev/null <<'EOF'
// ClockworkPi uConsole CM5 + AIO v2 — scoped systemd control for group "gpio"
// Allows start/stop/restart/reset-failed ONLY for readsb, tar1090, lighttpd, meshtasticd, and gpsd (no general root).
polkit.addRule(function(action, subject) {
    if (action.id == "org.freedesktop.systemd1.manage-units" &&
        subject.isInGroup("gpio")) {
        var unit = action.lookup("unit");
        var verb = action.lookup("verb");
        var allowedUnits = [
            "readsb.service",
            "tar1090.service",
            "lighttpd.service",
            "meshtasticd.service",
            "gpsd.service",
            "gpsd.socket"
        ];
        var allowedVerbs = ["start", "stop", "restart", "reset-failed"];
        if (allowedUnits.indexOf(unit) !== -1 && allowedVerbs.indexOf(verb) !== -1) {
            return polkit.Result.YES;
        }
    }
});
EOF
  sudo chmod 0644 "${POLKIT_RULE_FILE}"
  ok "Polkit rule active (${POLKIT_RULE_FILE} — strictly readsb/tar1090/lighttpd/meshtasticd/gpsd for group gpio)."

  # 3) Smart zero-autostart wrapper: /usr/local/bin/aio-launch
  sudo tee "${AIO_LAUNCH_BIN}" >/dev/null <<'EOF'
#!/usr/bin/env bash
# uConsole CM5 + AIO v2 — Zero-Autostart Smart App Launcher
# Switches GPIO power rails & scoped systemd services automatically in the right order.
set -euo pipefail

LORA_TITLE="LoRa RF Safety — Antenna Check"
LORA_BODY="Is the matching LoRa antenna (e.g. 868 MHz) firmly screwed onto the LoRa SMA connector?\n\nNever transmit without an antenna — this can permanently damage the SX1262 transceiver!"

svc_exists() {
  systemctl list-unit-files "$1" 2>/dev/null | grep -q "^$1"
}

svc_ctl() {
  local verb="$1"
  local unit="$2"
  if svc_exists "${unit}"; then
    systemctl --no-ask-password "${verb}" "${unit}" 2>/dev/null || true
  fi
}

rail_set() {
  if command -v aiov2_ctl >/dev/null 2>&1; then
    aiov2_ctl "$1" "$2" >/dev/null 2>&1 || true
  fi
}

confirm_lora_antenna() {
  local formatted_body
  formatted_body="$(printf '%b' "${LORA_BODY}")"
  if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
    if python3 -c "import PyQt6.QtWidgets" >/dev/null 2>&1; then
      python3 - "${LORA_TITLE}" "${formatted_body}" <<'PYEOF'
import sys
from PyQt6.QtWidgets import QApplication, QMessageBox
app = QApplication(sys.argv[:1])
box = QMessageBox()
box.setIcon(QMessageBox.Icon.Warning)
box.setWindowTitle(sys.argv[1])
box.setText(sys.argv[2])
box.setStandardButtons(QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No)
box.setDefaultButton(QMessageBox.StandardButton.No)
sys.exit(0 if box.exec() == QMessageBox.StandardButton.Yes else 1)
PYEOF
      return $?
    elif command -v zenity >/dev/null 2>&1; then
      zenity --question --title="${LORA_TITLE}" --text="${formatted_body}" --default-cancel
      return $?
    fi
  fi
  if [[ -t 0 ]]; then
    printf "%s\n%s [y/N]: " "${LORA_TITLE}" "${formatted_body}"
    local ans=""
    read -r ans
    [[ "${ans}" =~ ^[JjYy]$ ]]
    return $?
  fi
  return 1
}

cmd="${1:-help}"
shift || true

case "${cmd}" in
  sdrpp)
    svc_ctl stop tar1090.service
    svc_ctl stop readsb.service
    svc_ctl stop lighttpd.service
    rail_set SDR on
    sleep 2
    trap 'rail_set SDR off' EXIT
    sdrpp "$@"
    ;;
  gps)
    svc_ctl stop gpsd.service
    svc_ctl stop gpsd.socket
    rail_set GPS on
    sleep 2
    trap 'rail_set GPS off' EXIT
    if command -v gps-client >/dev/null 2>&1; then
      gps-client "$@"
    elif [[ -x "${HOME}/.local/bin/pygpsclient" ]]; then
      "${HOME}/.local/bin/pygpsclient" "$@"
    else
      pygpsclient "$@"
    fi
    ;;
  wardrive)
    rail_set USB on
    rail_set GPS on
    sleep 2
    svc_ctl start gpsd.socket
    svc_ctl start gpsd.service
    echo "[OK] GPS + USB rails ON and gpsd running on localhost:2947 (ready for Kismet / gps-client)."
    ;;
  adsb)
    if command -v adsb-radar >/dev/null 2>&1; then
      svc_ctl stop tar1090.service
      svc_ctl stop readsb.service
      svc_ctl stop lighttpd.service
      rail_set SDR on
      sleep 2
      trap 'rail_set SDR off' EXIT
      adsb-radar "$@"
    else
      rail_set SDR on
      sleep 2
      svc_ctl reset-failed readsb.service
      svc_ctl restart readsb.service
      svc_ctl start tar1090.service
      svc_ctl start lighttpd.service
      sleep 1
      if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]] && command -v xdg-open >/dev/null 2>&1; then
        xdg-open "http://localhost/tar1090" >/dev/null 2>&1 &
      else
        echo "[OK] readsb + tar1090 + lighttpd started -> open http://localhost/tar1090"
      fi
    fi
    ;;
  adsb-stop)
    svc_ctl stop tar1090.service
    svc_ctl stop readsb.service
    svc_ctl stop lighttpd.service
    rail_set SDR off
    ;;
  lora)
    if ! confirm_lora_antenna; then
      exit 0
    fi
    rail_set LORA on
    sleep 2
    svc_ctl reset-failed meshtasticd.service
    svc_ctl start meshtasticd.service
    sleep 2
    if command -v meshtastic-ui >/dev/null 2>&1; then
      trap 'svc_ctl stop meshtasticd.service; rail_set LORA off' EXIT
      meshtastic-ui "$@"
    elif command -v meshtastic-mui >/dev/null 2>&1; then
      trap 'svc_ctl stop meshtasticd.service; rail_set LORA off' EXIT
      meshtastic-mui "$@"
    else
      echo "[OK] LoRa rail ON and meshtasticd running (https://localhost — stop with: aio-launch off)."
    fi
    ;;
  lora-web)
    if ! confirm_lora_antenna; then
      exit 0
    fi
    rail_set LORA on
    sleep 2
    svc_ctl reset-failed meshtasticd.service
    svc_ctl start meshtasticd.service
    sleep 2
    if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]] && command -v xdg-open >/dev/null 2>&1; then
      xdg-open "https://localhost" >/dev/null 2>&1 &
    else
      echo "[OK] LoRa rail ON and meshtasticd running -> open https://localhost (stop with: aio-launch off)."
    fi
    ;;
  off)
    svc_ctl stop tar1090.service
    svc_ctl stop readsb.service
    svc_ctl stop lighttpd.service
    svc_ctl stop meshtasticd.service
    svc_ctl stop gpsd.service
    svc_ctl stop gpsd.socket
    rail_set SDR off
    rail_set GPS off
    rail_set LORA off
    ;;
  *)
    cat <<'USAGE'
Usage: aio-launch <mode>
  sdrpp      Stop legacy ADS-B services, power SDR ON, launch SDR++, power SDR OFF on exit
  gps        Stop gpsd, power GPS ON, launch gps-client (or PyGPSClient), power GPS OFF on exit
  wardrive   Power USB + GPS ON and start gpsd (localhost:2947) for Kismet / gps-client
  adsb       Power SDR ON, launch adsb-radar (auto SDR OFF on exit; fallback: readsb+tar1090)
  adsb-stop  Stop legacy readsb/tar1090/lighttpd & power SDR OFF (frees RTL-SDR for SDR++)
  lora       Antenna safety popup -> power LoRa ON, start meshtasticd & meshtastic-ui, power OFF on exit
  lora-web   Antenna safety popup -> power LoRa ON, start meshtasticd & open https://localhost
  off        Stop readsb/tar1090/lighttpd/meshtasticd/gpsd & power SDR/GPS/LORA OFF (keeps USB ON)
USAGE
    ;;
esac
EOF
  sudo chmod 0755 "${AIO_LAUNCH_BIN}"
  ok "Smart launcher installed: /usr/local/bin/aio-launch"

  # 4) Clean LXQt / XDG Start Menu overrides in ~/.local/share/applications/
  local app_dir="${HOME}/.local/share/applications"
  mkdir -p "${app_dir}"

  if [[ "${WITH_SDR}" -eq 1 ]]; then
    local sdr_desktop="sdrpp.desktop"
    if [[ -f /usr/share/applications/sdrpp-brown.desktop ]]; then
      sdr_desktop="sdrpp-brown.desktop"
    fi
    cat > "${app_dir}/${sdr_desktop}" <<'EOF'
[Desktop Entry]
Type=Application
Name=SDR++ (AIO v2)
Comment=RTL-SDR Receiver (auto-switches SDR rail & stops legacy readsb)
Exec=/usr/local/bin/aio-launch sdrpp
Icon=sdrpp
Terminal=false
Categories=AudioVideo;Network;HamRadio;Utility;
EOF
  fi

  if [[ "${WITH_GPS}" -eq 1 ]]; then
    if command -v gps-client >/dev/null 2>&1; then
      local gps_icon="utilities-system-monitor"
      if [[ -f /usr/share/applications/gps-client.desktop ]]; then
        local detected_gps_icon
        detected_gps_icon="$(awk -F= '/^Icon=/{print $2; exit}' /usr/share/applications/gps-client.desktop)"
        [[ -n "${detected_gps_icon}" ]] && gps_icon="${detected_gps_icon}"
      fi
      cat > "${app_dir}/gps-client.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=GPS Client (AIO v2)
Comment=Native GNSS / GPS Client (auto-switches GPS rail ON/OFF)
Exec=/usr/local/bin/aio-launch gps
Icon=${gps_icon}
Terminal=false
Categories=Utility;Science;
EOF
      if [[ ! -x "${HOME}/.local/bin/pygpsclient" ]] && ! command -v pygpsclient >/dev/null 2>&1; then
        rm -f "${app_dir}/pygpsclient.desktop"
      fi
    else
      cat > "${app_dir}/pygpsclient.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=PyGPSClient (AIO v2)
Comment=GNSS / GPS GUI (auto-switches GPS rail & stops gpsd)
Exec=/usr/local/bin/aio-launch gps
Icon=utilities-system-monitor
Terminal=false
Categories=Utility;Science;
EOF
    fi
  fi

  if [[ "${WITH_ADSB}" -eq 1 ]]; then
    rm -f "${app_dir}/uconsole-tar1090-start.desktop"
    if command -v adsb-radar >/dev/null 2>&1; then
      local adsb_icon="network-wireless"
      if [[ -f /usr/share/applications/adsb-radar.desktop ]]; then
        local detected_adsb_icon
        detected_adsb_icon="$(awk -F= '/^Icon=/{print $2; exit}' /usr/share/applications/adsb-radar.desktop)"
        [[ -n "${detected_adsb_icon}" ]] && adsb_icon="${detected_adsb_icon}"
      fi
      cat > "${app_dir}/adsb-radar.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=ADSB Radar (AIO v2)
Comment=Standalone 1090 MHz ADS-B Radar (auto-switches SDR rail ON/OFF)
Exec=/usr/local/bin/aio-launch adsb
Icon=${adsb_icon}
Terminal=false
Categories=Network;Science;Utility;
EOF
      if [[ ! -d /usr/local/share/tar1090 && ! -d /usr/share/tar1090 ]]; then
        rm -f "${app_dir}/tar1090.desktop" "${app_dir}/uconsole-tar1090-stop.desktop"
      fi
    else
      local tar_icon="network-wireless"
      if [[ -f /usr/share/icons/tar1090.png ]]; then
        tar_icon="/usr/share/icons/tar1090.png"
      fi
      cat > "${app_dir}/tar1090.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=tar1090 ADS-B (Start)
Comment=Enable SDR rail, start readsb + tar1090 + lighttpd & open live aircraft map
Exec=/usr/local/bin/aio-launch adsb
Icon=${tar_icon}
Terminal=false
Categories=Network;Science;Utility;
EOF
      cat > "${app_dir}/uconsole-tar1090-stop.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=tar1090 ADS-B (Stop)
Comment=Stop readsb/tar1090/lighttpd & power off SDR rail (frees RTL-SDR for SDR++)
Exec=/usr/local/bin/aio-launch adsb-stop
Icon=process-stop
Terminal=false
Categories=Network;Science;Utility;
EOF
    fi
  fi

  if [[ "${WITH_LORA}" -eq 1 ]]; then
    local mesh_icon="network-wireless"
    if [[ -f /usr/share/icons/meshtastic.png ]]; then
      mesh_icon="/usr/share/icons/meshtastic.png"
    fi
    cat > "${app_dir}/meshtastic-mui.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Meshtastic MUI (AIO v2)
Comment=LoRa Mesh UI (antenna safety check + auto LORA rail & meshtasticd)
Exec=/usr/local/bin/aio-launch lora
Icon=${mesh_icon}
Terminal=false
Categories=Network;HamRadio;Utility;
EOF
    cat > "${app_dir}/meshtastic-web.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Meshtastic Web (AIO v2)
Comment=LoRa Mesh Web UI https://localhost (antenna safety check + auto LORA rail & meshtasticd)
Exec=/usr/local/bin/aio-launch lora-web
Icon=${mesh_icon}
Terminal=false
Categories=Network;HamRadio;Utility;
EOF
  fi

  cat > "${app_dir}/uconsole-aio-rf-off.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=AIO v2: RF Modules OFF
Comment=Stop readsb/tar1090/lighttpd/meshtasticd/gpsd & switch SDR, GPS and LoRa power rails OFF
Exec=/usr/local/bin/aio-launch off
Icon=system-shutdown
Terminal=false
Categories=System;Utility;
EOF

  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "${app_dir}" 2>/dev/null || true
  fi
  ok "LXQt Start Menu wrappers updated in ~/.local/share/applications/."
}

print_summary() {
  step "Done!"
  ok "Installation for ${OS_ID} (${OS_CODENAME}) complete."
  echo ""
  echo "Useful commands (as regular user, WITHOUT sudo):"
  echo "  aiov2_ctl --status              # Show status of all 4 power rails"
  echo "  aiov2_ctl --boot-rails-status   # Verify saved boot defaults"
  echo "  aiov2_ctl SDR on  / SDR off     # Toggle RTL-SDR rail on/off"
  echo "  aiov2_ctl GPS on  / GPS off     # Toggle GPS rail on/off"
  echo "  aiov2_ctl LORA on / LORA off    # Toggle LoRa rail (ONLY with 868 MHz antenna!)"
  echo "  aio-launch sdrpp|gps|adsb|lora|lora-web|off  # Smart launcher (rail + service + app automatically)"
  echo ""
  if [[ "${NEEDS_REBOOT}" -eq 1 ]]; then
    warn "New hardware groups were added -> please reboot once now (sudo reboot)!"
  else
    info "Test directly: aiov2_ctl --status"
  fi
}

main() {
  parse_args "$@"
  require_non_root_user
  detect_os
  preflight_checks

  if [[ "${CHECK_ONLY}" -eq 1 ]]; then
    ok "Diagnostics check complete."
    exit 0
  fi

  if [[ "${LAUNCHERS_ONLY}" -eq 1 ]]; then
    detect_installed_apps_for_launchers
    if [[ "${DRY_RUN}" -eq 1 ]]; then
      step "5. THEORETICAL DRY-RUN (NOTHING will be installed or modified!)"
      info "Planned actions during a real run (without --dry-run):"
      [[ "${WITH_SDR}" -eq 1 || "${WITH_ADSB}" -eq 1 ]] && echo "  • RTL-SDR USB permissions: Write udev rule (${RTL_UDEV_RULE_FILE}) for SDR++ & adsb-radar"
      [[ "${WITH_LORA}" -eq 1 ]] && echo "  • LoRa CM5 fix: Auto-configure RP1 gpiochip number in /etc/meshtasticd/config.yaml (if present)"
      echo "  • Menu integration: Install Polkit rule (${POLKIT_RULE_FILE}), /usr/local/bin/aio-launch & LXQt .desktop launchers"
      echo ""
      ok "Dry-run complete. ZERO files were modified."
      info "To perform the actual installation, re-run the same command WITHOUT '--dry-run'."
      exit 0
    fi
    configure_launchers_and_polkit
    print_summary
    exit 0
  fi

  select_modules
  ensure_meshtastic_repo
  build_package_plan

  if [[ "${DRY_RUN}" -eq 1 ]]; then
    run_dry_run_simulation
    exit 0
  fi

  configure_gpio_permissions
  install_packages
  install_aiov2_ctl
  configure_battery_friendly_defaults
  configure_launchers_and_polkit
  print_summary
}

main "$@"

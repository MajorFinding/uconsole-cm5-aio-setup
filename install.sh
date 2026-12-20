#!/usr/bin/env bash
# ==============================================================================
# uConsole CM5 + Hacker Gadgets AIO v2 — Modularer Installer & Dry-Run Checker
# Repository: https://github.com/majorfinding/uconsole-cm5-aio-setup
# Zielsysteme: Parrot Security OS (z. B. 7.5 "echo" / Debian 13 Basis) & Debian 13 (Trixie)
# 20.12.2026 2
# Vorteile gegenüber manuellen Foren-Guides:
#  - Automatische OS- & Debian-Basis-Erkennung (Parrot "echo" -> Debian 13 / Trixie)
#  - Echter --dry-run Testlauf (apt-get install --simulate) vor jeder Änderung
#  - Nutzt native APT-Pakete (kein --break-system-packages nötig auf Parrot 7.5 / Trixie)
#  - Zieht immer das aktuelle offizielle Upstream-Repo hackergadgets/aiov2_ctl
#  - Saubere CM5-gpiomem-udev-Rechte + Gruppe "gpio" (KEIN unsicheres SUID auf pinctrl!)
#  - Modulare App-Auswahl (SDR++, GPS, ADS-B, LoRa) ohne erzwungene Hintergrunddienste
#  - Akkuschonende Boot-Defaults (USB an für AC1200; SDR/GPS/LoRa aus bis manueller Klick)
# ==============================================================================

set -euo pipefail

# --- Farben & Ausgabe-Helfer --------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

info()  { printf "${CYAN}[INFO]${RESET}  %s\n" "$*"; }
ok()    { printf "${GREEN}[OK]${RESET}    %s\n" "$*"; }
warn()  { printf "${YELLOW}[WARN]${RESET}  %s\n" "$*"; }
err()   { printf "${RED}[FEHLER]${RESET} %s\n" "$*" >&2; }
step()  { printf "\n${BOLD}=== %s ===${RESET}\n" "$*"; }

# --- Konfiguration & Standard-Flags -------------------------------------------
AIOV2_UPSTREAM_REPO="https://github.com/hackergadgets/aiov2_ctl.git"
AIOV2_CLONE_DIR="${HOME}/aiov2_ctl"
UDEV_RULE_FILE="/etc/udev/rules.d/99-uconsole-gpio.rules"
RTL_BLACKLIST_FILE="/etc/modprobe.d/blacklist-rtlsdr.conf"
MESHTASTIC_KEYRING="/usr/share/keyrings/meshtastic-obs-archive-keyring.gpg"
MESHTASTIC_LIST_FILE="/etc/apt/sources.list.d/meshtastic-obs.list"

DRY_RUN=0
CHECK_ONLY=0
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
Verwendung: ./install.sh [OPTIONEN]

Modi:
  --dry-run        Theoretischer Testlauf (prüft OS, Rechte, Repo & simuliert alle APT-Pakete;
                   ändert NICHTS am System!)
  --check          Nur System-, Hardware- & Rechte-Diagnose anzeigen (ohne APT-Simulation)

Modulare App-Auswahl (ohne diese Flags erscheint ein interaktives Auswahlmenü):
  --with-sdr       RTL-SDR Tools + DVB-T-Blacklist + SDR++ (sdrpp-brown, falls im Repo)
  --with-gps       gpsd + gpsd-clients + PyGPSClient (gpsd Boot-Autoscan deaktiviert)
  --with-adsb      readsb + tar1090 (Autostart deaktiviert für maximale Akkulaufzeit)
  --with-lora      Meshtastic (meshtastic-mui / meshtasticd; Autostart deaktiviert)
  --all            Alle 4 optionalen App-Module auswählen
  --no-apps        Nur Fundament installieren (Hardware-Tools, GPIO-Rechte & aiov2_ctl)

Weitere Optionen:
  -y, --yes        Rückfragen automatisch bestätigen (für automatisierte Läufe)
  -h, --help       Diese Hilfe anzeigen

Beispiele:
  ./install.sh --dry-run --with-sdr --with-gps
  ./install.sh --with-sdr --with-gps --with-adsb
  ./install.sh --no-apps
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run)   DRY_RUN=1 ;;
      --check)     CHECK_ONLY=1; DRY_RUN=1 ;;
      --with-sdr)  WITH_SDR=1; NON_INTERACTIVE=1 ;;
      --with-gps)  WITH_GPS=1; NON_INTERACTIVE=1 ;;
      --with-adsb) WITH_ADSB=1; NON_INTERACTIVE=1 ;;
      --with-lora) WITH_LORA=1; NON_INTERACTIVE=1 ;;
      --all)       WITH_SDR=1; WITH_GPS=1; WITH_ADSB=1; WITH_LORA=1; NON_INTERACTIVE=1 ;;
      --no-apps)   NO_APPS=1; NON_INTERACTIVE=1 ;;
      -y|--yes)    AUTO_YES=1 ;;
      -h|--help)   usage; exit 0 ;;
      *)           err "Unbekannte Option: $1"; usage; exit 1 ;;
    esac
    shift
  done
}

# --- Sicherheitsprüfung: niemals als root starten -----------------------------
require_non_root_user() {
  if [[ "${EUID}" -eq 0 ]]; then
    err "Bitte dieses Skript als NORMALER Benutzer ausführen (NICHT mit sudo ./install.sh)!"
    err "Grund: Autostart (~/.config/autostart) und Gruppenrechte werden für deinen Benutzer eingerichtet."
    err "Das Skript fordert sudo intern automatisch nur dort an, wo es wirklich nötig ist."
    exit 1
  fi
}

# --- OS- & Debian-Basis-Erkennung ---------------------------------------------
detect_os() {
  step "1. System- & OS-Erkennung"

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

  info "Benutzer:     ${USER} (Gruppen: $(id -nG))"
  info "Distribution: ${OS_ID} — ${OS_VERSION} (Codename: ${OS_CODENAME})"
  info "Debian-Basis: ${DEBIAN_BASE}"
  info "Kernel/Arch:  $(uname -r) ($(uname -m))"

  if [[ "$(uname -m)" != "aarch64" ]]; then
    warn "Architektur ist nicht aarch64 (ARM64) – einige uConsole/CM5-Pakete könnten fehlen."
  fi
}

# --- Hardware-, Kernel- & Rechte-Preflight ------------------------------------
preflight_checks() {
  step "2. Hardware-, CM5-GPIO- & Rechte-Diagnose"

  # 1) /dev/gpiomem* & /dev/gpiochip* prüfen
  if ls /dev/gpiomem* >/dev/null 2>&1; then
    local gpiomem_sample
    gpiomem_sample="$(ls -l /dev/gpiomem0 2>/dev/null || ls -l /dev/gpiomem* | head -n 1)"
    ok "CM5/RP1 gpiomem gefunden: ${gpiomem_sample}"
  else
    warn "Kein /dev/gpiomem* gefunden – läuft der uConsole-CM5-Kernel korrekt?"
  fi

  # 2) Benutzer-Gruppen prüfen
  local missing_groups=()
  for grp in gpio dialout i2c spi plugdev; do
    if getent group "${grp}" >/dev/null 2>&1; then
      if ! id -nG "${USER}" | tr ' ' '\n' | grep -qx "${grp}"; then
        missing_groups+=("${grp}")
      fi
    fi
  done

  if [[ ${#missing_groups[@]} -eq 0 ]]; then
    ok "Benutzer '${USER}' ist bereits in allen relevanten Hardware-Gruppen."
  else
    warn "Benutzer '${USER}' fehlen Gruppen: ${missing_groups[*]} (werden bei Installation ergänzt)."
  fi

  # 3) Warnung bei altem, unsicherem SUID-Bit auf pinctrl oder altem sudoers-Rest
  if [[ -x /usr/bin/pinctrl && -u /usr/bin/pinctrl ]]; then
    warn "Altes SUID-Bit auf /usr/bin/pinctrl erkannt! Mit Gruppe 'gpio' + gpiomem-Rechten ist das unnötig."
    warn "Empfohlene Bereinigung: sudo chmod u-s /usr/bin/pinctrl"
  fi
  if [[ -f /etc/sudoers.d/aiov2_ctl ]]; then
    warn "Veraltete /etc/sudoers.d/aiov2_ctl gefunden – wird bei sauberem gpio-Zugriff nicht benötigt."
  fi

  # 4) /boot/firmware/config.txt kurz prüfen
  local cfg="/boot/firmware/config.txt"
  if [[ -r "${cfg}" ]]; then
    grep -q "i2c_arm=on" "${cfg}" && ok "config.txt: dtparam=i2c_arm=on aktiv" || warn "config.txt: dtparam=i2c_arm=on fehlt (für AIO-RTC empfohlen)"
    grep -q "spi1-1cs" "${cfg}"   && ok "config.txt: dtoverlay=spi1-1cs aktiv (LoRa SPI1)" || warn "config.txt: dtoverlay=spi1-1cs nicht gefunden"
  fi

  # 5) Upstream-Erreichbarkeit von hackergadgets/aiov2_ctl prüfen
  if command -v git >/dev/null 2>&1; then
    if git ls-remote --exit-code "${AIOV2_UPSTREAM_REPO}" HEAD >/dev/null 2>&1; then
      ok "GitHub Upstream erreichbar: ${AIOV2_UPSTREAM_REPO}"
    else
      warn "GitHub Upstream (${AIOV2_UPSTREAM_REPO}) aktuell nicht erreichbar – Internetverbindung prüfen!"
    fi
  else
    warn "'git' ist noch nicht installiert (wird im Basis-Paket mitinstalliert)."
  fi
}

# --- Interaktive Modulauswahl -------------------------------------------------
ask_yes_no() {
  local prompt="$1"
  local default_ans="$2" # y or n
  local reply=""
  if [[ "${AUTO_YES}" -eq 1 ]]; then
    [[ "${default_ans}" == "y" ]]
    return
  fi
  if [[ "${default_ans}" == "y" ]]; then
    read -r -p "${prompt} [J/n]: " reply
    reply="${reply:-j}"
  else
    read -r -p "${prompt} [j/N]: " reply
    reply="${reply:-n}"
  fi
  [[ "${reply}" =~ ^[JjYy]$ ]]
}

select_modules() {
  if [[ "${NON_INTERACTIVE}" -eq 1 || "${CHECK_ONLY}" -eq 1 ]]; then
    return
  fi

  step "3. Modulare App-Auswahl"
  info "Das Fundament (Hardware-Tools, GPIO-Rechte, aiov2_ctl CLI & Tray-GUI) wird immer geprüft/installiert."
  info "Wähle zusätzlich, welche optionalen AIO-v2-App-Module eingerichtet werden sollen:"
  echo ""

  if ask_yes_no "  [1/4] RTL-SDR & SDR++ (rtl-sdr, DVB-T-Blacklist, sdrpp-brown)" "y"; then WITH_SDR=1; fi
  if ask_yes_no "  [2/4] GPS & PyGPSClient (gpsd ohne Auto-Scan, pygpsclient)" "y"; then WITH_GPS=1; fi
  if ask_yes_no "  [3/4] ADS-B Flugtracking (readsb + tar1090, Autostart AUS)" "n"; then WITH_ADSB=1; fi
  if ask_yes_no "  [4/4] LoRa / Meshtastic (meshtastic-mui, Autostart AUS)" "n"; then WITH_LORA=1; fi
}

# --- Prüfen, ob ein APT-Paket einen gültigen Installations-Kandidaten hat -----
apt_has_candidate() {
  local pkg="$1"
  local cand
  cand="$(apt-cache policy "${pkg}" 2>/dev/null | awk '/Candidate:/ {print $2; exit}')"
  [[ -n "${cand}" && "${cand}" != "(none)" ]]
}

# --- Offizielles Meshtastic OBS APT-Repository einbinden ---
ensure_meshtastic_repo() {
  if [[ "${WITH_LORA}" -ne 1 ]]; then
    return
  fi

  if apt_has_candidate "meshtasticd"; then
    ok "Paket 'meshtasticd' ist bereits in deinen APT-Quellen verfügbar."
    return
  fi

  NEED_MESHTASTIC_REPO=1

  if [[ "${DRY_RUN}" -eq 1 ]]; then
    if command -v curl >/dev/null 2>&1; then
      if curl -fsSI --connect-timeout 8 "${MESHTASTIC_REPO_BASE}/Release.key" >/dev/null 2>&1; then
        ok "Offizielles Meshtastic OBS-Repo (${MESHTASTIC_OBS_DIST}) erreichbar: ${MESHTASTIC_REPO_BASE}"
      else
        warn "Offizielles Meshtastic OBS-Repo (${MESHTASTIC_REPO_BASE}) aktuell nicht erreichbar – Internetverbindung prüfen!"
      fi
    fi
    info "Dry-Run: Das offizielle Meshtastic OBS-Repo (${MESHTASTIC_OBS_DIST}) ist noch nicht hinterlegt und wird im Testlauf NICHT geschrieben. Bei der echten Installation richtet das Skript es automatisch ein und installiert 'meshtasticd' + 'meshtastic-mui'."
    return
  fi

  step "Offizielles Meshtastic OBS APT-Repository einbinden"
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
    ok "Offizielles Meshtastic OBS-Repo (${MESHTASTIC_OBS_DIST}) erfolgreich eingerichtet ('meshtasticd' verfügbar)."
  else
    warn "Meshtastic OBS-Repo wurde eingetragen, aber 'meshtasticd' hat weiterhin keinen Kandidaten – Repo/Netzwerk prüfen."
  fi
}

# --- Dynamische Paketliste für aktuelles OS zusammenstellen -------------------
declare -a APT_PACKAGES=()
declare -a MISSING_OPTIONAL=()
NEED_PIP_PYSTRAY=0
NEED_PIPX_PYGPSCLIENT=0

build_package_plan() {
  step "4. Paket-Plan für ${OS_ID} (${OS_CODENAME}) erstellen"

  local base_pkgs=(
    git curl i2c-tools pciutils usbutils nvme-cli hdparm
    build-essential dkms pinctrl
    python3 python3-pyqt6 python3-pil
  )

  for p in "${base_pkgs[@]}"; do
    if apt_has_candidate "${p}"; then
      APT_PACKAGES+=("${p}")
    else
      warn "Basis-Paket '${p}' hat keinen APT-Kandidaten (Repo/apt update prüfen)."
    fi
  done

  # Python-GPIO-Bindings: Debian 13 / Parrot 7.5 nutzt python3-libgpiod (Fallback: python3-gpiod)
  if apt_has_candidate "python3-libgpiod"; then
    APT_PACKAGES+=("python3-libgpiod")
  elif apt_has_candidate "python3-gpiod"; then
    APT_PACKAGES+=("python3-gpiod")
  fi

  # python3-pystray: Bevorzugt nativ via APT (auf Parrot 7.5 / Trixie vorhanden!)
  if apt_has_candidate "python3-pystray"; then
    APT_PACKAGES+=("python3-pystray")
    ok "python3-pystray ist nativ per APT verfügbar (kein pip-Hack nötig)."
  else
    NEED_PIP_PYSTRAY=1
    warn "python3-pystray nicht via APT gefunden – Fallback via pipx/venv wird eingeplant."
  fi

  # Optionales Modul 1: SDR
  if [[ "${WITH_SDR}" -eq 1 ]]; then
    for p in rtl-sdr sdrpp-brown; do
      if apt_has_candidate "${p}"; then
        APT_PACKAGES+=("${p}")
      else
        MISSING_OPTIONAL+=("${p} (SDR)")
      fi
    done

    # Parrot echo-backports Fix: falls libasound2t64 neuer als Standard-Candidate ist, passende libasound2-dev Version pinnen
    if apt_has_candidate "sdrpp-brown"; then
      local alsa_inst alsa_dev_cand
      alsa_inst="$(dpkg-query -W -f='${Status}|${Version}\n' libasound2t64 2>/dev/null | awk -F'|' '$1 == "install ok installed" {print $2; exit}' || true)"
      alsa_dev_cand="$(apt-cache policy libasound2-dev 2>/dev/null | awk '/Candidate:/ {print $2; exit}' || true)"
      if [[ -n "${alsa_inst}" && -n "${alsa_dev_cand}" && "${alsa_inst}" != "${alsa_dev_cand}" ]]; then
        if apt-cache policy libasound2-dev 2>/dev/null | grep -Fq "${alsa_inst}"; then
          APT_PACKAGES+=("libasound2-dev=${alsa_inst}")
          ok "ALSA-Backports erkannt: pinne 'libasound2-dev=${alsa_inst}' passend zu installiertem libasound2t64 (verhindert sdrpp-brown Konflikt)."
        fi
      fi
    fi
  fi

  # Optionales Modul 2: GPS
  if [[ "${WITH_GPS}" -eq 1 ]]; then
    for p in gpsd gpsd-clients; do
      if apt_has_candidate "${p}"; then
        APT_PACKAGES+=("${p}")
      else
        MISSING_OPTIONAL+=("${p} (GPS)")
      fi
    done
    if apt_has_candidate "pygpsclient"; then
      APT_PACKAGES+=("pygpsclient")
    else
      NEED_PIPX_PYGPSCLIENT=1
      if apt_has_candidate "pipx"; then
        APT_PACKAGES+=("pipx")
      fi
      info "pygpsclient nicht als APT-Paket vorhanden – wird sauber isoliert via pipx installiert."
    fi
  fi

  # Optionales Modul 3: ADS-B
  if [[ "${WITH_ADSB}" -eq 1 ]]; then
    for p in readsb tar1090; do
      if apt_has_candidate "${p}"; then
        APT_PACKAGES+=("${p}")
      else
        MISSING_OPTIONAL+=("${p} (ADS-B)")
      fi
    done
  fi

  # Optionales Modul 4: LoRa / Meshtastic (meshtastic-mui benötigt zwingend meshtasticd)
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
        warn "Im Dry-Run vorerst übersprungen (meshtasticd folgt nach automatischer Einrichtung des offiziellen Meshtastic ${MESHTASTIC_OBS_DIST} OBS-Repos)."
      fi
    fi
  fi

  info "Geplante APT-Pakete (${#APT_PACKAGES[@]}): ${APT_PACKAGES[*]}"
  if [[ ${#MISSING_OPTIONAL[@]} -gt 0 ]]; then
    warn "Noch nicht im aktuellen APT-Cache (im Dry-Run übersprungen): ${MISSING_OPTIONAL[*]}"
    warn "Hinweis: Pakete wie sdrpp-brown/tar1090 nutzen das ak-rex APT-Repo; meshtasticd wird beim echten Lauf automatisch aus dem offiziellen Meshtastic OBS-Repo bezogen."
  fi
}

# --- Theoretischer Testlauf (--dry-run) via apt-get --simulate ----------------
run_dry_run_simulation() {
  step "5. THEORETISCHER TESTLAUF (Dry-Run — es wird NICHTS installiert!)"

  if [[ ${#APT_PACKAGES[@]} -eq 0 ]]; then
    err "Keine APT-Pakete im Plan – bitte zuerst 'sudo apt update' ausführen."
    exit 1
  fi

  info "Simuliere APT-Abhängigkeitsauflösung mit 'apt-get install --simulate'..."
  if apt-get install --simulate "${APT_PACKAGES[@]}"; then
    ok "APT-Simulation ERFOLGREICH: Keine kaputten Abhängigkeiten oder Paketkonflikte gefunden!"
  else
    err "APT-Simulation FEHLGESCHLAGEN! Siehe Konflikte oben – Problem erst klären, bevor du echt installierst."
    exit 1
  fi

  echo ""
  info "Geplante weitere Aktionen bei echtem Lauf (ohne --dry-run):"
  echo "  • CM5-GPIO udev-Regel sicherstellen: ${UDEV_RULE_FILE} (gpiomem* & gpiochip* -> Gruppe gpio)"
  echo "  • Benutzer '${USER}' in Hardware-Gruppen (gpio, dialout, i2c, spi, plugdev) aufnehmen"
  echo "  • Upstream klonen/aktualisieren: ${AIOV2_UPSTREAM_REPO} -> ${AIOV2_CLONE_DIR}"
  echo "  • Installieren via: sudo python3 ./aiov2_ctl.py --install"
  echo "  • Boot-Rails setzen: USB=on (für AC1200), GPS/SDR/LORA=off (akkuschonend)"
  echo "  • Nicht-Root Tray-Autostart anlegen: ~/.config/autostart/aiov2_ctl.desktop"
  [[ "${WITH_SDR}"  -eq 1 ]] && echo "  • SDR: DVB-T-Blacklist (${RTL_BLACKLIST_FILE}) anlegen"
  [[ "${WITH_GPS}"  -eq 1 ]] && echo "  • GPS: gpsd Boot-Autostart & USBAUTO deaktivieren (kein Pin-/USB-Scan beim Boot)"
  [[ "${WITH_ADSB}" -eq 1 ]] && echo "  • ADS-B: readsb.service Autostart deaktivieren (SDR bleibt beim Boot aus)"
  [[ "${WITH_LORA}" -eq 1 && "${NEED_MESHTASTIC_REPO}" -eq 1 ]] && echo "  • LoRa: Offizielles Meshtastic OBS-Repo (${MESHTASTIC_OBS_DIST}) + GPG-Key einrichten & meshtasticd + meshtastic-mui installieren"
  [[ "${WITH_LORA}" -eq 1 ]] && echo "  • LoRa: meshtasticd.service Autostart deaktivieren (kein Senden ohne Antenne)"
  echo ""
  ok "Dry-Run abgeschlossen. Es wurden KEINE Dateien verändert."
  info "Für die echte Installation einfach denselben Befehl OHNE '--dry-run' starten."
}

# --- Echte Installation -------------------------------------------------------
configure_gpio_permissions() {
  step "5. CM5-GPIO-Rechte (udev) & Benutzer-Gruppen einrichten"

  sudo groupadd -f gpio
  sudo tee "${UDEV_RULE_FILE}" >/dev/null <<'EOF'
# ClockworkPi uConsole CM5 (RP1) — Non-root GPIO & pinctrl Zugriff für Gruppe "gpio"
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
        info "Benutzer '${USER}' zur Gruppe '${grp}' hinzugefügt."
      fi
    fi
  done

  ok "GPIO-udev-Regel aktiv (kein unsicheres SUID-Bit auf pinctrl erforderlich)."
}

install_packages() {
  step "6. Pakete installieren (APT)"

  if [[ "${APT_UPDATED}" -eq 0 ]]; then
    sudo apt-get update
    APT_UPDATED=1
  fi
  sudo apt-get install -y "${APT_PACKAGES[@]}"

  if [[ "${NEED_PIP_PYSTRAY}" -eq 1 ]]; then
    warn "Installiere pystray-Fallback über pip3 (--user)..."
    sudo apt-get install -y python3-pip
    pip3 install --user --break-system-packages pystray
  fi

  if [[ "${NEED_PIPX_PYGPSCLIENT}" -eq 1 ]] && command -v pipx >/dev/null 2>&1; then
    info "Installiere PyGPSClient sauber isoliert über pipx..."
    pipx ensurepath || true
    pipx install pygpsclient || warn "pipx install pygpsclient fehlgeschlagen – ggf. manuell prüfen."
  fi

  ok "Alle gewählten Pakete wurden installiert."
}

install_aiov2_ctl() {
  step "7. Aktuelles offizielles aiov2_ctl installieren"

  if [[ -d "${AIOV2_CLONE_DIR}/.git" ]]; then
    info "Aktualisiere bestehendes Repo in ${AIOV2_CLONE_DIR}..."
    git -C "${AIOV2_CLONE_DIR}" pull --ff-only
  else
    info "Klone ${AIOV2_UPSTREAM_REPO} nach ${AIOV2_CLONE_DIR}..."
    git clone "${AIOV2_UPSTREAM_REPO}" "${AIOV2_CLONE_DIR}"
  fi

  (
    cd "${AIOV2_CLONE_DIR}"
    sudo python3 ./aiov2_ctl.py --install
  )

  # Nicht-Root LXQt/XDG Autostart sicherstellen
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

  ok "aiov2_ctl & Nicht-Root Tray-Autostart eingerichtet."
}

configure_battery_friendly_defaults() {
  step "8. Akkuschonende Boot-Defaults & Dienst-Konfiguration"

  # Boot-Rails: Internes USB-Rail AN (Basis für AC1200 in Schritt 5), Funkmodule AUS
  if command -v aiov2_ctl >/dev/null 2>&1; then
    sudo aiov2_ctl --boot-rail USB on  || true
    sudo aiov2_ctl --boot-rail GPS off || true
    sudo aiov2_ctl --boot-rail LORA off || true
    sudo aiov2_ctl --boot-rail SDR off || true
    sudo aiov2_ctl USB on || true
    ok "Boot-Rails gesetzt: USB=on (AC1200), GPS/SDR/LORA=off."
  fi

  # SDR: DVB-T Kernelmodul auf Blacklist
  if [[ "${WITH_SDR}" -eq 1 ]]; then
    sudo tee "${RTL_BLACKLIST_FILE}" >/dev/null <<'EOF'
blacklist dvb_usb_rtl28xxu
blacklist rtl2832
blacklist rtl2830
EOF
    ok "RTL-SDR DVB-T-Blacklist geschrieben (${RTL_BLACKLIST_FILE})."
  fi

  # GPS: gpsd Boot-Autoscan & Autostart deaktivieren (verhindert USB-/Pin-Konflikte)
  if [[ "${WITH_GPS}" -eq 1 ]]; then
    if [[ -f /etc/default/gpsd ]]; then
      sudo sed -i 's/^USBAUTO=.*/USBAUTO="false"/' /etc/default/gpsd || true
    fi
    sudo systemctl disable --now gpsd.service gpsd.socket 2>/dev/null || true
    ok "gpsd Autostart & USBAUTO deaktiviert (startet nur bei Bedarf)."
  fi

  # ADS-B: readsb Autostart deaktivieren
  if [[ "${WITH_ADSB}" -eq 1 ]]; then
    sudo systemctl disable --now readsb.service 2>/dev/null || true
    ok "readsb.service Autostart deaktiviert (SDR bleibt beim Boot aus)."
  fi

  # LoRa: meshtasticd Autostart deaktivieren (HF-Schutz ohne Antenne!)
  if [[ "${WITH_LORA}" -eq 1 ]]; then
    sudo systemctl disable --now meshtasticd.service 2>/dev/null || true
    ok "meshtasticd.service Autostart deaktiviert (erst nach Antennen-Check & 'aiov2_ctl LORA on' starten)."
  fi
}

print_summary() {
  step "Fertig!"
  ok "Installation für ${OS_ID} (${OS_CODENAME}) abgeschlossen."
  echo ""
  echo "Nützliche Befehle (als normaler Benutzer, OHNE sudo):"
  echo "  aiov2_ctl --status              # Status aller 4 Power-Rails anzeigen"
  echo "  aiov2_ctl --boot-rails-status   # Gespeicherte Boot-Defaults prüfen"
  echo "  aiov2_ctl SDR on  / SDR off     # RTL-SDR gezielt ein-/ausschalten"
  echo "  aiov2_ctl GPS on  / GPS off     # GPS gezielt ein-/ausschalten"
  echo "  aiov2_ctl LORA on / LORA off    # LoRa (NUR mit 868-MHz-Antenne!)"
  echo ""
  if [[ "${NEEDS_REBOOT}" -eq 1 ]]; then
    warn "Neue Hardware-Gruppen wurden hinzugefügt -> bitte jetzt einmal neu starten (sudo reboot)!"
  else
    info "Teste direkt: aiov2_ctl --status"
  fi
}

main() {
  parse_args "$@"
  require_non_root_user
  detect_os
  preflight_checks

  if [[ "${CHECK_ONLY}" -eq 1 ]]; then
    ok "Diagnose-Check abgeschlossen."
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
  print_summary
}

main "$@"

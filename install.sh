#!/usr/bin/env bash
# ==============================================================================
# uConsole CM5 + Hacker Gadgets AIO v2 — Modularer Installer & Dry-Run Checker
# Repository: https://github.com/majorfinding/uconsole-cm5-aio-setup
# Zielsysteme: Parrot Security OS (z. B. 7.5 "echo" / Debian 13 Basis) & Debian 13 (Trixie)
# 2026:12:21T23:38
# Vorteile gegenüber manuellen Foren-Guides:
#  - Automatische OS- & Debian-Basis-Erkennung (Parrot "echo" -> Debian 13 / Trixie)
#  - Echter --dry-run Testlauf (apt-get install --simulate) vor jeder Änderung
#  - Nutzt native APT-Pakete (kein --break-system-packages nötig auf Parrot 7.5 / Trixie)
#  - Zieht immer das aktuelle offizielle Upstream-Repo hackergadgets/aiov2_ctl
#  - Saubere CM5-gpiomem-udev-Rechte + Gruppe "gpio" (KEIN unsicheres SUID auf pinctrl!)
#  - Modulare App-Auswahl (SDR++, GPS, ADS-B, LoRa) ohne erzwungene Hintergrunddienste
#  - Akkuschonende Boot-Defaults (USB an für AC1200; SDR/GPS/LoRa aus bis manueller Klick)
#  - Smarte Startmenü-Starter (aio-launch + Polkit): schalten Rails & Dienste automatisch ohne Autostart-Daemon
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
Verwendung: ./install.sh [OPTIONEN]

Modi:
  --dry-run        Theoretischer Testlauf (prüft OS, Rechte, Repo & simuliert alle APT-Pakete;
                   ändert NICHTS am System!)
  --check          Nur System-, Hardware- & Rechte-Diagnose anzeigen (ohne APT-Simulation)
  --launchers-only Nur Polkit-Regel, RTL-SDR udev-Regel, /usr/local/bin/aio-launch & Startmenü-
                   Wrapper für bereits installierte Apps einrichten (kein APT / kein Boot-Rail-Reset)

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
      *)                err "Unbekannte Option: $1"; usage; exit 1 ;;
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
  cand="$(LC_ALL=C apt-cache policy "${pkg}" 2>/dev/null | awk '/Candidate:/ && !f {print $2; f=1}')"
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
    build-essential dkms
    python3 python3-pyqt6 python3-pil
  )

  for p in "${base_pkgs[@]}"; do
    if apt_has_candidate "${p}"; then
      APT_PACKAGES+=("${p}")
    else
      warn "Basis-Paket '${p}' hat keinen APT-Kandidaten (Repo/apt update prüfen)."
    fi
  done

  # pinctrl: Auf CM5/RPi-Images bereits Teil von raspi-utils-core (vermeidet Datei-Konflikt mit ak-rex pinctrl)
  if command -v pinctrl >/dev/null 2>&1; then
    ok "pinctrl ist bereits vorhanden ($(command -v pinctrl)) – kein doppeltes APT-Paket nötig."
  elif apt_has_candidate "raspi-utils-core"; then
    APT_PACKAGES+=("raspi-utils-core")
  elif apt_has_candidate "pinctrl"; then
    APT_PACKAGES+=("pinctrl")
  else
    warn "Weder 'raspi-utils-core' noch 'pinctrl' als APT-Kandidat gefunden."
  fi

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
      local alsa_inst alsa_dev_policy alsa_dev_cand
      alsa_inst="$(LC_ALL=C apt-cache policy libasound2t64 2>/dev/null | awk '/Installed:/ && !f {print $2; f=1}')"
      alsa_dev_policy="$(LC_ALL=C apt-cache policy libasound2-dev 2>/dev/null || true)"
      alsa_dev_cand="$(awk '/Candidate:/ && !f {print $2; f=1}' <<< "${alsa_dev_policy}")"
      if [[ -n "${alsa_inst}" && "${alsa_inst}" != "(none)" && -n "${alsa_dev_cand}" && "${alsa_inst}" != "${alsa_dev_cand}" ]]; then
        if [[ "${alsa_dev_policy}" == *"${alsa_inst}"* ]]; then
          APT_PACKAGES+=("libasound2-dev=${alsa_inst}")
          ok "ALSA-Backports erkannt: pinne 'libasound2-dev=${alsa_inst}' passend zu installiertem libasound2t64 (verhindert sdrpp-brown Konflikt)."
        fi
      fi
    fi
  fi

  # Optionales Modul 2: GPS (pygpsclient sauber via pipx statt fehlerhaftem logname-.deb)
  if [[ "${WITH_GPS}" -eq 1 ]]; then
    for p in gpsd gpsd-clients python3-tk python3-pil.imagetk pipx; do
      if apt_has_candidate "${p}"; then
        APT_PACKAGES+=("${p}")
      else
        MISSING_OPTIONAL+=("${p} (GPS)")
      fi
    done
    NEED_PIPX_PYGPSCLIENT=1
    info "PyGPSClient wird sauber isoliert via pipx + python3-tk installiert (vermeidet den logname-Bug im ak-rex .deb unter LXQt/RDP)."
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
  [[ "${WITH_SDR}"  -eq 1 || "${WITH_ADSB}" -eq 1 ]] && echo "  • RTL-SDR USB-Rechte: udev-Regel (${RTL_UDEV_RULE_FILE}) für SDR++ & readsb anlegen"
  [[ "${WITH_GPS}"  -eq 1 ]] && echo "  • GPS: gpsd Boot-Autostart & USBAUTO deaktivieren (kein Pin-/USB-Scan beim Boot)"
  [[ "${WITH_ADSB}" -eq 1 ]] && echo "  • ADS-B: readsb.service Autostart deaktivieren (SDR bleibt beim Boot aus)"
  [[ "${WITH_LORA}" -eq 1 && "${NEED_MESHTASTIC_REPO}" -eq 1 ]] && echo "  • LoRa: Offizielles Meshtastic OBS-Repo (${MESHTASTIC_OBS_DIST}) + GPG-Key einrichten & meshtasticd + meshtastic-mui installieren"
  [[ "${WITH_LORA}" -eq 1 ]] && echo "  • LoRa: meshtasticd.service Autostart deaktivieren & CM5 RP1 gpiochip in /etc/meshtasticd/config.yaml prüfen"
  echo "  • Startmenü-Integration: Polkit-Regel (${POLKIT_RULE_FILE}), /usr/local/bin/aio-launch & LXQt .desktop-Starter einrichten"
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
    warn "Installiere pystray-Fallback über pip3 (--user)..."
    sudo apt-get install -y python3-pip
    pip3 install --user --break-system-packages pystray
  fi

  if [[ "${NEED_PIPX_PYGPSCLIENT}" -eq 1 ]] && command -v pipx >/dev/null 2>&1; then
    info "Installiere PyGPSClient sauber isoliert über pipx..."
    pipx ensurepath || true
    if [[ -x "${HOME}/.local/bin/pygpsclient" ]]; then
      pipx upgrade pygpsclient || true
    else
      pipx install pygpsclient || warn "pipx install pygpsclient fehlgeschlagen – ggf. manuell prüfen."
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

  # Boot-Rails: Internes USB-Rail AN (Basis für AC1200 in Schritt 6), Funkmodule AUS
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
    sudo systemctl disable --now readsb.service tar1090.service 2>/dev/null || true
    ok "readsb.service Autostart deaktiviert (SDR bleibt beim Boot aus)."
  fi

  # LoRa: meshtasticd Autostart deaktivieren (HF-Schutz ohne Antenne!) & CM5 RP1 gpiochip setzen
  if [[ "${WITH_LORA}" -eq 1 ]]; then
    sudo systemctl disable --now meshtasticd.service 2>/dev/null || true
    ok "meshtasticd.service Autostart deaktiviert (erst nach Antennen-Check & 'aiov2_ctl LORA on' starten)."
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
  ok "CM5 RP1 gpiochip (${rp1_chip}) in /etc/meshtasticd/config.yaml konfiguriert."
}

detect_installed_apps_for_launchers() {
  if [[ "${WITH_SDR}" -eq 0 && "${WITH_GPS}" -eq 0 && "${WITH_ADSB}" -eq 0 && "${WITH_LORA}" -eq 0 ]]; then
    info "Modus --launchers-only: Erkenne bereits installierte AIO-Apps automatisch..."
    if command -v sdrpp >/dev/null 2>&1 || command -v rtl_test >/dev/null 2>&1; then WITH_SDR=1; fi
    if [[ -x "${HOME}/.local/bin/pygpsclient" ]] || command -v pygpsclient >/dev/null 2>&1 || command -v gpsd >/dev/null 2>&1; then WITH_GPS=1; fi
    if command -v readsb >/dev/null 2>&1 || [[ -d /usr/local/share/tar1090 ]] || [[ -d /usr/share/tar1090 ]]; then WITH_ADSB=1; fi
    if command -v meshtastic-ui >/dev/null 2>&1 || command -v meshtastic-mui >/dev/null 2>&1 || command -v meshtasticd >/dev/null 2>&1; then WITH_LORA=1; fi
  fi
}

configure_launchers_and_polkit() {
  step "9. Polkit-Regel, RTL-SDR udev-Rechte & Smarte Startmenü-Starter (aio-launch)"

  # 1) RTL-SDR USB permissions (udev) for SDR++ & readsb
  if [[ "${WITH_SDR}" -eq 1 || "${WITH_ADSB}" -eq 1 ]]; then
    sudo tee "${RTL_UDEV_RULE_FILE}" >/dev/null <<'EOF'
# Hacker Gadgets AIO v2 — RTL-SDR USB device permissions (SDR++ & readsb)
SUBSYSTEM=="usb", ATTRS{idVendor}=="0bda", ATTRS{idProduct}=="2838", GROUP="plugdev", MODE="0666"
SUBSYSTEM=="usb", ATTRS{idVendor}=="0bda", ATTRS{idProduct}=="2832", GROUP="plugdev", MODE="0666"
EOF
    sudo udevadm control --reload-rules
    sudo udevadm trigger
    ok "RTL-SDR USB-udev-Regel aktiv (${RTL_UDEV_RULE_FILE})."
  fi

  # 1b) CM5 RP1 gpiochip auto-fix for Meshtastic (/etc/meshtasticd/config.yaml)
  if [[ "${WITH_LORA}" -eq 1 ]]; then
    configure_meshtastic_cm5_gpiochip
  fi

  # 2) Scoped Polkit rule: allow group 'gpio' to manage ONLY AIO services
  sudo install -d -m 0755 /etc/polkit-1/rules.d
  sudo tee "${POLKIT_RULE_FILE}" >/dev/null <<'EOF'
// ClockworkPi uConsole CM5 + AIO v2 — scoped systemd control for group "gpio"
// Allows start/stop/restart/reset-failed ONLY for readsb, meshtasticd, and gpsd (no general root).
polkit.addRule(function(action, subject) {
    if (action.id == "org.freedesktop.systemd1.manage-units" &&
        subject.isInGroup("gpio")) {
        var unit = action.lookup("unit");
        var verb = action.lookup("verb");
        var allowedUnits = [
            "readsb.service",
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
  ok "Polkit-Regel aktiv (${POLKIT_RULE_FILE} — nur readsb/meshtasticd/gpsd für Gruppe gpio)."

  # 3) Smart zero-autostart wrapper: /usr/local/bin/aio-launch
  sudo tee "${AIO_LAUNCH_BIN}" >/dev/null <<'EOF'
#!/usr/bin/env bash
# uConsole CM5 + AIO v2 — Zero-Autostart Smart App Launcher
# Switches GPIO power rails & scoped systemd services automatically in the right order.
set -euo pipefail

LORA_TITLE="LoRa HF-Schutz — Antennen-Check"
LORA_BODY="Ist die passende LoRa-Antenne (z. B. 868 MHz) fest an der LoRa-SMA-Buchse montiert?\n\nNiemals ohne Antenne senden — der SX1262-Transceiver kann sonst dauerhaft beschädigt werden!"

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
    svc_ctl stop readsb.service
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
    if [[ -x "${HOME}/.local/bin/pygpsclient" ]]; then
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
    echo "[OK] GPS + USB rails ON and gpsd running on localhost:2947 (ready for Kismet)."
    ;;
  adsb)
    rail_set SDR on
    sleep 2
    svc_ctl restart readsb.service
    if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]] && command -v xdg-open >/dev/null 2>&1; then
      xdg-open "http://localhost/tar1090" >/dev/null 2>&1 &
    else
      echo "[OK] readsb started -> open http://localhost/tar1090"
    fi
    ;;
  adsb-stop)
    svc_ctl stop readsb.service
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
    svc_ctl stop readsb.service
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
  sdrpp      Stop readsb, power SDR ON, launch SDR++, power SDR OFF on exit
  gps        Stop gpsd, power GPS ON, launch PyGPSClient, power GPS OFF on exit
  wardrive   Power USB + GPS ON and start gpsd (localhost:2947) for Kismet
  adsb       Power SDR ON, start readsb & open http://localhost/tar1090
  adsb-stop  Stop readsb & power SDR OFF (frees RTL-SDR for SDR++)
  lora       Antenna safety popup -> power LoRa ON, start meshtasticd & meshtastic-ui, power OFF on exit
  lora-web   Antenna safety popup -> power LoRa ON, start meshtasticd & open https://localhost
  off        Stop readsb/meshtasticd/gpsd & power SDR/GPS/LORA OFF (keeps USB ON)
USAGE
    ;;
esac
EOF
  sudo chmod 0755 "${AIO_LAUNCH_BIN}"
  ok "Starter-Skript installiert: /usr/local/bin/aio-launch"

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
Comment=RTL-SDR Receiver (auto-switches SDR rail & stops readsb)
Exec=/usr/local/bin/aio-launch sdrpp
Icon=sdrpp
Terminal=false
Categories=AudioVideo;Network;HamRadio;Utility;
EOF
  fi

  if [[ "${WITH_GPS}" -eq 1 ]]; then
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

  if [[ "${WITH_ADSB}" -eq 1 ]]; then
    cat > "${app_dir}/uconsole-tar1090-start.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=tar1090 ADS-B (Start)
Comment=Enable SDR rail, start readsb & open live aircraft map
Exec=/usr/local/bin/aio-launch adsb
Icon=network-wireless
Terminal=false
Categories=Network;Science;Utility;
EOF
    cat > "${app_dir}/uconsole-tar1090-stop.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=tar1090 ADS-B (Stop)
Comment=Stop readsb & power off SDR rail (frees RTL-SDR for SDR++)
Exec=/usr/local/bin/aio-launch adsb-stop
Icon=process-stop
Terminal=false
Categories=Network;Science;Utility;
EOF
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
Comment=Stop readsb/meshtasticd/gpsd & switch SDR, GPS and LoRa power rails OFF
Exec=/usr/local/bin/aio-launch off
Icon=system-shutdown
Terminal=false
Categories=System;Utility;
EOF

  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "${app_dir}" 2>/dev/null || true
  fi
  ok "LXQt-Startmenü-Wrapper in ~/.local/share/applications/ aktualisiert."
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
  echo "  aio-launch sdrpp|gps|adsb|lora|lora-web|off  # Smart-Starter (Rail + Dienst + App automatisch)"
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

  if [[ "${LAUNCHERS_ONLY}" -eq 1 ]]; then
    detect_installed_apps_for_launchers
    if [[ "${DRY_RUN}" -eq 1 ]]; then
      step "5. THEORETISCHER TESTLAUF (Dry-Run — es wird NICHTS installiert!)"
      info "Geplante weitere Aktionen bei echtem Lauf (ohne --dry-run):"
      [[ "${WITH_SDR}" -eq 1 || "${WITH_ADSB}" -eq 1 ]] && echo "  • RTL-SDR USB-Rechte: udev-Regel (${RTL_UDEV_RULE_FILE}) für SDR++ & readsb anlegen"
      [[ "${WITH_LORA}" -eq 1 ]] && echo "  • LoRa CM5-Fix: RP1 gpiochip-Nummer in /etc/meshtasticd/config.yaml automatisch ergänzen (falls vorhanden)"
      echo "  • Startmenü-Integration: Polkit-Regel (${POLKIT_RULE_FILE}), /usr/local/bin/aio-launch & LXQt .desktop-Starter einrichten"
      echo ""
      ok "Dry-Run abgeschlossen. Es wurden KEINE Dateien verändert."
      info "Für die echte Installation einfach denselben Befehl OHNE '--dry-run' starten."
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

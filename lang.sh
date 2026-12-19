#!/bin/bash
# lang.sh - language selection shared by all partitioning scripts (sourced, not executed).
#
# Order (first match wins):
#   1. PARTITIONING_LANG environment variable (de|en) - also set by the wizard's language button
#   2. PARTITIONING_LANG in settings.conf next to the scripts
#   3. system locale (LC_ALL, LC_MESSAGES, LANG) starting with "de"
#   4. GeoIP: country of the public IP address (DE, AT, CH, LI -> German), if GEOIP is not 0
#   5. keyboard layout "de" (/etc/default/keyboard)
#   6. English

_lang_dir="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"

# read KEY=value from settings.conf (no sourcing, so the file cannot run code)
_lang_setting() {
  [[ -r "$_lang_dir/settings.conf" ]] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"\{0,1\}\([A-Za-z0-9_.:/-]*\)\"\{0,1\}.*/\1/p" \
    "$_lang_dir/settings.conf" | tail -n1
}

# country code of the public IP address, cached for this boot in /tmp
_lang_geoip_country() {
  local cache=/tmp/partitioning-geoip-country url xml=""
  if [[ -r "$cache" ]]; then cat "$cache"; return; fi
  url="$(_lang_setting GEOIP_URL)"
  url="${url:-https://geoip.ubuntu.com/lookup}"
  if command -v curl >/dev/null; then
    xml="$(curl -fsS --max-time 4 "$url" 2>/dev/null)" || true
  elif command -v wget >/dev/null; then
    xml="$(wget -qO- --timeout=4 --tries=1 "$url" 2>/dev/null)" || true
  fi
  sed -n 's:.*<CountryCode>\([A-Z][A-Z]\)</CountryCode>.*:\1:p' <<< "$xml" | head -n1 | tee "$cache" 2>/dev/null
}

[[ -z "${PARTITIONING_LANG:-}" ]] && PARTITIONING_LANG="$(_lang_setting PARTITIONING_LANG)"
if [[ -z "${PARTITIONING_LANG:-}" ]]; then
  case "${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}" in de*) PARTITIONING_LANG=de ;; esac
fi
if [[ -z "${PARTITIONING_LANG:-}" && "${GEOIP:-$(_lang_setting GEOIP)}" != 0 ]]; then
  case "$(_lang_geoip_country)" in DE|AT|CH|LI) PARTITIONING_LANG=de ;; esac
fi
if [[ -z "${PARTITIONING_LANG:-}" ]] && grep -qE '^XKBLAYOUT="?de' /etc/default/keyboard 2>/dev/null; then
  PARTITIONING_LANG=de
fi
[[ "${PARTITIONING_LANG:-}" == de ]] || PARTITIONING_LANG=en
export PARTITIONING_LANG
unset -f _lang_setting _lang_geoip_country
unset _lang_dir

# t "english text" "deutscher Text"  - prints the text in the current language
t() {
  if [[ "$PARTITIONING_LANG" == de ]]; then printf '%s' "$2"; else printf '%s' "$1"; fi
}

# start_log: copies all further output (including the >>> command lines) to
# /tmp/partitioning.log; linux-live-target.sh and linux-live-2.sh put it into the new
# system as /var/log/partitioning.log. Nested calls (target -> linux-live-2.sh) log once.
PARTITIONING_LOG=/tmp/partitioning.log
# version of the scripts, written by build-live-injection.sh (missing in a git checkout)
PARTITIONING_VERSION="$(head -n1 "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/VERSION" 2>/dev/null || true)"
PARTITIONING_VERSION="${PARTITIONING_VERSION:-dev}"
start_log() {
  [[ -n "${_PARTITIONING_LOGGING:-}" ]] && return 0
  export _PARTITIONING_LOGGING=1
  touch "$PARTITIONING_LOG" 2>/dev/null || return 0
  [[ $EUID -eq 0 ]] && chmod 666 "$PARTITIONING_LOG"   # the wizard (user) appends too
  exec > >(tee -a "$PARTITIONING_LOG") 2>&1
  echo "===== $(date '+%F %T') $0 $*  [version $PARTITIONING_VERSION]"
}

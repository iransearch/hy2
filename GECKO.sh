#!/bin/bash

source <(curl -sSL https://raw.githubusercontent.com/TheyCallMeSecond/config-examples/main/Sing-Box_Config_Installer/Source.sh)

# -----------------------------------------------------------------------------
# TUI-only overrides
#   - Install the latest sing-box-extended release instead of the upstream core.
#   - Let Reality and XHTTP use either the latest Xray-core or sing-box-extended.
#   - Manage simultaneous TCP/gRPC Reality configs with optional XTLS Vision.
#   - Generate matched X25519 or ML-KEM-768 VLESS Encryption pairs for Reality.
#   - Add a complete VLESS + XHTTP + TLS manager.
#   - Switch VLESS WebSocket TLS between sing-box-extended and Xray-core.
#   - Manage VMess AEAD over plain TCP with either core and v2 share links.
# The Legacy menu and every custom menu below remain unchanged.
# -----------------------------------------------------------------------------
TUI_EXTENDED_REPO="shtorm-7/sing-box-extended"
TUI_XRAY_REPO="XTLS/Xray-core"
TUI_MENU_URL="https://raw.githubusercontent.com/TheyCallMeSecond/config-examples/main/Sing-Box_Config_Installer/TUI-Menu.sh"
REALITY_DIR="/etc/reality"
REALITY_INSTANCES_DIR="$REALITY_DIR/instances"
REALITY_SERVICE="RS"
REALITY_CORE_FILE="$REALITY_DIR/core"
XHTTP_DIR="/etc/xhttp"
XHTTP_CORE_FILE="/etc/xhttp/core"
XHTTP_SERVICE="XH"
XHTTP_LEGACY_DIR="$XHTTP_DIR"
XHTTP_INSTANCES_DIR="/etc/xhttp-instances"
ANYTLS_DIR="/etc/anytls"
ANYTLS_INSTANCES_DIR="$ANYTLS_DIR/instances"
ANYTLS_BINARY="/usr/bin/AT"
VMESS_TCP_DIR="/etc/vmess-tcp"
VMESS_TCP_CORE_NAME="VMESS-TCP"
VMESS_TCP_BINARY="/usr/bin/$VMESS_TCP_CORE_NAME"
VMESS_TCP_SERVICE="vmess-tcp.service"
VMESS_TCP_UNIT_FILE="/etc/systemd/system/$VMESS_TCP_SERVICE"
GECKO_LOG_CLEANUP_JOB="/etc/cron.daily/cleanup-var-log"
GECKO_WS_DIR="/etc/ws"
GECKO_WS_BINARY="/usr/bin/WS"
GECKO_WS_UNIT_FILE="/etc/systemd/system/WS.service"
GECKO_WS_LOCK_FILE="/run/gecko-ws.lock"
GECKO_WS_RENEW_HOOK="/etc/letsencrypt/renewal-hooks/deploy/gecko-ws"
GECKO_WS_LE_LIVE_DIR="/etc/letsencrypt/live"

# Hysteria's native core uses HYSTERIA_LOG_LEVEL, while the Hysteria inbound
# installed from the upstream TUI runs on sing-box and uses config.json.
# Keep both paths quiet and rate-limit their systemd journal output.
gecko_patch_hysteria_singbox_log_error() {
  local config_file="/etc/hysteria2/server.json" candidate backup was_active="false"
  [[ -s "$config_file" ]] || return 0
  command -v jq >/dev/null 2>&1 || return 1
  jq -e 'type == "object"' "$config_file" >/dev/null 2>&1 || return 0

  candidate="$(mktemp /tmp/gecko-hysteria-log.XXXXXX)" || return 1
  if ! jq '.log = ((.log // {}) + {disabled: false, level: "error", timestamp: true})' \
    "$config_file" >"$candidate"; then
    rm -f "$candidate"
    return 1
  fi
  if cmp -s "$candidate" "$config_file"; then
    rm -f "$candidate"
    return 0
  fi
  if [[ -x /usr/bin/SH ]] &&
    ! /usr/bin/SH check -c "$candidate" >/dev/null 2>&1; then
    rm -f "$candidate"
    return 1
  fi

  backup="$(mktemp /tmp/gecko-hysteria-log-backup.XXXXXX)" || {
    rm -f "$candidate"
    return 1
  }
  cp -a "$config_file" "$backup" || {
    rm -f "$candidate" "$backup"
    return 1
  }
  systemctl is-active --quiet SH.service && was_active="true"
  if ! install -m 0600 "$candidate" "$config_file"; then
    rm -f "$candidate" "$backup"
    return 1
  fi
  if [[ "$was_active" == "true" ]] && ! systemctl restart SH.service; then
    cp -a "$backup" "$config_file"
    systemctl restart SH.service >/dev/null 2>&1 || true
    rm -f "$candidate" "$backup"
    return 1
  fi
  rm -f "$candidate" "$backup"
}

GECKO_HYSTERIA_CHANGED_UNITS=()

gecko_install_hysteria_logging_dropin() {
  local unit="$1" native_core="$2" unit_file dropin_dir dropin_file candidate
  unit_file="/etc/systemd/system/$unit"
  [[ -f "$unit_file" ]] || return 0
  dropin_dir="/etc/systemd/system/${unit}.d"
  dropin_file="$dropin_dir/10-gecko-logging.conf"
  candidate="$(mktemp /tmp/gecko-hysteria-unit.XXXXXX)" || return 1

  {
    echo '[Service]'
    [[ "$native_core" == "true" ]] && echo 'Environment=HYSTERIA_LOG_LEVEL=error'
    echo 'LogRateLimitIntervalSec=30s'
    echo 'LogRateLimitBurst=100'
  } >"$candidate"

  if [[ -f "$dropin_file" ]] && cmp -s "$candidate" "$dropin_file"; then
    rm -f "$candidate"
    return 0
  fi
  install -d -m 0755 "$dropin_dir" || { rm -f "$candidate"; return 1; }
  install -m 0644 "$candidate" "$dropin_file" || { rm -f "$candidate"; return 1; }
  rm -f "$candidate"
  GECKO_HYSTERIA_CHANGED_UNITS+=("$unit")
}

gecko_configure_hysteria_service_logging() {
  local unit active_unit
  GECKO_HYSTERIA_CHANGED_UNITS=()
  gecko_install_hysteria_logging_dropin "SH.service" "false" || return 1
  gecko_install_hysteria_logging_dropin "hysteria2-gecko.service" "true" || return 1
  gecko_install_hysteria_logging_dropin "hysteria2-gtunnel@.service" "true" || return 1
  ((${#GECKO_HYSTERIA_CHANGED_UNITS[@]} > 0)) || return 0

  systemctl daemon-reload || return 1
  for unit in "${GECKO_HYSTERIA_CHANGED_UNITS[@]}"; do
    if [[ "$unit" == "hysteria2-gtunnel@.service" ]]; then
      while read -r active_unit; do
        [[ -n "$active_unit" ]] && systemctl try-restart "$active_unit" >/dev/null 2>&1 || true
      done < <(
        systemctl list-units --type=service --state=active --no-legend --plain \
          'hysteria2-gtunnel@*.service' 2>/dev/null | awk '{print $1}'
      )
    else
      systemctl try-restart "$unit" >/dev/null 2>&1 || true
    fi
  done
}

install_gecko_log_cleanup_job() {
  local candidate changed="false"
  candidate="$(mktemp /tmp/gecko-log-cleanup.XXXXXX)" || return 1
  cat >"$candidate" <<'EOF_GECKO_LOG_CLEANUP'
#!/bin/bash

# Empty syslog only if it grows beyond 500 MiB.
if [[ -f /var/log/syslog ]]; then
  size="$(stat -c%s /var/log/syslog 2>/dev/null || echo 0)"
  if [[ "$size" =~ ^[0-9]+$ ]] && ((size > 524288000)); then
    truncate -s 0 /var/log/syslog
  fi
fi

# Keep the persistent systemd journal within both limits.
if command -v journalctl >/dev/null 2>&1; then
  journalctl --rotate >/dev/null 2>&1 || true
  journalctl --vacuum-size=300M >/dev/null 2>&1 || true
  journalctl --vacuum-time=1d >/dev/null 2>&1 || true
fi

# Remove rotated archives without crossing into another mounted filesystem.
find /var/log -xdev -type f \( \
  -name '*.gz' -o \
  -name '*.1' -o \
  -name '*.2' -o \
  -name '*.old' \
\) -delete
EOF_GECKO_LOG_CLEANUP

  if [[ ! -f "$GECKO_LOG_CLEANUP_JOB" ]] ||
    ! cmp -s "$candidate" "$GECKO_LOG_CLEANUP_JOB"; then
    changed="true"
    install -m 0755 "$candidate" "$GECKO_LOG_CLEANUP_JOB" || {
      rm -f "$candidate"
      return 1
    }
  fi
  rm -f "$candidate"
  [[ "$changed" == "true" ]] && "$GECKO_LOG_CLEANUP_JOB"
  return 0
}

gecko_apply_log_protection() {
  install_gecko_log_cleanup_job || return 1
  gecko_patch_hysteria_singbox_log_error || return 1
  gecko_configure_hysteria_service_logging || return 1
  xhttp_for_each_instance xhttp_disable_logging || return 1
}

# Preserve the upstream TUI functions loaded at the top of this script, then
# apply the GECKO logging policy after each Hysteria install or edit.
if declare -F install_hysteria >/dev/null 2>&1; then
  eval "$(declare -f install_hysteria | sed '1s/^install_hysteria[[:space:]]*()/gecko_upstream_install_hysteria()/')"
  install_hysteria() {
    local status
    gecko_upstream_install_hysteria "$@"
    status=$?
    ((status == 0)) || return "$status"
    if ! gecko_patch_hysteria_singbox_log_error ||
      ! gecko_configure_hysteria_service_logging; then
      tui_error "Hysteria was installed, but its error-only logging policy could not be applied."
      return 1
    fi
  }
fi

if declare -F modify_hysteria_config >/dev/null 2>&1; then
  eval "$(declare -f modify_hysteria_config | sed '1s/^modify_hysteria_config[[:space:]]*()/gecko_upstream_modify_hysteria_config()/')"
  modify_hysteria_config() {
    local status
    gecko_upstream_modify_hysteria_config "$@"
    status=$?
    ((status == 0)) || return "$status"
    if ! gecko_patch_hysteria_singbox_log_error ||
      ! gecko_configure_hysteria_service_logging; then
      tui_error "Hysteria was updated, but its error-only logging policy could not be applied."
      return 1
    fi
  }
fi

tui_error() {
  local message="$1"
  if command -v whiptail >/dev/null 2>&1; then
    whiptail --title "TUI Error" --msgbox "$message" 12 72
  else
    echo "ERROR: $message" >&2
  fi
}

# This function intentionally has the same name as Source.sh's installer.
# TUI-Menu.sh will therefore use sing-box-extended for every TUI protocol.
install_core() {
  local Protocol="${1:-}"
  local machine arch releases_api release_data latest_tag version
  local archive_name download_url asset_digest expected_sha actual_sha
  local tmp_dir binary_path cronet_path downloaded_version
  local installed_line installed_version newest_version

  if [[ -z "$Protocol" || ! "$Protocol" =~ ^[A-Za-z0-9._-]+$ ]]; then
    tui_error "Invalid protocol name for sing-box installation."
    return 1
  fi

  machine="$(uname -m)"
  case "$machine" in
    x86_64 | amd64) arch="amd64" ;;
    aarch64 | arm64) arch="arm64" ;;
    i386 | i486 | i586 | i686) arch="386" ;;
    armv7l | armv7) arch="armv7" ;;
    armv6l | armv6) arch="armv6" ;;
    mips64el) arch="mips64le" ;;
    mipsel) arch="mipsle" ;;
    riscv64 | s390x) arch="$machine" ;;
    *)
      tui_error "Unsupported CPU architecture: $machine"
      return 1
      ;;
  esac

  command -v jq >/dev/null 2>&1 || {
    tui_error "jq is required to select the latest sing-box-extended release."
    return 1
  }

  # /releases/latest may remain stale after a new release. Select the newest
  # stable release that actually contains the required Linux architecture.
  releases_api="https://api.github.com/repos/${TUI_EXTENDED_REPO}/releases?per_page=20"
  echo "Checking GitHub for the newest ${TUI_EXTENDED_REPO} linux-${arch} release..."
  if ! release_data="$(
    curl -fsSL --retry 3 --connect-timeout 15 \
      -H 'Accept: application/vnd.github+json' \
      -H 'X-GitHub-Api-Version: 2022-11-28' \
      -H 'Cache-Control: no-cache' \
      -H 'User-Agent: GECKO-sing-box-installer' \
      "$releases_api" |
      jq -r --arg arch "$arch" '
        [
          .[]
          | select(.draft == false and .prerelease == false)
          | . as $release
          | ($release.tag_name | sub("^v"; "")) as $version
          | ("sing-box-" + $version + "-linux-" + $arch + ".tar.gz") as $asset_name
          | $release.assets[]?
          | select(.name == $asset_name)
          | {
              published_at: $release.published_at,
              tag: $release.tag_name,
              name: .name,
              url: .browser_download_url,
              digest: (.digest // "")
            }
        ]
        | sort_by(.published_at)
        | reverse
        | first
        | select(. != null)
        | [.tag, .name, .url, .digest]
        | @tsv
      '
  )"; then
    tui_error "Could not query or parse the GitHub Releases API."
    return 1
  fi

  if [[ -z "$release_data" ]]; then
    tui_error "No stable sing-box-extended release contains the linux-${arch} archive."
    return 1
  fi
  IFS=$'\t' read -r latest_tag archive_name download_url asset_digest <<<"$release_data"
  if [[ ! "$latest_tag" =~ ^v[0-9] ]] ||
    [[ "$archive_name" != "sing-box-${latest_tag#v}-linux-${arch}.tar.gz" ]] ||
    [[ "$download_url" != "https://github.com/${TUI_EXTENDED_REPO}/releases/download/${latest_tag}/${archive_name}" ]]; then
    tui_error "GitHub returned invalid release metadata for linux-${arch}."
    return 1
  fi

  version="${latest_tag#v}"

  # Avoid downloading the same core every time a config is created. Also do
  # not downgrade a manually installed version that is newer than GitHub's
  # newest compatible stable release.
  installed_version=""
  if [[ -x "/usr/bin/$Protocol" ]]; then
    installed_line="$("/usr/bin/$Protocol" version 2>/dev/null | head -n 1)"
    if [[ "$installed_line" =~ ^sing-box[[:space:]]+version[[:space:]]+(.+)$ ]]; then
      installed_version="${BASH_REMATCH[1]}"
    fi
  fi

  if [[ -n "$installed_version" ]]; then
    if [[ "$installed_version" == "$version" ]]; then
      echo "sing-box-extended $installed_version is already the latest compatible release; download skipped."
      return 0
    fi

    newest_version="$(printf '%s\n%s\n' "$installed_version" "$version" | sort -V | tail -n 1)"
    if [[ "$newest_version" == "$installed_version" ]]; then
      echo "Installed sing-box-extended $installed_version is newer than GitHub release $version; downgrade skipped."
      return 0
    fi

    echo "Updating sing-box-extended: $installed_version -> $version"
  else
    echo "No valid sing-box-extended binary found at /usr/bin/$Protocol; installation required."
  fi

  tmp_dir="$(mktemp -d /tmp/sing-box-extended.XXXXXX)" || {
    tui_error "Could not create a temporary download directory."
    return 1
  }

  echo "Downloading sing-box-extended ${version} for linux-${arch}..."
  if ! curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 \
    -o "$tmp_dir/$archive_name" "$download_url"; then
    rm -rf "$tmp_dir"
    tui_error "Download failed:\n$download_url"
    return 1
  fi

  if [[ "$asset_digest" =~ ^sha256:([0-9A-Fa-f]{64})$ ]]; then
    expected_sha="${BASH_REMATCH[1],,}"
    actual_sha="$(sha256sum "$tmp_dir/$archive_name" | awk '{print $1}')"
    if [[ "$actual_sha" != "$expected_sha" ]]; then
      rm -rf "$tmp_dir"
      tui_error "SHA-256 verification failed for $archive_name."
      return 1
    fi
    echo "SHA-256 verified: $actual_sha"
  else
    echo "Warning: GitHub did not provide a SHA-256 digest for $archive_name."
  fi

  if ! tar --no-same-owner -xzf "$tmp_dir/$archive_name" -C "$tmp_dir"; then
    rm -rf "$tmp_dir"
    tui_error "The downloaded sing-box-extended archive is invalid."
    return 1
  fi

  binary_path="$(find "$tmp_dir" -type f -name sing-box -print -quit)"
  if [[ -z "$binary_path" || ! -f "$binary_path" ]]; then
    rm -rf "$tmp_dir"
    tui_error "The sing-box binary was not found in the release archive."
    return 1
  fi

  downloaded_version="$("$binary_path" version 2>/dev/null | head -n 1)"
  if [[ "$downloaded_version" != *"$version"* ]]; then
    rm -rf "$tmp_dir"
    tui_error "The downloaded binary version does not match $latest_tag."
    return 1
  fi

  if ! install -m 0755 "$binary_path" "/usr/bin/$Protocol"; then
    rm -rf "$tmp_dir"
    tui_error "Could not install sing-box-extended to /usr/bin/$Protocol."
    return 1
  fi

  # The extended pure-Go Linux package may include libcronet for Naive support.
  cronet_path="$(find "$tmp_dir" -type f -name libcronet.so -print -quit)"
  if [[ -n "$cronet_path" && -f "$cronet_path" ]]; then
    install -m 0644 "$cronet_path" /usr/lib/libcronet.so
    command -v ldconfig >/dev/null 2>&1 && ldconfig >/dev/null 2>&1 || true
  fi

  installed_line="$("/usr/bin/$Protocol" version 2>/dev/null | head -n 1)"
  rm -rf "$tmp_dir"

  if [[ "$installed_line" != *"$version"* ]]; then
    tui_error "sing-box-extended was copied, but the installed binary did not run correctly."
    return 1
  fi

  echo "Installed: $installed_line"
}

install_xray_core() {
  local Protocol="${1:-}" machine arch latest_release_url latest_tag version
  local destination="${2:-/usr/bin/$Protocol}"
  local archive_name download_url digest_url digest_data expected_sha actual_sha
  local tmp_dir binary_path downloaded_line installed_line installed_version newest_version

  if [[ -z "$Protocol" || ! "$Protocol" =~ ^[A-Za-z0-9._-]+$ ]]; then
    tui_error "Invalid protocol name for Xray installation."
    return 1
  fi

  machine="$(uname -m)"
  case "$machine" in
    x86_64 | amd64) arch="64" ;;
    aarch64 | arm64) arch="arm64-v8a" ;;
    i386 | i486 | i586 | i686) arch="32" ;;
    armv7l | armv7) arch="arm32-v7a" ;;
    armv6l | armv6) arch="arm32-v6" ;;
    mips64el) arch="mips64le" ;;
    mipsel) arch="mips32le" ;;
    s390x) arch="s390x" ;;
    *)
      tui_error "Unsupported CPU architecture for Xray: $machine"
      return 1
      ;;
  esac

  command -v python3 >/dev/null 2>&1 || {
    tui_error "python3 is required to extract the Xray release archive."
    return 1
  }

  archive_name="Xray-linux-${arch}.zip"
  echo "Checking GitHub for the newest ${TUI_XRAY_REPO} ${archive_name} release..."
  if ! latest_release_url="$(
    curl -fsSIL --retry 3 --connect-timeout 15 \
      -o /dev/null -w '%{url_effective}' \
      "https://github.com/${TUI_XRAY_REPO}/releases/latest"
  )"; then
    tui_error "Could not resolve the latest stable Xray release."
    return 1
  fi
  latest_tag="${latest_release_url##*/}"
  if [[ "$latest_release_url" != "https://github.com/${TUI_XRAY_REPO}/releases/tag/${latest_tag}" ]] ||
    [[ ! "$latest_tag" =~ ^v[0-9]+([.][0-9]+)+$ ]]; then
    tui_error "GitHub returned an invalid latest Xray release URL."
    return 1
  fi
  version="${latest_tag#v}"
  download_url="https://github.com/${TUI_XRAY_REPO}/releases/download/${latest_tag}/${archive_name}"
  digest_url="${download_url}.dgst"

  installed_version=""
  if [[ -x "$destination" ]]; then
    installed_line="$("$destination" version 2>/dev/null | head -n 1)"
    if [[ "$installed_line" =~ ^Xray[[:space:]]+([^[:space:]]+) ]]; then
      installed_version="${BASH_REMATCH[1]}"
    fi
  fi

  if [[ -n "$installed_version" ]]; then
    if [[ "$installed_version" == "$version" ]]; then
      echo "Xray $installed_version is already the latest stable release; download skipped."
      return 0
    fi
    newest_version="$(printf '%s\n%s\n' "$installed_version" "$version" | sort -V | tail -n 1)"
    if [[ "$newest_version" == "$installed_version" ]]; then
      echo "Installed Xray $installed_version is newer than GitHub release $version; downgrade skipped."
      return 0
    fi
    echo "Updating Xray: $installed_version -> $version"
  else
    echo "No valid Xray binary found at $destination; installation required."
  fi

  tmp_dir="$(mktemp -d /tmp/xray-core.XXXXXX)" || {
    tui_error "Could not create a temporary Xray download directory."
    return 1
  }
  echo "Downloading Xray ${version} for linux-${arch}..."
  if ! curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 \
    -o "$tmp_dir/$archive_name" "$download_url"; then
    rm -rf "$tmp_dir"
    tui_error "Xray download failed:\n$download_url"
    return 1
  fi

  if ! digest_data="$(curl -fsSL --retry 3 --connect-timeout 15 "$digest_url")"; then
    rm -rf "$tmp_dir"
    tui_error "Could not download the official Xray digest file."
    return 1
  fi
  expected_sha="$(printf '%s\n' "$digest_data" | sed -nE 's/^SHA2-256=[[:space:]]*([0-9A-Fa-f]{64})[[:space:]]*$/\1/p' | head -n 1)"
  actual_sha="$(sha256sum "$tmp_dir/$archive_name" | awk '{print $1}')"
  if [[ -z "$expected_sha" || "${actual_sha,,}" != "${expected_sha,,}" ]]; then
    rm -rf "$tmp_dir"
    tui_error "SHA-256 verification failed for $archive_name."
    return 1
  fi
  echo "SHA-256 verified: $actual_sha"

  if ! python3 -m zipfile -e "$tmp_dir/$archive_name" "$tmp_dir/extracted"; then
    rm -rf "$tmp_dir"
    tui_error "The downloaded Xray archive is invalid."
    return 1
  fi
  binary_path="$(find "$tmp_dir/extracted" -type f -name xray -print -quit)"
  if [[ -z "$binary_path" || ! -f "$binary_path" ]]; then
    rm -rf "$tmp_dir"
    tui_error "The Xray binary was not found in the release archive."
    return 1
  fi
  chmod 0755 "$binary_path"
  downloaded_line="$("$binary_path" version 2>/dev/null | head -n 1)"
  if [[ "$downloaded_line" != "Xray $version "* && "$downloaded_line" != "Xray $version" ]]; then
    rm -rf "$tmp_dir"
    tui_error "The downloaded Xray binary version does not match $latest_tag."
    return 1
  fi
  if ! install -m 0755 "$binary_path" "$destination"; then
    rm -rf "$tmp_dir"
    tui_error "Could not install Xray to $destination."
    return 1
  fi
  installed_line="$("$destination" version 2>/dev/null | head -n 1)"
  rm -rf "$tmp_dir"
  if [[ "$installed_line" != "Xray $version "* && "$installed_line" != "Xray $version" ]]; then
    tui_error "Xray was copied, but the installed binary did not run correctly."
    return 1
  fi
  echo "Installed: $installed_line"
}

# -----------------------------------------------------------------------------
# Multi-instance VLESS + Reality manager
#
# Each instance is stored independently under /etc/reality/instances. A single
# validated configuration for the selected core is generated from those records,
# so TCP and gRPC Reality listeners can run together without competing for
# /etc/reality or the RS systemd unit.
# -----------------------------------------------------------------------------
reality_urlencode() {
  jq -rn --arg value "$1" '$value | @uri'
}

reality_valid_identifier() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$ ]]
}

reality_valid_user_name() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$ ]]
}

reality_valid_hostname() {
  local value="$1" label
  local -a labels

  [[ -n "$value" && ${#value} -le 253 ]] || return 1
  [[ "$value" == *.* && "$value" != .* && "$value" != *. && "$value" != *..* ]] || return 1
  [[ ! "$value" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS='.' read -r -a labels <<<"$value"
  for label in "${labels[@]}"; do
    [[ ${#label} -le 63 ]] || return 1
    [[ "$label" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] || return 1
  done
}

reality_normalize_address() {
  local value="$1" octet
  local -a octets
  value="${value#[}"
  value="${value%]}"
  [[ -n "$value" ]] || return 1

  if [[ "$value" == *:* ]]; then
    [[ "$value" =~ ^[0-9A-Fa-f:]+$ && "$value" == *:*:* ]] || return 1
  elif [[ "$value" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
    IFS='.' read -r -a octets <<<"$value"
    for octet in "${octets[@]}"; do
      ((10#$octet <= 255)) || return 1
    done
  else
    reality_valid_hostname "$value" || return 1
  fi
  printf '%s' "$value"
}

reality_have_instances() {
  local instances_dir="${1:-$REALITY_INSTANCES_DIR}"
  [[ -d "$instances_dir" ]] &&
    [[ -n "$(find "$instances_dir" -maxdepth 1 -type f -name '*.json' -print -quit 2>/dev/null)" ]]
}

reality_instance_path() {
  local id="$1" instances_dir="${2:-$REALITY_INSTANCES_DIR}"
  printf '%s/%s.json' "$instances_dir" "$id"
}

select_reality_transport() {
  local default_transport="${1:-tcp}" choice
  choice=$(whiptail --clear --title "Reality Transport" --default-item "$default_transport" \
    --menu "Select the transport for this Reality config:" 16 70 2 \
    "tcp" "VLESS + Reality over TCP" \
    "grpc" "VLESS + Reality over gRPC" \
    2>&1 >/dev/tty) || return 1
  printf '%s' "$choice"
}

select_reality_flow() {
  local default_flow="${1:-}" default_item="without_flow" choice
  [[ "$default_flow" == "xtls-rprx-vision" || "$default_flow" == "with_flow" ]] && default_item="with_flow"
  choice=$(whiptail --clear --title "Reality Flow" --default-item "$default_item" \
    --menu "Select Flow mode for this Reality TCP config:" 15 72 2 \
    "with_flow" "With Flow (xtls-rprx-vision)" \
    "without_flow" "Without Flow" \
    2>&1 >/dev/tty) || return 1
  if [[ "$choice" == "with_flow" ]]; then
    printf 'xtls-rprx-vision'
  else
    printf ''
  fi
}

select_reality_encryption_mode() {
  local default_mode="${1:-none}" choice
  case "$default_mode" in
    none | x25519 | mlkem768) ;;
    *) default_mode="none" ;;
  esac
  choice=$(whiptail --clear --title "VLESS Encryption" --default-item "$default_mode" \
    --menu "Select the extra VLESS Encryption layer (Reality remains enabled in every mode):" 18 84 3 \
    "none" "Disabled (standard VLESS + Reality; widest client compatibility)" \
    "x25519" "X25519 authentication (requires a compatible recent client)" \
    "mlkem768" "ML-KEM-768 post-quantum auth (requires a compatible recent client)" \
    2>&1 >/dev/tty) || return 1
  printf '%s' "$choice"
}

reality_encryption_mode_from_value() {
  local value="${1:-none}" key
  if [[ -z "$value" || "$value" == "none" ]]; then
    printf 'none'
    return 0
  fi
  key="${value##*.}"
  if ((${#key} > 100)); then
    printf 'mlkem768'
  else
    printf 'x25519'
  fi
}

reality_encryption_label() {
  case "${1:-none}" in
    x25519) printf 'X25519 auth' ;;
    mlkem768) printf 'ML-KEM-768 auth' ;;
    *) printf 'disabled' ;;
  esac
}

reality_detect_core() {
  local saved="" version_line=""
  if [[ -f "$REALITY_CORE_FILE" ]]; then
    saved="$(tr -d '[:space:]' <"$REALITY_CORE_FILE")"
    if [[ "$saved" == "xray" || "$saved" == "sing-box" ]]; then
      printf '%s' "$saved"
      return 0
    fi
  fi

  if [[ -x "/usr/bin/$REALITY_SERVICE" ]]; then
    version_line="$("/usr/bin/$REALITY_SERVICE" version 2>/dev/null | head -n 1)"
    case "$version_line" in
      Xray\ *) printf 'xray'; return 0 ;;
      sing-box\ version\ *) printf 'sing-box'; return 0 ;;
    esac
  fi
  return 1
}

reality_save_core() {
  local core="$1"
  [[ "$core" == "xray" || "$core" == "sing-box" ]] || return 1
  mkdir -p "$REALITY_DIR" || return 1
  printf '%s\n' "$core" >"$REALITY_CORE_FILE" || return 1
  chmod 0600 "$REALITY_CORE_FILE" 2>/dev/null || true
}

select_reality_core() {
  local default_core="${1:-sing-box}" default_item choice
  if [[ "$default_core" == "xray" ]]; then
    default_item="xray"
  else
    default_item="sing-box"
  fi
  choice=$(whiptail --clear --title "Reality Core" --default-item "$default_item" \
    --menu "Select the core for all Reality configs:" 16 76 2 \
    "xray" "Xray-core (XTLS/Xray-core)" \
    "sing-box" "sing-box-extended (current core)" \
    2>&1 >/dev/tty) || return 1
  printf '%s' "$choice"
}

reality_install_core() {
  local core="$1"
  case "$core" in
    xray) install_xray_core "$REALITY_SERVICE" ;;
    sing-box) install_core "$REALITY_SERVICE" ;;
    *) tui_error "Unknown Reality core: $core"; return 1 ;;
  esac
}

reality_ensure_core() {
  local core
  core="$(reality_detect_core 2>/dev/null)" || core=""
  if [[ -z "$core" ]]; then
    core="$(select_reality_core "sing-box")" || return 1
  fi
  reality_install_core "$core" || return 1
  reality_save_core "$core" || {
    tui_error "Could not save the selected Reality core."
    return 1
  }
}

# Generate the matched server/client strings defined by Xray's VLESS
# Encryption format. Xray-core provides the canonical generator. When Reality
# is using sing-box-extended, download a verified temporary Xray binary only
# for key generation and remove it immediately afterwards.
reality_run_vlessenc() {
  local preferred_binary="${1:-}"
  local core machine arch latest_release_url latest_tag archive_name download_url digest_url
  local digest_data expected_sha actual_sha tmp_dir binary_path output

  if [[ -n "$preferred_binary" ]]; then
    if ! output="$("$preferred_binary" vlessenc 2>/dev/null)"; then
      tui_error "The selected Xray core could not generate VLESS Encryption keys. Update the core and try again."
      return 1
    fi
    REALITY_VLESSENC_OUTPUT="$output"
    return 0
  fi

  core="$(reality_detect_core 2>/dev/null)" || core=""
  if [[ "$core" == "xray" ]] &&
    "/usr/bin/$REALITY_SERVICE" help vlessenc >/dev/null 2>&1; then
    if ! output="$("/usr/bin/$REALITY_SERVICE" vlessenc 2>&1)"; then
      tui_error "Xray could not generate the VLESS Encryption pair."
      return 1
    fi
    REALITY_VLESSENC_OUTPUT="$output"
    return 0
  fi

  machine="$(uname -m)"
  case "$machine" in
    x86_64 | amd64) arch="64" ;;
    aarch64 | arm64) arch="arm64-v8a" ;;
    i386 | i486 | i586 | i686) arch="32" ;;
    armv7l | armv7) arch="arm32-v7a" ;;
    armv6l | armv6) arch="arm32-v6" ;;
    mips64el) arch="mips64le" ;;
    mipsel) arch="mips32le" ;;
    s390x) arch="s390x" ;;
    *)
      tui_error "Unsupported CPU architecture for VLESS Encryption generation: $machine"
      return 1
      ;;
  esac

  command -v python3 >/dev/null 2>&1 || {
    tui_error "python3 is required to extract the temporary Xray key generator."
    return 1
  }

  echo "Downloading the verified Xray VLESS Encryption generator..."
  if ! latest_release_url="$(
    curl -fsSIL --retry 3 --connect-timeout 15 \
      -o /dev/null -w '%{url_effective}' \
      "https://github.com/${TUI_XRAY_REPO}/releases/latest"
  )"; then
    tui_error "Could not resolve the latest stable Xray release for VLESS Encryption generation."
    return 1
  fi
  latest_tag="${latest_release_url##*/}"
  if [[ "$latest_release_url" != "https://github.com/${TUI_XRAY_REPO}/releases/tag/${latest_tag}" ]] ||
    [[ ! "$latest_tag" =~ ^v[0-9]+([.][0-9]+)+$ ]]; then
    tui_error "GitHub returned an invalid latest Xray release URL."
    return 1
  fi

  archive_name="Xray-linux-${arch}.zip"
  download_url="https://github.com/${TUI_XRAY_REPO}/releases/download/${latest_tag}/${archive_name}"
  digest_url="${download_url}.dgst"
  tmp_dir="$(mktemp -d /tmp/reality-vlessenc.XXXXXX)" || {
    tui_error "Could not create a temporary VLESS Encryption directory."
    return 1
  }

  if ! curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 \
    -o "$tmp_dir/$archive_name" "$download_url"; then
    rm -rf "$tmp_dir"
    tui_error "Xray VLESS Encryption generator download failed."
    return 1
  fi
  if ! digest_data="$(curl -fsSL --retry 3 --connect-timeout 15 "$digest_url")"; then
    rm -rf "$tmp_dir"
    tui_error "Could not download the official Xray digest file."
    return 1
  fi
  expected_sha="$(printf '%s\n' "$digest_data" | sed -nE 's/^SHA2-256=[[:space:]]*([0-9A-Fa-f]{64})[[:space:]]*$/\1/p' | head -n 1)"
  actual_sha="$(sha256sum "$tmp_dir/$archive_name" | awk '{print $1}')"
  if [[ -z "$expected_sha" || "${actual_sha,,}" != "${expected_sha,,}" ]]; then
    rm -rf "$tmp_dir"
    tui_error "SHA-256 verification failed for the Xray VLESS Encryption generator."
    return 1
  fi
  if ! python3 -m zipfile -e "$tmp_dir/$archive_name" "$tmp_dir/extracted"; then
    rm -rf "$tmp_dir"
    tui_error "The downloaded Xray archive is invalid."
    return 1
  fi
  binary_path="$(find "$tmp_dir/extracted" -type f -name xray -print -quit)"
  if [[ -z "$binary_path" || ! -f "$binary_path" ]]; then
    rm -rf "$tmp_dir"
    tui_error "The Xray VLESS Encryption generator was not found in the release archive."
    return 1
  fi
  chmod 0755 "$binary_path"
  if ! "$binary_path" help vlessenc >/dev/null 2>&1 ||
    ! output="$("$binary_path" vlessenc 2>&1)"; then
    rm -rf "$tmp_dir"
    tui_error "The downloaded Xray version does not support VLESS Encryption generation."
    return 1
  fi
  rm -rf "$tmp_dir"
  REALITY_VLESSENC_OUTPUT="$output"
}

reality_generate_vless_encryption_pair() {
  local mode="$1" index output
  local -a decryptions=() encryptions=()

  case "$mode" in
    x25519) index=0 ;;
    mlkem768) index=1 ;;
    *)
      tui_error "Unknown VLESS Encryption authentication mode: $mode"
      return 1
      ;;
  esac

  REALITY_VLESSENC_OUTPUT=""
  reality_run_vlessenc "${2:-}" || return 1
  output="$REALITY_VLESSENC_OUTPUT"
  REALITY_VLESSENC_OUTPUT=""
  mapfile -t decryptions < <(
    printf '%s\n' "$output" |
      sed -nE 's/^[[:space:]]*"decryption":[[:space:]]*"([^"]+)"[[:space:]]*$/\1/p'
  )
  mapfile -t encryptions < <(
    printf '%s\n' "$output" |
      sed -nE 's/^[[:space:]]*"encryption":[[:space:]]*"([^"]+)"[[:space:]]*$/\1/p'
  )
  output=""

  if ((${#decryptions[@]} < 2 || ${#encryptions[@]} < 2)) ||
    [[ -z "${decryptions[$index]:-}" || -z "${encryptions[$index]:-}" ]] ||
    [[ "${decryptions[$index]}" != mlkem768x25519plus.* ]] ||
    [[ "${encryptions[$index]}" != mlkem768x25519plus.* ]]; then
    tui_error "The VLESS Encryption generator returned an invalid key pair."
    return 1
  fi
  REALITY_DECRYPTION="${decryptions[$index]}"
  REALITY_ENCRYPTION="${encryptions[$index]}"
}

reality_generate_keypair() {
  local output core
  core="$(reality_detect_core 2>/dev/null)" || core=""
  case "$core" in
    xray)
      if ! output="$("/usr/bin/$REALITY_SERVICE" x25519 2>&1)"; then
        tui_error "Could not generate the Reality key pair with Xray.\n$output"
        return 1
      fi
      REALITY_PRIVATE_KEY="$(printf '%s\n' "$output" | sed -nE 's/^(PrivateKey|Private[[:space:]]+[Kk]ey):[[:space:]]*//p' | head -n 1)"
      REALITY_PUBLIC_KEY="$(printf '%s\n' "$output" | sed -nE 's/^(PublicKey|Public[[:space:]]+[Kk]ey|Password([[:space:]]+\(PublicKey\))?):[[:space:]]*//p' | head -n 1)"
      ;;
    sing-box)
      if ! output="$("/usr/bin/$REALITY_SERVICE" generate reality-keypair 2>&1)"; then
        tui_error "Could not generate the Reality key pair with sing-box-extended.\n$output"
        return 1
      fi
      REALITY_PRIVATE_KEY="$(printf '%s\n' "$output" | sed -n 's/^PrivateKey:[[:space:]]*//p' | head -n 1)"
      REALITY_PUBLIC_KEY="$(printf '%s\n' "$output" | sed -n 's/^PublicKey:[[:space:]]*//p' | head -n 1)"
      ;;
    *)
      tui_error "Reality core is not selected."
      return 1
      ;;
  esac
  if [[ -z "$REALITY_PRIVATE_KEY" || -z "$REALITY_PUBLIC_KEY" ]]; then
    tui_error "The selected core returned an invalid Reality key pair."
    return 1
  fi
}

# Import an existing single Reality installation the first time the manager is
# opened.  The server private key and users are preserved.  The public key is
# recovered from the old generated link when available.
reality_migrate_legacy_installation() {
  local legacy_config="$REALITY_DIR/config.json" transport port sni flow
  local private_key public_key short_id service_name id users_json link_file
  local decryption encryption vless_encryption_mode link_encryption

  mkdir -p "$REALITY_INSTANCES_DIR"
  reality_have_instances && return 0
  [[ -f "$legacy_config" ]] || return 0
  jq -e '.inbounds[0].type == "vless"' "$legacy_config" >/dev/null 2>&1 || return 0

  transport="$(jq -r 'if .inbounds[0].transport.type? == "grpc" then "grpc" else "tcp" end' "$legacy_config")"
  port="$(jq -r '.inbounds[0].listen_port // empty' "$legacy_config")"
  sni="$(jq -r '.inbounds[0].tls.server_name // .inbounds[0].tls.reality.handshake.server // empty' "$legacy_config")"
  flow="$(jq -r '.inbounds[0].users[0].flow // ""' "$legacy_config")"
  private_key="$(jq -r '.inbounds[0].tls.reality.private_key // empty' "$legacy_config")"
  short_id="$(jq -r '.inbounds[0].tls.reality.short_id[0] // empty' "$legacy_config")"
  service_name="$(jq -r '.inbounds[0].transport.service_name // ""' "$legacy_config")"
  decryption="$(jq -r '.inbounds[0].decryption // "none"' "$legacy_config")"
  [[ -n "$decryption" ]] || decryption="none"
  users_json="$(jq -c '[.inbounds[0].users[]? | {name:(.name // "default"), uuid:.uuid}]' "$legacy_config")"

  [[ "$port" =~ ^[0-9]+$ && -n "$sni" && -n "$private_key" && -n "$short_id" ]] || return 0
  [[ "$users_json" != "[]" ]] || return 0

  public_key=""
  encryption="none"
  for link_file in "$REALITY_DIR/config.txt" "$REALITY_DIR/user-config.txt"; do
    if [[ -f "$link_file" ]]; then
      public_key="$(grep -oE 'pbk=[^&[:space:]]+' "$link_file" 2>/dev/null | head -n 1 | cut -d= -f2-)"
      link_encryption="$(grep -oE 'encryption=[^&[:space:]]+' "$link_file" 2>/dev/null | head -n 1 | cut -d= -f2-)"
      [[ -n "$link_encryption" ]] && encryption="$link_encryption"
      [[ -n "$public_key" ]] && break
    fi
  done
  vless_encryption_mode="$(reality_encryption_mode_from_value "$encryption")"

  id="legacy-${transport}-${port}"
  if ! jq -n \
    --arg id "$id" \
    --arg transport "$transport" \
    --argjson port "$port" \
    --arg sni "$sni" \
    --arg flow "$flow" \
    --arg service_name "$service_name" \
    --arg private_key "$private_key" \
    --arg public_key "$public_key" \
    --arg short_id "$short_id" \
    --arg vless_encryption_mode "$vless_encryption_mode" \
    --arg decryption "$decryption" \
    --arg encryption "$encryption" \
    --argjson users "$users_json" \
    '{
      id: $id,
      transport: $transport,
      port: $port,
      sni: $sni,
      flow: $flow,
      service_name: $service_name,
      private_key: $private_key,
      public_key: $public_key,
      short_id: $short_id,
      vless_encryption_mode: $vless_encryption_mode,
      decryption: $decryption,
      encryption: $encryption,
      users: $users,
      migrated_from_legacy: true
    }' >"$(reality_instance_path "$id")"; then
    rm -f "$(reality_instance_path "$id")"
    return 1
  fi
  chmod 0600 "$(reality_instance_path "$id")"
}

reality_prepare_manager() {
  mkdir -p "$REALITY_INSTANCES_DIR"
  chmod 0700 "$REALITY_DIR" "$REALITY_INSTANCES_DIR" 2>/dev/null || true
  reality_migrate_legacy_installation
}

reality_select_instance() {
  local prompt="${1:-Select a Reality config:}" file id transport port sni choice
  local -a menu_items=()

  reality_prepare_manager
  while IFS= read -r -d '' file; do
    id="$(jq -r '.id' "$file")"
    transport="$(jq -r '.transport | ascii_upcase' "$file")"
    port="$(jq -r '.port' "$file")"
    sni="$(jq -r '.sni' "$file")"
    menu_items+=("$id" "$transport | :$port | $sni")
  done < <(find "$REALITY_INSTANCES_DIR" -maxdepth 1 -type f -name '*.json' -print0 2>/dev/null | sort -z)

  if ((${#menu_items[@]} == 0)); then
    whiptail --msgbox "No Reality configs exist yet." 10 45
    return 1
  fi

  choice=$(whiptail --clear --title "Reality Configs" \
    --menu "$prompt" 22 84 12 "${menu_items[@]}" 2>&1 >/dev/tty) || return 1
  printf '%s' "$choice"
}

reality_select_user() {
  local id="$1" prompt="${2:-Select a user:}" file name uuid choice
  local -a menu_items=()
  file="$(reality_instance_path "$id")"
  [[ -f "$file" ]] || return 1

  while IFS=$'\t' read -r name uuid; do
    [[ -n "$name" && -n "$uuid" ]] || continue
    menu_items+=("$name" "$uuid")
  done < <(jq -r '.users[] | [.name, .uuid] | @tsv' "$file")

  if ((${#menu_items[@]} == 0)); then
    whiptail --msgbox "This Reality config has no users." 10 50
    return 1
  fi
  choice=$(whiptail --clear --title "Reality Users - $id" \
    --menu "$prompt" 22 78 12 "${menu_items[@]}" 2>&1 >/dev/tty) || return 1
  printf '%s' "$choice"
}

reality_port_in_use() {
  local port="$1" exclude_id="${2:-}" instances_dir="${3:-$REALITY_INSTANCES_DIR}"
  local file file_id file_port
  while IFS= read -r -d '' file; do
    file_id="$(jq -r '.id' "$file")"
    file_port="$(jq -r '.port' "$file")"
    [[ "$file_id" == "$exclude_id" ]] && continue
    [[ "$file_port" == "$port" ]] && return 0
  done < <(find "$instances_dir" -maxdepth 1 -type f -name '*.json' -print0 2>/dev/null)
  return 1
}

# Xray REALITY: private seed stays on the server; only Verify is shared as pqv.
reality_valid_mldsa65_pair() {
  python3 - "$1" "$2" <<'PY_MLDSA'
import base64, re, sys
for value, size in zip(sys.argv[1:], (32, 1952)):
    if not re.fullmatch(r'[A-Za-z0-9_-]+', value):
        sys.exit(1)
    try:
        raw = base64.urlsafe_b64decode(value + '=' * (-len(value) % 4))
    except Exception:
        sys.exit(1)
    if len(raw) != size or base64.urlsafe_b64encode(raw).decode().rstrip('=') != value:
        sys.exit(1)
PY_MLDSA
}

reality_generate_mldsa65_pair() {
  local output
  REALITY_MLDSA65_SEED=""
  REALITY_MLDSA65_VERIFY=""
  if ! output="$("/usr/bin/$REALITY_SERVICE" mldsa65 2>/dev/null)"; then
    tui_error "This Xray core cannot generate ML-DSA-65 keys. Update Xray and try again."
    return 1
  fi
  REALITY_MLDSA65_SEED="$(printf '%s\n' "$output" | sed -n 's/^Seed:[[:space:]]*//p' | head -n 1)"
  REALITY_MLDSA65_VERIFY="$(printf '%s\n' "$output" | sed -n 's/^Verify:[[:space:]]*//p' | head -n 1)"
  if ! reality_valid_mldsa65_pair "$REALITY_MLDSA65_SEED" "$REALITY_MLDSA65_VERIFY"; then
    REALITY_MLDSA65_SEED=""
    REALITY_MLDSA65_VERIFY=""
    tui_error "Xray returned invalid ML-DSA-65 keys. Update Xray and try again."
    return 1
  fi
}

reality_collect_mldsa65_settings() {
  local current_file="${1:-}" core choice default_mode="disabled"
  REALITY_MLDSA65_SEED=""
  REALITY_MLDSA65_VERIFY=""
  if [[ -n "$current_file" && -f "$current_file" ]]; then
    REALITY_MLDSA65_SEED="$(jq -r '.mldsa65_seed // ""' "$current_file")"
    REALITY_MLDSA65_VERIFY="$(jq -r '.mldsa65_verify // ""' "$current_file")"
    [[ -n "$REALITY_MLDSA65_SEED" ]] && default_mode="enabled"
  fi
  core="$(reality_detect_core)" || return 1
  if [[ "$core" != "xray" ]]; then
    if [[ -n "$REALITY_MLDSA65_SEED" || -n "$REALITY_MLDSA65_VERIFY" ]]; then
      tui_error "ML-DSA-65 requires the Xray core in this manager."
      return 1
    fi
    return 0
  fi
  choice=$(whiptail --clear --title "Reality ML-DSA-65" --default-item "$default_mode" \
    --menu "Additional certificate verification (mldsa65Verify). Requires a compatible Xray client. Target TLS compatibility is not checked here." 18 86 2 \
    "disabled" "Disabled" \
    "enabled" "Enable ML-DSA-65 (include pqv in client links)" \
    2>&1 >/dev/tty) || return 1
  case "$choice" in
    disabled) REALITY_MLDSA65_SEED=""; REALITY_MLDSA65_VERIFY=""; return 0 ;;
    enabled) ;;
    *) return 1 ;;
  esac
  if [[ -n "$REALITY_MLDSA65_SEED" && -n "$REALITY_MLDSA65_VERIFY" ]]; then
    reality_valid_mldsa65_pair "$REALITY_MLDSA65_SEED" "$REALITY_MLDSA65_VERIFY" || {
      tui_error "Stored ML-DSA-65 keys are invalid. Disable and re-enable ML-DSA-65 to replace them."
      return 1
    }
  else
    reality_generate_mldsa65_pair || return 1
  fi
}

reality_collect_instance_settings() {
  local current_file="${1:-}" forced_transport="${2:-}"
  local default_id="" default_transport="tcp" default_port="443" default_sni=""
  local default_flow="" default_service_name="" old_id="" default_candidate
  local default_encryption_mode="none" default_decryption="none" default_encryption="none"

  if [[ -n "$current_file" && -f "$current_file" ]]; then
    old_id="$(jq -r '.id' "$current_file")"
    default_id="$old_id"
    default_transport="$(jq -r '.transport' "$current_file")"
    default_port="$(jq -r '.port' "$current_file")"
    default_sni="$(jq -r '.sni' "$current_file")"
    default_flow="$(jq -r '.flow // ""' "$current_file")"
    default_service_name="$(jq -r '.service_name // ""' "$current_file")"
    default_decryption="$(jq -r '.decryption // "none"' "$current_file")"
    default_encryption="$(jq -r '.encryption // "none"' "$current_file")"
    default_encryption_mode="$(jq -r '.vless_encryption_mode // empty' "$current_file")"
    case "$default_encryption_mode" in
      none | x25519 | mlkem768) ;;
      *) default_encryption_mode="$(reality_encryption_mode_from_value "$default_encryption")" ;;
    esac
  fi

  if [[ "$forced_transport" == "tcp" || "$forced_transport" == "grpc" ]]; then
    REALITY_TRANSPORT="$forced_transport"
  else
    REALITY_TRANSPORT="$(select_reality_transport "$default_transport")" || return 1
  fi

  REALITY_PORT=$(whiptail --inputbox "Listening port for this config:" 10 62 \
    "$default_port" 2>&1 >/dev/tty) || return 1
  if [[ ! "$REALITY_PORT" =~ ^[0-9]+$ ]] || ((REALITY_PORT < 1 || REALITY_PORT > 65535)); then
    tui_error "Reality port must be between 1 and 65535."
    return 1
  fi
  if reality_port_in_use "$REALITY_PORT" "$old_id"; then
    tui_error "Port $REALITY_PORT is already assigned to another Reality config."
    return 1
  fi

  default_candidate="${REALITY_TRANSPORT}-${REALITY_PORT}"
  [[ -n "$default_id" ]] || default_id="$default_candidate"
  REALITY_ID=$(whiptail --inputbox \
    "Unique config name (A-Z, 0-9, '_' or '-'):" 10 68 \
    "$default_id" 2>&1 >/dev/tty) || return 1
  if ! reality_valid_identifier "$REALITY_ID"; then
    tui_error "Config name must contain 1-32 ASCII letters, numbers, '_' or '-'."
    return 1
  fi
  if [[ "$REALITY_ID" != "$old_id" && -e "$(reality_instance_path "$REALITY_ID")" ]]; then
    tui_error "A Reality config named '$REALITY_ID' already exists."
    return 1
  fi

  REALITY_SNI=$(whiptail --inputbox \
    "Reality SNI/handshake domain:" 10 68 "$default_sni" 2>&1 >/dev/tty) || return 1
  if ! reality_valid_hostname "$REALITY_SNI"; then
    tui_error "Enter a valid domain name for Reality SNI."
    return 1
  fi

  REALITY_FLOW=""
  REALITY_SERVICE_NAME=""
  if [[ "$REALITY_TRANSPORT" == "tcp" ]]; then
    REALITY_FLOW="$(select_reality_flow "$default_flow")" || return 1
  else
    [[ -n "$default_service_name" ]] || default_service_name="$(openssl rand -hex 4)"
    REALITY_SERVICE_NAME=$(whiptail --inputbox \
      "gRPC service name:" 10 62 "$default_service_name" 2>&1 >/dev/tty) || return 1
    if [[ ! "$REALITY_SERVICE_NAME" =~ ^[A-Za-z0-9._~-]{1,64}$ ]]; then
      tui_error "gRPC service name contains invalid characters."
      return 1
    fi
  fi

  REALITY_ENCRYPTION_MODE="$(select_reality_encryption_mode "$default_encryption_mode")" || return 1
  if [[ "$REALITY_ENCRYPTION_MODE" == "none" ]]; then
    REALITY_DECRYPTION="none"
    REALITY_ENCRYPTION="none"
  elif [[ "$REALITY_ENCRYPTION_MODE" == "$default_encryption_mode" ]] &&
    [[ "$default_decryption" == mlkem768x25519plus.* ]] &&
    [[ "$default_encryption" == mlkem768x25519plus.* ]]; then
    REALITY_DECRYPTION="$default_decryption"
    REALITY_ENCRYPTION="$default_encryption"
  else
    reality_generate_vless_encryption_pair "$REALITY_ENCRYPTION_MODE" || return 1
  fi
  reality_collect_mldsa65_settings "$current_file" || return 1
}

reality_build_singbox_config() {
  local instances_dir="$1" output_file="$2"
  local -a instance_files=()

  mapfile -d '' -t instance_files < <(
    find "$instances_dir" -maxdepth 1 -type f -name '*.json' -print0 2>/dev/null | sort -z
  )
  ((${#instance_files[@]} > 0)) || return 1

  if jq -se 'any(.[]; (.mldsa65_seed // "") != "" or (.mldsa65_verify // "") != "")' "${instance_files[@]}" >/dev/null; then
    tui_error "ML-DSA-65 configs require Xray. Disable ML-DSA-65 in those configs before switching to sing-box."
    return 1
  fi

  if ! jq -s '
    map(select(type == "object")) as $instances
    | {
        log: {
          level: "warn",
          timestamp: true
        },
        inbounds: [
          $instances[]
          | . as $instance
          | {
              type: "vless",
              tag: ("reality-" + $instance.id),
              listen: "::",
              listen_port: $instance.port,
              decryption: ($instance.decryption // "none"),
              users: [
                $instance.users[]
                | {name: .name, uuid: .uuid}
                  + if ($instance.transport == "tcp" and ($instance.flow // "") != "") then
                      {flow: $instance.flow}
                    else
                      {}
                    end
              ],
              tls: {
                enabled: true,
                server_name: $instance.sni,
                reality: {
                  enabled: true,
                  handshake: {
                    server: $instance.sni,
                    server_port: 443
                  },
                  private_key: $instance.private_key,
                  short_id: [$instance.short_id]
                }
              }
            }
            + if $instance.transport == "grpc" then
                {
                  transport: {
                    type: "grpc",
                    service_name: $instance.service_name
                  }
                }
              else
                {}
              end
        ],
        outbounds: [
          {
            type: "direct",
            tag: "direct"
          }
        ],
        route: {
          rules: [
            {
              action: "sniff"
            }
          ],
          final: "direct",
          auto_detect_interface: true
        }
      }
  ' "${instance_files[@]}" >"$output_file"; then
    return 1
  fi

  gecko_warp_apply_singbox_json "$output_file"
}

reality_build_xray_config() {
  local instances_dir="$1" output_file="$2"
  local -a instance_files=()

  mapfile -d '' -t instance_files < <(
    find "$instances_dir" -maxdepth 1 -type f -name '*.json' -print0 2>/dev/null | sort -z
  )
  ((${#instance_files[@]} > 0)) || return 1

  jq -s '
    map(select(type == "object")) as $instances
    | {
        log: {
          loglevel: "warning"
        },
        inbounds: [
          $instances[]
          | . as $instance
          | {
              tag: ("reality-" + $instance.id),
              listen: "::",
              port: $instance.port,
              protocol: "vless",
              settings: {
                clients: [
                  $instance.users[]
                  | {
                      id: .uuid,
                      email: .name
                    }
                    + if ($instance.transport == "tcp" and ($instance.flow // "") != "") then
                        {flow: $instance.flow}
                      else
                        {}
                      end
                ],
                decryption: ($instance.decryption // "none")
              },
              sniffing: {
                enabled: true,
                destOverride: ["http", "tls", "quic"],
                routeOnly: true
              },
              streamSettings: (
                {
                  network: $instance.transport,
                  security: "reality",
                  realitySettings: ({
                    show: false,
                    target: ($instance.sni + ":443"),
                    xver: 0,
                    serverNames: [$instance.sni],
                    privateKey: $instance.private_key,
                    shortIds: [$instance.short_id]
                  } + (if ($instance.mldsa65_seed // "") != "" then
                    {mldsa65Seed: $instance.mldsa65_seed}
                  else {} end))
                }
                + if $instance.transport == "grpc" then
                    {
                      grpcSettings: {
                        serviceName: $instance.service_name,
                        multiMode: false
                      }
                    }
                  else
                    {}
                  end
              )
            }
        ],
        outbounds: [
          {
            protocol: "freedom",
            tag: "direct"
          }
        ],
        routing: {
          domainStrategy: "AsIs",
          rules: []
        }
      }
  ' "${instance_files[@]}" >"$output_file" || return 1

  gecko_warp_apply_xray_json "$output_file"
}

reality_build_combined_config() {
  local instances_dir="$1" output_file="$2" core
  core="$(reality_detect_core 2>/dev/null)" || core=""
  case "$core" in
    xray) reality_build_xray_config "$instances_dir" "$output_file" ;;
    sing-box) reality_build_singbox_config "$instances_dir" "$output_file" ;;
    *) tui_error "Reality core is not selected."; return 1 ;;
  esac
}

reality_write_service() {
  local core description documentation
  core="$(reality_detect_core 2>/dev/null)" || return 1
  if [[ "$core" == "xray" ]]; then
    description="Multi-instance VLESS Reality (Xray-core)"
    documentation="https://github.com/XTLS/Xray-core"
  else
    description="Multi-instance VLESS Reality (sing-box-extended)"
    documentation="https://github.com/shtorm-7/sing-box-extended"
  fi
  cat >"/etc/systemd/system/${REALITY_SERVICE}.service" <<EOF_REALITY_SERVICE
[Unit]
Description=$description
Documentation=$documentation
After=network-online.target nss-lookup.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=$REALITY_DIR
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
ExecStart=/usr/bin/$REALITY_SERVICE run -c $REALITY_DIR/config.json
ExecReload=/bin/kill -HUP \$MAINPID
Restart=on-failure
RestartSec=5s
LimitNOFILE=infinity
LogRateLimitIntervalSec=30s
LogRateLimitBurst=100

[Install]
WantedBy=multi-user.target
EOF_REALITY_SERVICE
}

reality_stage_instances() {
  local stage_dir
  stage_dir="$(mktemp -d /tmp/reality-stage.XXXXXX)" || return 1
  if [[ -d "$REALITY_INSTANCES_DIR" ]]; then
    cp -a "$REALITY_INSTANCES_DIR/." "$stage_dir/" || {
      rm -rf "$stage_dir"
      return 1
    }
  fi
  printf '%s' "$stage_dir"
}

# Xray also checks the filename extension even with -format=json. Keep every
# temporary candidate passed to this validator suffixed with .json.
reality_check_config() {
  local config_file="$1" core
  core="$(reality_detect_core 2>/dev/null)" || return 1
  case "$core" in
    xray) "/usr/bin/$REALITY_SERVICE" run -test -format=json -c "$config_file" ;;
    sing-box) "/usr/bin/$REALITY_SERVICE" check -c "$config_file" ;;
    *) return 1 ;;
  esac
}

# Keep routine Reality connection events out of journald/syslog. Existing
# installations are migrated once the Reality manager is opened, while
# warnings and errors remain available for troubleshooting. The systemd rate
# limit is a second guard against log floods caused by scans or repeated
# failures.
reality_enforce_safe_logging() {
  local core config_file service_file candidate backup_dir
  local config_changed="false" service_changed="false" was_active="false"
  local had_service="false"

  config_file="$REALITY_DIR/config.json"
  service_file="/etc/systemd/system/${REALITY_SERVICE}.service"
  [[ -s "$config_file" ]] || return 0
  core="$(reality_detect_core 2>/dev/null)" || return 0
  command -v jq >/dev/null 2>&1 || return 0

  candidate="$(mktemp --suffix=.json /tmp/reality-logging.XXXXXX)" || return 1
  case "$core" in
    sing-box)
      jq '.log = ((.log // {}) + {level: "warn", timestamp: true})' \
        "$config_file" >"$candidate" || { rm -f "$candidate"; return 1; }
      ;;
    xray)
      jq '.log = ((.log // {}) + {loglevel: "warning"})' \
        "$config_file" >"$candidate" || { rm -f "$candidate"; return 1; }
      ;;
    *)
      rm -f "$candidate"
      return 0
      ;;
  esac

  if ! cmp -s "$candidate" "$config_file"; then
    config_changed="true"
    if ! reality_check_config "$candidate" >/dev/null 2>&1; then
      rm -f "$candidate"
      return 1
    fi
  fi
  if [[ ! -f "$service_file" ]] ||
    ! grep -Fxq 'LogRateLimitIntervalSec=30s' "$service_file" ||
    ! grep -Fxq 'LogRateLimitBurst=100' "$service_file"; then
    service_changed="true"
  fi
  if [[ "$config_changed" != "true" && "$service_changed" != "true" ]]; then
    rm -f "$candidate"
    return 0
  fi

  backup_dir="$(mktemp -d /tmp/reality-logging-backup.XXXXXX)" || {
    rm -f "$candidate"
    return 1
  }
  cp -a "$config_file" "$backup_dir/config.json" || {
    rm -f "$candidate"
    rm -rf "$backup_dir"
    return 1
  }
  if [[ -f "$service_file" ]]; then
    had_service="true"
    if ! cp -a "$service_file" "$backup_dir/service"; then
      rm -f "$candidate"
      rm -rf "$backup_dir"
      return 1
    fi
  fi
  systemctl is-active --quiet "$REALITY_SERVICE" && was_active="true"

  if [[ "$config_changed" == "true" ]] &&
    ! install -m 0600 "$candidate" "$config_file"; then
    rm -f "$candidate"
    rm -rf "$backup_dir"
    return 1
  fi
  if [[ "$service_changed" == "true" ]] &&
    (! reality_write_service || ! systemctl daemon-reload); then
    cp -a "$backup_dir/config.json" "$config_file"
    if [[ "$had_service" == "true" ]]; then
      cp -a "$backup_dir/service" "$service_file"
    else
      rm -f "$service_file"
    fi
    systemctl daemon-reload >/dev/null 2>&1 || true
    rm -f "$candidate"
    rm -rf "$backup_dir"
    return 1
  fi
  if [[ "$was_active" == "true" ]] &&
    ! systemctl restart "$REALITY_SERVICE"; then
    cp -a "$backup_dir/config.json" "$config_file"
    if [[ "$had_service" == "true" ]]; then
      cp -a "$backup_dir/service" "$service_file"
    else
      rm -f "$service_file"
    fi
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl restart "$REALITY_SERVICE" >/dev/null 2>&1 || true
    rm -f "$candidate"
    rm -rf "$backup_dir"
    return 1
  fi

  rm -f "$candidate"
  rm -rf "$backup_dir"
}

# Validate the entire combined config before replacing the live files.  If the
# new service cannot start, both the previous records and service are restored.
reality_commit_stage() {
  local stage_dir="$1" candidate check_log backup_dir
  local old_running="false" old_enabled="false" deploy_ok="true"

  candidate="$(mktemp --suffix=.json /tmp/reality-config.XXXXXX)" || return 1
  check_log="$(mktemp /tmp/reality-check.XXXXXX)" || {
    rm -f "$candidate"
    return 1
  }
  backup_dir="$(mktemp -d /tmp/reality-backup.XXXXXX)" || {
    rm -f "$candidate" "$check_log"
    return 1
  }

  find "$stage_dir" -maxdepth 1 -type f -name '*.json' -exec chmod 0600 {} +

  if ! reality_build_combined_config "$stage_dir" "$candidate"; then
    rm -f "$candidate" "$check_log"
    rm -rf "$backup_dir"
    tui_error "Could not build the combined Reality configuration."
    return 1
  fi
  if ! reality_check_config "$candidate" >"$check_log" 2>&1; then
    sed -i $'s/\033\\[[0-9;]*m//g' "$check_log" 2>/dev/null || true
    whiptail --title "Reality config error" --textbox "$check_log" 22 84
    rm -f "$candidate" "$check_log"
    rm -rf "$backup_dir"
    return 1
  fi
  rm -f "$check_log"

  if [[ -d "$REALITY_INSTANCES_DIR" ]] &&
    ! cp -a "$REALITY_INSTANCES_DIR" "$backup_dir/instances"; then
    rm -f "$candidate"
    rm -rf "$backup_dir"
    tui_error "Could not back up the current Reality instance records."
    return 1
  fi
  if [[ -f "$REALITY_DIR/config.json" ]] &&
    ! cp -a "$REALITY_DIR/config.json" "$backup_dir/config.json"; then
    rm -f "$candidate"
    rm -rf "$backup_dir"
    tui_error "Could not back up the current Reality configuration."
    return 1
  fi
  if [[ -f "/etc/systemd/system/${REALITY_SERVICE}.service" ]] &&
    ! cp -a "/etc/systemd/system/${REALITY_SERVICE}.service" "$backup_dir/service"; then
    rm -f "$candidate"
    rm -rf "$backup_dir"
    tui_error "Could not back up the Reality service."
    return 1
  fi
  systemctl is-active --quiet "$REALITY_SERVICE" && old_running="true"
  systemctl is-enabled --quiet "$REALITY_SERVICE" && old_enabled="true"

  systemctl stop "$REALITY_SERVICE" >/dev/null 2>&1 || true
  mkdir -p "$REALITY_DIR" || deploy_ok="false"
  [[ "$deploy_ok" == "true" ]] && chmod 0700 "$REALITY_DIR" || deploy_ok="false"
  rm -rf "$REALITY_INSTANCES_DIR" || deploy_ok="false"
  [[ "$deploy_ok" == "true" ]] && mkdir -p "$REALITY_INSTANCES_DIR" || deploy_ok="false"
  [[ "$deploy_ok" == "true" ]] && chmod 0700 "$REALITY_INSTANCES_DIR" || deploy_ok="false"
  [[ "$deploy_ok" == "true" ]] && cp -a "$stage_dir/." "$REALITY_INSTANCES_DIR/" || deploy_ok="false"
  [[ "$deploy_ok" == "true" ]] && install -m 0600 "$candidate" "$REALITY_DIR/config.json" || deploy_ok="false"
  [[ "$deploy_ok" == "true" ]] && reality_write_service || deploy_ok="false"
  [[ "$deploy_ok" == "true" ]] && systemctl daemon-reload || deploy_ok="false"

  if [[ "$deploy_ok" != "true" ]] || ! systemctl enable --now "$REALITY_SERVICE"; then
    systemctl disable --now "$REALITY_SERVICE" >/dev/null 2>&1 || true
    rm -rf "$REALITY_INSTANCES_DIR"
    if [[ -d "$backup_dir/instances" ]]; then
      cp -a "$backup_dir/instances" "$REALITY_INSTANCES_DIR"
    else
      mkdir -p "$REALITY_INSTANCES_DIR"
    fi
    if [[ -f "$backup_dir/config.json" ]]; then
      cp -a "$backup_dir/config.json" "$REALITY_DIR/config.json"
    else
      rm -f "$REALITY_DIR/config.json"
    fi
    if [[ -f "$backup_dir/service" ]]; then
      cp -a "$backup_dir/service" "/etc/systemd/system/${REALITY_SERVICE}.service"
    else
      rm -f "/etc/systemd/system/${REALITY_SERVICE}.service"
    fi
    systemctl daemon-reload
    if [[ "$old_enabled" == "true" ]]; then
      systemctl enable "$REALITY_SERVICE" >/dev/null 2>&1 || true
    fi
    [[ "$old_running" == "true" ]] && systemctl start "$REALITY_SERVICE" >/dev/null 2>&1 || true
    rm -f "$candidate"
    rm -rf "$backup_dir"
    tui_error "The new Reality config was valid, but the service could not start. The previous setup was restored."
    return 1
  fi

  if command -v crontab >/dev/null 2>&1 && ! crontab -l 2>/dev/null | grep -Fq "systemctl restart $REALITY_SERVICE"; then
    (crontab -l 2>/dev/null; echo "0 */5 * * * systemctl restart $REALITY_SERVICE") | crontab -
  fi

  rm -f "$candidate"
  rm -rf "$backup_dir"
}

reality_build_link() {
  local instance_file="$1" user_name="$2" address="$3"
  local uuid transport port sni flow service_name public_key short_id id encryption authority query mldsa65_verify

  uuid="$(jq -r --arg name "$user_name" '.users[] | select(.name == $name) | .uuid' "$instance_file")"
  transport="$(jq -r '.transport' "$instance_file")"
  port="$(jq -r '.port' "$instance_file")"
  sni="$(jq -r '.sni' "$instance_file")"
  flow="$(jq -r '.flow // ""' "$instance_file")"
  service_name="$(jq -r '.service_name // ""' "$instance_file")"
  public_key="$(jq -r '.public_key // ""' "$instance_file")"
  short_id="$(jq -r '.short_id' "$instance_file")"
  id="$(jq -r '.id' "$instance_file")"
  encryption="$(jq -r '.encryption // "none"' "$instance_file")"
  [[ -n "$encryption" ]] || encryption="none"
  [[ -n "$uuid" && -n "$public_key" ]] || return 1

  address="${address#[}"
  address="${address%]}"
  if [[ "$address" == *:* ]]; then
    authority="[$address]"
  else
    authority="$address"
  fi

  query="encryption=$(reality_urlencode "$encryption")&security=reality&sni=$(reality_urlencode "$sni")&fp=firefox&pbk=$(reality_urlencode "$public_key")&sid=$(reality_urlencode "$short_id")&type=$transport"
  mldsa65_verify="$(jq -r '.mldsa65_verify // ""' "$instance_file")"
  if [[ -n "$mldsa65_verify" ]]; then
    query+="&pqv=$(reality_urlencode "$mldsa65_verify")"
  fi
  if [[ "$transport" == "grpc" ]]; then
    query+="&serviceName=$(reality_urlencode "$service_name")"
  elif [[ -n "$flow" ]]; then
    query+="&flow=$(reality_urlencode "$flow")"
  fi
  printf 'vless://%s@%s:%s?%s#%s' \
    "$uuid" "$authority" "$port" "$query" "$(reality_urlencode "$id-$user_name")"
}

reality_wait_for_enter() {
  echo
  echo -e "\e[31mPress Enter to return to the Reality menu\e[0m"
  if [[ -r /dev/tty ]]; then
    read -r </dev/tty
  else
    read -r
  fi
  clear
}

reality_display_user_link() {
  local id="$1" user_name="$2" instance_file public_ipv4 public_ipv6 manual_address
  local ipv4_link="" ipv6_link="" encryption_mode
  instance_file="$(reality_instance_path "$id")"
  [[ -f "$instance_file" ]] || return 1

  if [[ -z "$(jq -r '.public_key // ""' "$instance_file")" ]]; then
    whiptail --msgbox \
      "The old config was imported, but its public key was not found in config.txt. Use 'Regenerate Keys' once to create new working links." \
      13 76
    return 1
  fi

  public_ipv4="$(wget -qO- --no-check-certificate --user-agent=Mozilla --tries=2 --timeout=3 https://v4.ident.me 2>/dev/null)"
  public_ipv6="$(wget -qO- --no-check-certificate --user-agent=Mozilla --tries=2 --timeout=3 https://v6.ident.me 2>/dev/null)"
  public_ipv4="$(reality_normalize_address "$public_ipv4" 2>/dev/null)" || public_ipv4=""
  public_ipv6="$(reality_normalize_address "$public_ipv6" 2>/dev/null)" || public_ipv6=""
  if [[ -z "$public_ipv4" && -z "$public_ipv6" ]]; then
    manual_address=$(whiptail --inputbox \
      "Public connection address could not be detected. Enter a domain, IPv4 or IPv6 address:" \
      11 78 2>&1 >/dev/tty) || return 1
    if ! manual_address="$(reality_normalize_address "$manual_address")"; then
      tui_error "Enter a valid domain, IPv4 or IPv6 connection address without a port or URL scheme."
      return 1
    fi
    if [[ "$manual_address" == *:* ]]; then
      public_ipv6="$manual_address"
    else
      public_ipv4="$manual_address"
    fi
  fi

  [[ -n "$public_ipv4" ]] && ipv4_link="$(reality_build_link "$instance_file" "$user_name" "$public_ipv4")"
  [[ -n "$public_ipv6" ]] && ipv6_link="$(reality_build_link "$instance_file" "$user_name" "$public_ipv6")"
  encryption_mode="$(jq -r '.vless_encryption_mode // empty' "$instance_file")"
  case "$encryption_mode" in
    none | x25519 | mlkem768) ;;
    *) encryption_mode="$(reality_encryption_mode_from_value "$(jq -r '.encryption // "none"' "$instance_file")")" ;;
  esac

  clear
  echo "VLESS + Reality"
  echo "Config    : $id"
  echo "Transport : $(jq -r '.transport | ascii_upcase' "$instance_file")"
  echo "Port      : $(jq -r '.port' "$instance_file")"
  echo "SNI       : $(jq -r '.sni' "$instance_file")"
  echo "User      : $user_name"
  echo "VLESS Enc : $(reality_encryption_label "$encryption_mode")"
  echo "ML-DSA-65 : $(jq -r 'if (.mldsa65_verify // "") == "" then "disabled" else "enabled (pqv / mldsa65Verify)" end' "$instance_file")"
  if [[ "$(jq -r '.transport' "$instance_file")" == "tcp" ]]; then
    echo "Flow      : $(jq -r 'if (.flow // "") == "" then "disabled" else .flow end' "$instance_file")"
  else
    echo "Service   : $(jq -r '.service_name' "$instance_file")"
  fi
  echo

  if [[ -n "$ipv4_link" ]]; then
    echo -e "IPv4: \e[91m$ipv4_link\e[0m"
    echo
  fi
  if [[ -n "$ipv6_link" ]]; then
    echo -e "IPv6: \e[91m$ipv6_link\e[0m"
    echo
  fi
  reality_wait_for_enter
}

reality_choose_core_for_create() {
  local old_core new_core
  old_core="$(reality_detect_core 2>/dev/null)" || old_core=""
  new_core="$(select_reality_core "${old_core:-sing-box}")" || return 1

  if [[ -n "$old_core" && "$new_core" != "$old_core" ]] && reality_have_instances; then
    if ! whiptail --title "Change Reality Core" --yesno \
      "The current core is '$old_core'. Selecting '$new_core' will convert and restart ALL existing Reality configs before the new config is created. Continue?" \
      14 78; then
      return 1
    fi
  fi

  change_reality_core "$new_core" "quiet"
}

reality_create_instance() {
  local forced_transport="${1:-}" stage_dir uuid short_id user_port

  reality_prepare_manager
  reality_choose_core_for_create || return 0
  reality_collect_instance_settings "" "$forced_transport" || return 0
  reality_generate_keypair || return 1

  uuid="$(cat /proc/sys/kernel/random/uuid)"
  short_id="$(openssl rand -hex 8)"
  stage_dir="$(reality_stage_instances)" || return 1
  if ! jq -n \
    --arg id "$REALITY_ID" \
    --arg transport "$REALITY_TRANSPORT" \
    --argjson port "$REALITY_PORT" \
    --arg sni "$REALITY_SNI" \
    --arg flow "$REALITY_FLOW" \
    --arg service_name "$REALITY_SERVICE_NAME" \
    --arg private_key "$REALITY_PRIVATE_KEY" \
    --arg public_key "$REALITY_PUBLIC_KEY" \
    --arg short_id "$short_id" \
    --arg vless_encryption_mode "$REALITY_ENCRYPTION_MODE" \
    --arg decryption "$REALITY_DECRYPTION" \
    --arg encryption "$REALITY_ENCRYPTION" \
    --arg mldsa65_seed "$REALITY_MLDSA65_SEED" \
    --arg mldsa65_verify "$REALITY_MLDSA65_VERIFY" \
    --arg uuid "$uuid" \
    '{
      id: $id,
      transport: $transport,
      port: $port,
      sni: $sni,
      flow: $flow,
      service_name: $service_name,
      private_key: $private_key,
      public_key: $public_key,
      short_id: $short_id,
      vless_encryption_mode: $vless_encryption_mode,
      decryption: $decryption,
      encryption: $encryption,
      mldsa65_seed: $mldsa65_seed,
      mldsa65_verify: $mldsa65_verify,
      users: [{name: "default", uuid: $uuid}]
    }' >"$(reality_instance_path "$REALITY_ID" "$stage_dir")"; then
    rm -rf "$stage_dir"
    tui_error "Could not create the Reality instance record."
    return 1
  fi

  if ! reality_commit_stage "$stage_dir"; then
    rm -rf "$stage_dir"
    return 1
  fi
  rm -rf "$stage_dir"
  user_port="$REALITY_PORT"
  set_ufw tcp
  reality_display_user_link "$REALITY_ID" "default"
}

reality_edit_instance() {
  local old_id current_file stage_dir staged_file user_port

  reality_prepare_manager
  old_id="$(reality_select_instance "Select the Reality config to edit:")" || return 0
  current_file="$(reality_instance_path "$old_id")"
  reality_collect_instance_settings "$current_file" || return 0
  reality_ensure_core || return 1

  stage_dir="$(reality_stage_instances)" || return 1
  staged_file="$(reality_instance_path "$old_id" "$stage_dir")"
  if ! jq \
    --arg id "$REALITY_ID" \
    --arg transport "$REALITY_TRANSPORT" \
    --argjson port "$REALITY_PORT" \
    --arg sni "$REALITY_SNI" \
    --arg flow "$REALITY_FLOW" \
    --arg service_name "$REALITY_SERVICE_NAME" \
    --arg vless_encryption_mode "$REALITY_ENCRYPTION_MODE" \
    --arg decryption "$REALITY_DECRYPTION" \
    --arg encryption "$REALITY_ENCRYPTION" \
    --arg mldsa65_seed "$REALITY_MLDSA65_SEED" \
    --arg mldsa65_verify "$REALITY_MLDSA65_VERIFY" \
    '.id = $id |
     .transport = $transport |
     .port = $port |
     .sni = $sni |
     .flow = $flow |
     .service_name = $service_name |
     .vless_encryption_mode = $vless_encryption_mode |
     .decryption = $decryption |
     .encryption = $encryption |
     .mldsa65_seed = $mldsa65_seed |
     .mldsa65_verify = $mldsa65_verify' \
    "$staged_file" >"$stage_dir/.edited.json"; then
    rm -rf "$stage_dir"
    tui_error "Could not edit the Reality instance record."
    return 1
  fi
  rm -f "$staged_file"
  mv "$stage_dir/.edited.json" "$(reality_instance_path "$REALITY_ID" "$stage_dir")"

  if ! reality_commit_stage "$stage_dir"; then
    rm -rf "$stage_dir"
    return 1
  fi
  rm -rf "$stage_dir"
  user_port="$REALITY_PORT"
  set_ufw tcp
  reality_display_user_link "$REALITY_ID" "$(jq -r '.users[0].name' "$(reality_instance_path "$REALITY_ID")")"
}

reality_delete_instance() {
  local id instance_file stage_dir remaining crontab_file

  reality_prepare_manager
  id="$(reality_select_instance "Select the Reality config to delete:")" || return 0
  instance_file="$(reality_instance_path "$id")"
  if ! whiptail --title "Delete Reality Config" --yesno \
    "Delete '$id' and all users stored inside it?" 12 64; then
    return 0
  fi

  stage_dir="$(reality_stage_instances)" || return 1
  rm -f "$(reality_instance_path "$id" "$stage_dir")"
  remaining="$(find "$stage_dir" -maxdepth 1 -type f -name '*.json' -print -quit)"
  if [[ -z "$remaining" ]]; then
    systemctl disable --now "$REALITY_SERVICE" >/dev/null 2>&1 || true
    rm -f "$instance_file" "$REALITY_DIR/config.json"
    crontab_file="$(mktemp /tmp/reality-crontab.XXXXXX)" || crontab_file=""
    if [[ -n "$crontab_file" ]] && crontab -l >"$crontab_file" 2>/dev/null; then
      sed "/systemctl restart $REALITY_SERVICE/d" "$crontab_file" | crontab -
    fi
    [[ -n "$crontab_file" ]] && rm -f "$crontab_file"
  else
    if ! reality_commit_stage "$stage_dir"; then
      rm -rf "$stage_dir"
      return 1
    fi
  fi
  rm -rf "$stage_dir"
  whiptail --msgbox "Reality config '$id' was deleted." 10 58
  clear
}

add_reality_user() {
  local id instance_file name uuid stage_dir staged_file

  reality_prepare_manager
  id="$(reality_select_instance "Select the Reality config that receives the new user:")" || return 0
  instance_file="$(reality_instance_path "$id")"
  name=$(whiptail --inputbox \
    "User name (A-Z, 0-9, '.', '_' or '-'):" 10 62 2>&1 >/dev/tty) || return 0
  if ! reality_valid_user_name "$name"; then
    tui_error "User name must contain 1-32 ASCII letters, numbers, '.', '_' or '-'."
    return 1
  fi
  if jq -e --arg name "$name" '.users[] | select(.name == $name)' "$instance_file" >/dev/null; then
    tui_error "A user named '$name' already exists in '$id'."
    return 1
  fi

  uuid="$(cat /proc/sys/kernel/random/uuid)"
  stage_dir="$(reality_stage_instances)" || return 1
  staged_file="$(reality_instance_path "$id" "$stage_dir")"
  if ! jq --arg name "$name" --arg uuid "$uuid" \
    '.users += [{name: $name, uuid: $uuid}]' "$staged_file" >"$stage_dir/.user.json"; then
    rm -rf "$stage_dir"
    tui_error "Could not add the Reality user."
    return 1
  fi
  mv "$stage_dir/.user.json" "$staged_file"
  if ! reality_commit_stage "$stage_dir"; then
    rm -rf "$stage_dir"
    return 1
  fi
  rm -rf "$stage_dir"
  reality_display_user_link "$id" "$name"
}

remove_reality_user() {
  local id instance_file count name stage_dir staged_file

  reality_prepare_manager
  id="$(reality_select_instance "Select the Reality config:")" || return 0
  instance_file="$(reality_instance_path "$id")"
  count="$(jq '.users | length' "$instance_file")"
  if ((count <= 1)); then
    whiptail --msgbox "The last user cannot be removed. Delete the config instead." 11 66
    return 0
  fi
  name="$(reality_select_user "$id" "Select the user to remove:")" || return 0
  if ! whiptail --title "Remove Reality User" --yesno \
    "Remove user '$name' from '$id'?" 11 60; then
    return 0
  fi

  stage_dir="$(reality_stage_instances)" || return 1
  staged_file="$(reality_instance_path "$id" "$stage_dir")"
  if ! jq --arg name "$name" '.users |= map(select(.name != $name))' \
    "$staged_file" >"$stage_dir/.user.json"; then
    rm -rf "$stage_dir"
    tui_error "Could not remove the Reality user."
    return 1
  fi
  mv "$stage_dir/.user.json" "$staged_file"
  if ! reality_commit_stage "$stage_dir"; then
    rm -rf "$stage_dir"
    return 1
  fi
  rm -rf "$stage_dir"
  whiptail --msgbox "Reality user '$name' was removed." 10 58
  clear
}

show_reality_config() {
  local id name
  reality_prepare_manager
  id="$(reality_select_instance "Select a Reality config to view:")" || return 0
  name="$(reality_select_user "$id" "Select a user to show its links:")" || return 0
  reality_display_user_link "$id" "$name"
}

change_reality_vless_encryption() {
  local id instance_file current_mode new_mode current_encryption
  local stage_dir staged_file first_user current_label new_label

  reality_prepare_manager
  id="$(reality_select_instance "Select the Reality config whose VLESS Encryption will change:")" || return 0
  instance_file="$(reality_instance_path "$id")"
  current_encryption="$(jq -r '.encryption // "none"' "$instance_file")"
  current_mode="$(jq -r '.vless_encryption_mode // empty' "$instance_file")"
  case "$current_mode" in
    none | x25519 | mlkem768) ;;
    *) current_mode="$(reality_encryption_mode_from_value "$current_encryption")" ;;
  esac

  new_mode="$(select_reality_encryption_mode "$current_mode")" || return 0
  if [[ "$new_mode" == "$current_mode" ]]; then
    whiptail --msgbox \
      "'$id' already uses $(reality_encryption_label "$current_mode"). No changes were made." \
      11 72
    clear
    return 0
  fi

  current_label="$(reality_encryption_label "$current_mode")"
  new_label="$(reality_encryption_label "$new_mode")"
  if ! whiptail --title "Change VLESS Encryption" --yesno \
    "Change '$id' from '$current_label' to '$new_label'? All existing user links for this config must be replaced after this change." \
    14 78; then
    return 0
  fi

  if [[ "$new_mode" == "none" ]]; then
    REALITY_DECRYPTION="none"
    REALITY_ENCRYPTION="none"
  else
    reality_ensure_core || return 1
    reality_generate_vless_encryption_pair "$new_mode" || return 1
  fi

  stage_dir="$(reality_stage_instances)" || return 1
  staged_file="$(reality_instance_path "$id" "$stage_dir")"
  if ! jq \
    --arg mode "$new_mode" \
    --arg decryption "$REALITY_DECRYPTION" \
    --arg encryption "$REALITY_ENCRYPTION" \
    '.vless_encryption_mode = $mode |
     .decryption = $decryption |
     .encryption = $encryption' \
    "$staged_file" >"$stage_dir/.encryption.json"; then
    rm -rf "$stage_dir"
    tui_error "Could not update the Reality VLESS Encryption record."
    return 1
  fi
  mv "$stage_dir/.encryption.json" "$staged_file"
  if ! reality_commit_stage "$stage_dir"; then
    rm -rf "$stage_dir"
    return 1
  fi
  rm -rf "$stage_dir"

  first_user="$(jq -r '.users[0].name' "$(reality_instance_path "$id")")"
  reality_display_user_link "$id" "$first_user"
}

regenerate_keys() {
  local id stage_dir staged_file first_user

  reality_prepare_manager
  id="$(reality_select_instance "Select the Reality config whose keys will be regenerated:")" || return 0
  if ! whiptail --title "Regenerate Reality Keys" --yesno \
    "All existing links for '$id' will stop working. Continue?" 12 68; then
    return 0
  fi
  reality_ensure_core || return 1
  reality_generate_keypair || return 1

  stage_dir="$(reality_stage_instances)" || return 1
  staged_file="$(reality_instance_path "$id" "$stage_dir")"
  if ! jq \
    --arg private_key "$REALITY_PRIVATE_KEY" \
    --arg public_key "$REALITY_PUBLIC_KEY" \
    --arg short_id "$(openssl rand -hex 8)" \
    '.private_key = $private_key |
     .public_key = $public_key |
     .short_id = $short_id' \
    "$staged_file" >"$stage_dir/.keys.json"; then
    rm -rf "$stage_dir"
    tui_error "Could not update the Reality keys."
    return 1
  fi
  mv "$stage_dir/.keys.json" "$staged_file"
  if ! reality_commit_stage "$stage_dir"; then
    rm -rf "$stage_dir"
    return 1
  fi
  rm -rf "$stage_dir"
  first_user="$(jq -r '.users[0].name' "$(reality_instance_path "$id")")"
  reality_display_user_link "$id" "$first_user"
}

change_reality_core() {
  local requested_core="${1:-}" mode="${2:-interactive}"
  local old_core new_core backup_dir stage_dir was_active="false" switch_ok="true"

  reality_prepare_manager
  old_core="$(reality_detect_core 2>/dev/null)" || old_core=""
  if [[ "$requested_core" == "xray" || "$requested_core" == "sing-box" ]]; then
    new_core="$requested_core"
  else
    new_core="$(select_reality_core "${old_core:-sing-box}")" || return 0
  fi

  backup_dir="$(mktemp -d /tmp/reality-core-backup.XXXXXX)" || {
    tui_error "Could not create a Reality core backup."
    return 1
  }
  [[ -x "/usr/bin/$REALITY_SERVICE" ]] &&
    cp -a "/usr/bin/$REALITY_SERVICE" "$backup_dir/binary"
  [[ -f "$REALITY_CORE_FILE" ]] &&
    cp -a "$REALITY_CORE_FILE" "$backup_dir/core"
  systemctl is-active --quiet "$REALITY_SERVICE" && was_active="true"

  if ! reality_install_core "$new_core" || ! reality_save_core "$new_core"; then
    switch_ok="false"
  fi

  if [[ "$switch_ok" == "true" ]] && reality_have_instances; then
    stage_dir="$(reality_stage_instances)" || switch_ok="false"
    if [[ "$switch_ok" == "true" ]] && ! reality_commit_stage "$stage_dir"; then
      switch_ok="false"
    fi
    [[ -n "${stage_dir:-}" ]] && rm -rf "$stage_dir"
  fi

  if [[ "$switch_ok" != "true" ]]; then
    if [[ -f "$backup_dir/binary" ]]; then
      install -m 0755 "$backup_dir/binary" "/usr/bin/$REALITY_SERVICE"
    else
      rm -f "/usr/bin/$REALITY_SERVICE"
    fi
    if [[ -f "$backup_dir/core" ]]; then
      cp -a "$backup_dir/core" "$REALITY_CORE_FILE"
    else
      rm -f "$REALITY_CORE_FILE"
    fi
    systemctl daemon-reload
    [[ "$was_active" == "true" ]] && systemctl restart "$REALITY_SERVICE" >/dev/null 2>&1 || true
    rm -rf "$backup_dir"
    tui_error "Reality core change failed. The previous core and service were restored."
    return 1
  fi

  rm -rf "$backup_dir"
  if [[ "$mode" != "quiet" ]]; then
    if [[ "$new_core" == "$old_core" ]]; then
      whiptail --msgbox "Reality core is already '$new_core'. Its latest compatible version was checked and the service was refreshed." 12 72
    else
      whiptail --msgbox "Reality core changed successfully to '$new_core'. All existing Reality configs were converted and restarted." 12 72
    fi
    clear
  fi
}

uninstall_reality() {
  local crontab_file
  if ! whiptail --title "Uninstall Reality" --yesno \
    "Remove every Reality config, user, key and generated link?" 12 70; then
    return 0
  fi
  systemctl disable --now "$REALITY_SERVICE" >/dev/null 2>&1 || true
  rm -f "/usr/bin/$REALITY_SERVICE"
  rm -rf "$REALITY_DIR"
  rm -f "/etc/systemd/system/${REALITY_SERVICE}.service"
  crontab_file="$(mktemp /tmp/reality-crontab.XXXXXX)" || crontab_file=""
  if [[ -n "$crontab_file" ]] && crontab -l >"$crontab_file" 2>/dev/null; then
    sed "/systemctl restart $REALITY_SERVICE/d" "$crontab_file" | crontab -
  fi
  [[ -n "$crontab_file" ]] && rm -f "$crontab_file"
  systemctl daemon-reload
  whiptail --msgbox "All Reality configs were uninstalled." 10 58
  clear
}

install_reality() {
  reality_create_instance "${1:-}"
}

modify_reality_config() {
  reality_edit_instance
}

reality_manager_menu() {
  local choice current_core
  reality_prepare_manager
  if ! reality_enforce_safe_logging; then
    tui_error "Could not safely reduce Reality logging. The existing RS configuration was preserved."
  fi
  while true; do
    current_core="$(reality_detect_core 2>/dev/null)" || current_core="not selected"
    choice=$(whiptail --clear --title "Reality Multi-Config Manager" \
      --menu "Core: $current_core | WARP is managed centrally from main menu option 6:" 28 78 15 \
      "1" "Create a new config" \
      "2" "Edit config / VLESS Encryption" \
      "3" "Delete a config" \
      "4" "Add a user" \
      "5" "Remove a user" \
      "6" "Show user links / QR" \
      "7" "Regenerate keys for one config" \
      "8" "Change VLESS Encryption" \
      "9" "Select / update Reality core" \
      "10" "Uninstall all Reality configs" \
      "0" "Back to Main Menu" 3>&1 1>&2 2>&3) || break
    case "$choice" in
      "1") clear; reality_create_instance ;;
      "2") clear; reality_edit_instance ;;
      "3") clear; reality_delete_instance ;;
      "4") clear; add_reality_user ;;
      "5") clear; remove_reality_user ;;
      "6") clear; show_reality_config ;;
      "7") clear; regenerate_keys ;;
      "8") clear; change_reality_vless_encryption ;;
      "9") clear; change_reality_core ;;
      "10") clear; uninstall_reality ;;
      "0") break ;;
      *) whiptail --msgbox "Invalid choice." 10 40 ;;
    esac
  done
  clear
}

inject_reality_tui_menu() {
  local script="$1"
  local start_marker='    "Reality")'
  local end_marker='    "ShadowTLS")'
  local replacement prefix after_start suffix

  IFS= read -r -d '' replacement <<'EOF_REALITY_TUI_CASE' || true
    "Reality")
        clear
        reality_manager_menu
        ;;
EOF_REALITY_TUI_CASE

  [[ "$script" == *"$start_marker"*"$end_marker"* ]] || return 1
  prefix="${script%%"$start_marker"*}"
  after_start="${script#*"$start_marker"}"
  suffix="${after_start#*"$end_marker"}"
  printf '%s%s\n%s%s\n' "$prefix" "$replacement" "$end_marker" "$suffix"
}

# -----------------------------------------------------------------------------
# VLESS + XHTTP + TLS
#
# sing-box-extended implements XHTTP as the "xhttp" V2Ray transport.  The
# server is intentionally configured in auto mode so links can independently
# use auto, stream-up, stream-one, or packet-up.
# -----------------------------------------------------------------------------
# Named XHTTP instances use independent services/binaries. The old installation
# remains at its original path as "default"; deleting it cannot delete siblings.
xhttp_valid_instance_id() {
  [[ "$1" =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,31}$ ]]
}

xhttp_instance_dir() {
  xhttp_valid_instance_id "$1" || return 1
  if [[ "$1" == "default" ]]; then
    printf '%s\n' "$XHTTP_LEGACY_DIR"
  else
    printf '%s/%s\n' "$XHTTP_INSTANCES_DIR" "$1"
  fi
}

xhttp_instance_ids() {
  local file id
  [[ -f "$XHTTP_LEGACY_DIR/config.json" ]] && printf 'default\n'
  for file in "$XHTTP_INSTANCES_DIR"/*/config.json; do
    [[ -f "$file" ]] || continue
    id="${file%/config.json}"; id="${id##*/}"
    [[ "$id" != "default" ]] && xhttp_valid_instance_id "$id" && printf '%s\n' "$id"
  done
  return 0
}

xhttp_with_instance() (
  local id="$1"
  shift
  XHTTP_DIR="$(xhttp_instance_dir "$id")" || return 1
  XHTTP_CORE_FILE="$XHTTP_DIR/core"
  XHTTP_SERVICE="XH"
  [[ "$id" == "default" ]] || XHTTP_SERVICE="XH-$id"
  XHTTP_INSTANCE_ID="$id"
  "$@"
)

xhttp_for_each_instance() {
  local id ids failed=0
  ids="$(xhttp_instance_ids)" || return 1
  while IFS= read -r id; do
    [[ -n "$id" ]] || continue
    xhttp_with_instance "$id" "$@" || failed=1
  done <<<"$ids"
  return "$failed"
}

xhttp_select_instance() {
  local id dir ids port
  local -a items=()
  ids="$(xhttp_instance_ids)" || return 1
  while IFS= read -r id; do
    [[ -n "$id" ]] || continue
    dir="$(xhttp_instance_dir "$id")" || return 1
    port="$(jq -r '.inbounds[0].port // .inbounds[0].listen_port // "?"' "$dir/config.json")"
    items+=("$id" "Port $port")
  done <<<"$ids"
  if ((${#items[@]} == 0)); then
    tui_error "No XHTTP configs exist. Create a config first."
    return 1
  fi
  whiptail --clear --title "Select XHTTP config" --menu "Choose the config to manage:" \
    20 76 10 "${items[@]}" 2>&1 >/dev/tty
}

xhttp_manage_selected() {
  local id
  id="$(xhttp_select_instance)" || return 0
  xhttp_with_instance "$id" "$@"
}

xhttp_create_named_instance() {
  local id dir
  id=$(whiptail --inputbox "Config name (1-32 letters, digits, '_' or '-'; e.g. office-8443):" \
    11 80 "" 2>&1 >/dev/tty) || return 0
  if ! xhttp_valid_instance_id "$id"; then
    tui_error "Invalid config name. Use 1-32 letters, digits, '_' or '-', starting with a letter or digit."
    return 1
  fi
  dir="$(xhttp_instance_dir "$id")" || return 1
  if [[ -e "$dir" ]]; then
    tui_error "This config name already exists. Choose another name or manage the existing config."
    return 1
  fi
  xhttp_with_instance "$id" install_xhttp
}

xhttp_port_conflicts() {
  local port="$1" ids id dir existing current
  ids="$(xhttp_instance_ids)" || return 1
  while IFS= read -r id; do
    [[ -n "$id" ]] || continue
    dir="$(xhttp_instance_dir "$id")" || return 1
    [[ "$dir" == "$XHTTP_DIR" ]] && continue
    existing="$(jq -r '.inbounds[0].port // .inbounds[0].listen_port // 0' "$dir/config.json")"
    if [[ "$existing" == "$port" ]]; then
      tui_error "Port $port is already assigned to XHTTP config '$id'."
      return 0
    fi
  done <<<"$ids"
  current=""
  [[ -f "$XHTTP_DIR/config.json" ]] && current="$(jq -r '.inbounds[0].port // .inbounds[0].listen_port // 0' "$XHTTP_DIR/config.json")"
  if [[ "$current" != "$port" ]] && ss -H -lnt 2>/dev/null | awk -v port="$port" '
      {n=split($4,a,":"); if(a[n] == port) found=1} END {exit !found}'; then
    tui_error "TCP port $port is already listening. Choose a free port."
    return 0
  fi
  return 1
}

xhttp_instance_status() {
  echo "Config: ${XHTTP_INSTANCE_ID:-default} | Service: $XHTTP_SERVICE"
  systemctl --no-pager --full status "$XHTTP_SERVICE" || true
  read -rp "Press Enter to return..."
}

xhttp_instance_action() {
  case "$1" in start | stop | restart) ;; *) return 1 ;; esac
  if [[ "$1" == "stop" ]]; then
    xhttp_update_restart_schedule || return 1
  fi
  if ! systemctl "$1" "$XHTTP_SERVICE"; then
    tui_error "Could not $1 XHTTP config '${XHTTP_INSTANCE_ID:-default}'."
    return 1
  fi
}

xhttp_update_restart_schedule() {
  local tmp
  tmp="$(mktemp /tmp/xhttp-cron.XXXXXX)" || return 1
  crontab -l >"$tmp" 2>/dev/null || true
  awk -v service="$XHTTP_SERVICE" '$0 !~ ("systemctl (try-)?restart " service "([[:space:]]|$)")' "$tmp" >"$tmp.new"
  printf '0 */5 * * * systemctl try-restart %s\n' "$XHTTP_SERVICE" >>"$tmp.new"
  if ! crontab "$tmp.new"; then
    rm -f "$tmp" "$tmp.new"
    return 1
  fi
  rm -f "$tmp" "$tmp.new"
}

xhttp_manager_menu() {
  local choice
  while true; do
    choice=$(whiptail --clear --title "VLESS + XHTTP + TLS configs" \
      --menu "Each config has its own port, users, TLS, Encryption and service." 24 86 12 \
      "1" "Create a config" "2" "Edit a config" "3" "Add user to a config" \
      "4" "Remove user from a config" "5" "Show a config's user links" \
      "6" "Update a config's core" "7" "Delete one config" \
      "8" "Config status" "9" "Start a config" "10" "Stop a config" \
      "11" "Restart a config" "0" "Back" 2>&1 >/dev/tty) || return 0
    case "$choice" in
      1) xhttp_create_named_instance ;;
      2) xhttp_manage_selected modify_xhttp_config ;;
      3) xhttp_manage_selected add_xhttp_user ;;
      4) xhttp_manage_selected remove_xhttp_user ;;
      5) xhttp_manage_selected xhttp_show_config ;;
      6) xhttp_manage_selected update_xhttp_core ;;
      7) xhttp_manage_selected uninstall_xhttp ;;
      8) xhttp_manage_selected xhttp_instance_status ;;
      9) xhttp_manage_selected xhttp_instance_action start ;;
      10) xhttp_manage_selected xhttp_instance_action stop ;;
      11) xhttp_manage_selected xhttp_instance_action restart ;;
      0) return 0 ;;
    esac
  done
}

xhttp_urlencode() {
  jq -rn --arg value "$1" '$value | @uri'
}

xhttp_is_hostname() {
  local value="$1" label
  local -a labels

  [[ -n "$value" && ${#value} -le 253 ]] || return 1
  [[ "$value" == *.* && "$value" != .* && "$value" != *. && "$value" != *..* ]] || return 1
  [[ ! "$value" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS='.' read -r -a labels <<<"$value"
  for label in "${labels[@]}"; do
    [[ ${#label} -le 63 ]] || return 1
    [[ "$label" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] || return 1
  done
}

xhttp_normalize_address() {
  local value="$1"
  value="${value#[}"
  value="${value%]}"
  [[ -n "$value" && ${#value} -le 253 ]] || return 1
  [[ "$value" =~ ^[A-Za-z0-9._:-]+$ ]] || return 1
  printf '%s' "$value"
}

xhttp_normalize_path() {
  local value="$1"
  [[ -n "$value" ]] || value="/$(openssl rand -hex 8)"
  [[ "$value" == /* ]] || value="/$value"
  [[ ${#value} -le 200 && "$value" =~ ^/[A-Za-z0-9._~/-]+$ ]] || return 1
  printf '%s' "$value"
}

xhttp_valid_user_name() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$ ]]
}

select_xhttp_mode() {
  local default_mode="${1:-auto}" choice
  choice=$(whiptail --clear --title "XHTTP Mode" --default-item "$default_mode" \
    --menu "Default mode for generated client links (the server accepts all modes):" 18 78 4 \
    "auto" "Automatic mode selection" \
    "stream-up" "Streaming upload with separate download" \
    "stream-one" "Single bidirectional stream" \
    "packet-up" "Packetized upload; broadly CDN compatible" \
    2>&1 >/dev/tty) || return 1
  printf '%s' "$choice"
}

select_xhttp_tls_mode() {
  local default_mode="${1:-letsencrypt}" choice
  choice=$(whiptail --clear --title "XHTTP TLS Certificate" --default-item "$default_mode" \
    --menu "Select the TLS certificate type:" 16 78 2 \
    "letsencrypt" "Trusted Let's Encrypt certificate (DNS must point to this server)" \
    "selfsigned" "Self-signed certificate (flexible SNI; requires Allow Insecure)" \
    2>&1 >/dev/tty) || return 1
  printf '%s' "$choice"
}

select_xhttp_insecure() {
  local default_value="${1:-false}" default_item="verify" choice
  [[ "$default_value" == "true" ]] && default_item="insecure"
  choice=$(whiptail --clear --title "XHTTP TLS Verification" --default-item "$default_item" \
    --menu "Choose the client certificate-verification setting:" 16 78 2 \
    "verify" "Verify the TLS certificate (recommended)" \
    "insecure" "Add insecure=1 and allowInsecure=1 to links" \
    2>&1 >/dev/tty) || return 1
  if [[ "$choice" == "insecure" ]]; then
    printf 'true'
  else
    printf 'false'
  fi
}

select_xhttp_fingerprint() {
  local default_fingerprint="${1:-chrome}" choice
  choice=$(whiptail --clear --title "XHTTP Fingerprint" --default-item "$default_fingerprint" \
    --menu "Select the uTLS fingerprint used in generated links:" 18 70 5 \
    "chrome" "Google Chrome" \
    "firefox" "Mozilla Firefox" \
    "safari" "Apple Safari" \
    "edge" "Microsoft Edge" \
    "randomized" "Randomized fingerprint" \
    2>&1 >/dev/tty) || return 1
  printf '%s' "$choice"
}

xhttp_collect_encryption_settings() {
  local core="$1" metadata_file="$2" default_mode="none" old_encryption="none" old_decryption="none"
  local REALITY_ENCRYPTION="" REALITY_DECRYPTION="" REALITY_VLESSENC_OUTPUT="" binary=""
  XHTTP_ENCRYPTION_MODE="none"
  XHTTP_ENCRYPTION="none"
  XHTTP_DECRYPTION="none"
  if [[ -f "$metadata_file" ]]; then
    old_encryption="$(jq -r '.encryption // "none"' "$metadata_file")" || return 1
    default_mode="$(reality_encryption_mode_from_value "$old_encryption")"
  fi
  if [[ -f "$XHTTP_DIR/config.json" ]]; then
    old_decryption="$(jq -r '.inbounds[0].settings.decryption // .inbounds[0].decryption // "none"' "$XHTTP_DIR/config.json")" || return 1
  fi
  XHTTP_ENCRYPTION_MODE=$(whiptail --clear --title "XHTTP VLESS Encryption" --default-item "$default_mode" \
    --menu "Select extra VLESS Encryption for XHTTP+TLS. Enabled modes require a compatible recent client." 18 84 3 \
    "none" "Disabled (standard VLESS + XHTTP + TLS)" \
    "x25519" "X25519 authentication" \
    "mlkem768" "ML-KEM-768 post-quantum authentication" \
    2>&1 >/dev/tty) || return 1
  case "$XHTTP_ENCRYPTION_MODE" in
    none) return 0 ;;
    x25519 | mlkem768) ;;
    *) return 1 ;;
  esac
  if [[ "$XHTTP_ENCRYPTION_MODE" == "$default_mode" &&
        "$old_encryption" == mlkem768x25519plus.* && "$old_decryption" == mlkem768x25519plus.* ]]; then
    XHTTP_ENCRYPTION="$old_encryption"
    XHTTP_DECRYPTION="$old_decryption"
  else
    [[ "$core" == "xray" ]] && binary="/usr/bin/$XHTTP_SERVICE"
    reality_generate_vless_encryption_pair "$XHTTP_ENCRYPTION_MODE" "$binary" || return 1
    XHTTP_ENCRYPTION="$REALITY_ENCRYPTION"
    XHTTP_DECRYPTION="$REALITY_DECRYPTION"
  fi
}

# Accept JSON, Name="Value" assignments, or literal Name: Value header lines.
# Normalize to the flat string map both cores need; never evaluate shell input.
# Host is configured separately, and header values cannot contain controls.
xhttp_normalize_headers() {
  python3 - "$1" <<'PY_XHTTP_HEADERS'
import json, re, sys
def unique_object(pairs):
    result, names = {}, set()
    for key, value in pairs:
        if key.lower() in names:
            raise ValueError('Duplicate header name: ' + key)
        names.add(key.lower())
        result[key] = value
    return result
try:
    raw = sys.argv[1].strip()
    if not raw or raw.startswith(('{', '[')):
        headers = json.loads(raw or '{}', object_pairs_hook=unique_object)
    else:
        pairs = []
        for line in raw.splitlines():
            if not line.strip():
                continue
            match = re.fullmatch(r'([^:=]+?)\s*([=:])\s*(.*)', line.strip())
            if not match:
                raise ValueError('Use JSON, Name="Value", or Name: Value headers')
            name, separator, value = match[1].strip(), match[2], match[3].strip()
            # Quotes wrap assignment values, while HTTP-style colon values
            # stay literal (e.g. If-None-Match: "etag"). Preserve inner bytes.
            if separator == '=' and value.startswith(('"', "'")):
                if len(value) < 2 or value[-1] != value[0]:
                    raise ValueError('Unclosed header value quote')
                value = value[1:-1]
            pairs.append((name, value))
        headers = unique_object(pairs)
    if not isinstance(headers, dict):
        raise ValueError('Headers must be a JSON object')
    for name, value in headers.items():
        if not re.fullmatch(r"[!#$%&'*+.^_`|~0-9A-Za-z-]+", name):
            raise ValueError('Invalid HTTP header name: ' + name)
        if name.lower() == 'host':
            raise ValueError('Set Host in the separate XHTTP Host field')
        if not isinstance(value, str):
            raise ValueError('Every header value must be a string')
        if any((ord(c) < 32 and c != '\t') or ord(c) == 127 for c in value):
            raise ValueError('HTTP header values cannot contain control characters')
    print(json.dumps(headers, ensure_ascii=True, separators=(',', ':')))
except (ValueError, TypeError) as error:
    print(str(error), file=sys.stderr)
    sys.exit(1)
PY_XHTTP_HEADERS
}

# Use a positive range accepted by both Xray's Int32Range and sing-box's Range.
# Explicit zero/disabled padding is rejected by both current XHTTP cores.
xhttp_normalize_padding_bytes() {
  python3 - "$1" <<'PY_XHTTP_PADDING'
import re, sys
try:
    match = re.fullmatch(r'([0-9]+)(?:-([0-9]+))?', sys.argv[1].strip())
    if not match:
        raise ValueError('Enter a positive size or range, for example 100-1000')
    low, high = int(match[1]), int(match[2] or match[1])
    if not 1 <= low <= high <= 2147483647:
        raise ValueError('Padding must satisfy 1 <= minimum <= maximum <= 2147483647')
    print(f'{low}-{high}')
except ValueError as error:
    print(str(error), file=sys.stderr)
    sys.exit(1)
PY_XHTTP_PADDING
}

xhttp_collect_settings() {
  local metadata_file="${1:-}"
  local default_port="443" default_address="" default_sni=""
  local default_host="" default_path="" default_mode="auto"
  local default_tls_mode="letsencrypt" default_fingerprint="chrome"
  local default_insecure="false" host_input metadata_loaded="false"
  local default_headers='{}' default_padding_bytes="100-1000" default_padding_obfs="false"
  local headers_input padding_input
  local -a headers_prompt_options=(--defaultno)

  if [[ -f "$metadata_file" ]] && jq -e . "$metadata_file" >/dev/null 2>&1; then
    metadata_loaded="true"
    default_port="$(jq -r '.port // 443' "$metadata_file")"
    default_address="$(jq -r '.address // ""' "$metadata_file")"
    default_sni="$(jq -r '.sni // ""' "$metadata_file")"
    default_host="$(jq -r '.host // ""' "$metadata_file")"
    default_path="$(jq -r '.path // ""' "$metadata_file")"
    default_mode="$(jq -r '.mode // "auto"' "$metadata_file")"
    default_tls_mode="$(jq -r '.certificate_mode // "letsencrypt"' "$metadata_file")"
    default_fingerprint="$(jq -r '.fingerprint // "chrome"' "$metadata_file")"
    default_insecure="$(jq -r '.insecure // false' "$metadata_file")"
    default_headers="$(jq -c '.headers // {}' "$metadata_file")"
    if jq -e 'type == "object" and length > 0' <<<"$default_headers" >/dev/null 2>&1; then
      headers_prompt_options=()
    fi
    default_padding_bytes="$(jq -r '.x_padding_bytes // "100-1000"' "$metadata_file")"
    default_padding_obfs="$(jq -r '.x_padding_obfs_mode // false' "$metadata_file")"
  fi

  XHTTP_PORT=$(whiptail --inputbox "Enter listening port:" 10 55 "$default_port" 2>&1 >/dev/tty) || return 1
  if [[ ! "$XHTTP_PORT" =~ ^[0-9]+$ ]] || ((XHTTP_PORT < 1 || XHTTP_PORT > 65535)); then
    tui_error "XHTTP port must be between 1 and 65535."
    return 1
  fi

  xhttp_port_conflicts "$XHTTP_PORT" && return 1

  XHTTP_TLS_MODE="$(select_xhttp_tls_mode "$default_tls_mode")" || return 1
  XHTTP_SNI=$(whiptail --inputbox \
    "Enter TLS SNI/certificate domain (for example speedtest.net):" \
    10 78 "$default_sni" 2>&1 >/dev/tty) || return 1
  if ! xhttp_is_hostname "$XHTTP_SNI"; then
    tui_error "Enter a valid domain name for TLS SNI. IP addresses and URLs are not accepted."
    return 1
  fi

  XHTTP_ADDRESS=$(whiptail --inputbox \
    "Connection address in generated links (domain, IPv4, or IPv6; blank = SNI):" \
    10 78 "$default_address" 2>&1 >/dev/tty) || return 1
  [[ -n "$XHTTP_ADDRESS" ]] || XHTTP_ADDRESS="$XHTTP_SNI"
  if ! XHTTP_ADDRESS="$(xhttp_normalize_address "$XHTTP_ADDRESS")"; then
    tui_error "The XHTTP connection address is invalid. Do not include a scheme, port, or path."
    return 1
  fi

  if [[ "$metadata_loaded" == "true" && -z "$default_host" ]]; then
    default_host="-"
  fi
  host_input=$(whiptail --inputbox \
    "XHTTP Host header (blank = SNI, '-' = omit):" \
    10 78 "$default_host" 2>&1 >/dev/tty) || return 1
  if [[ "$host_input" == "-" ]]; then
    XHTTP_HOST=""
  else
    XHTTP_HOST="${host_input:-$XHTTP_SNI}"
    if ! xhttp_is_hostname "$XHTTP_HOST"; then
      tui_error "The XHTTP Host value must be a valid domain name, '-' or blank."
      return 1
    fi
  fi

  [[ -n "$default_path" ]] || default_path="/$(openssl rand -hex 8)"
  XHTTP_PATH=$(whiptail --inputbox \
    "Enter XHTTP path (letters, numbers, '.', '_', '~' and '-' are allowed):" \
    10 78 "$default_path" 2>&1 >/dev/tty) || return 1
  if ! XHTTP_PATH="$(xhttp_normalize_path "$XHTTP_PATH")"; then
    tui_error "Invalid XHTTP path. Example: /NEWS or /api/v1/connect"
    return 1
  fi

  XHTTP_MODE="$(select_xhttp_mode "$default_mode")" || return 1
  XHTTP_HEADERS='{}'
  if whiptail --title "XHTTP request headers" "${headers_prompt_options[@]}" \
    --yes-button "Enable" --no-button "Disable" \
    --yesno "Enable custom XHTTP request headers?" 10 72; then
    headers_input=$(whiptail --title "XHTTP request headers" --inputbox \
      'Client headers: JSON or Name="Value", e.g. User-Agent="Mozilla/5.0". Multiple headers: one per line. Use {} for none. Set Host separately:' \
      12 88 "$default_headers" 2>&1 >/dev/tty) || return 1
    if ! XHTTP_HEADERS="$(xhttp_normalize_headers "$headers_input")"; then
      tui_error 'Invalid XHTTP headers. Use JSON or Name="Value" (one header per line), without Host or control characters.'
      return 1
    fi
  else
    # No skips the header editor; Escape cancels setup like the other dialogs.
    case "$?" in 1) ;; *) return 1 ;; esac
  fi
  padding_input=$(whiptail --title "XHTTP padding" --inputbox \
    "Padding size or range in bytes (for example 100-1000; positive values only):" \
    11 84 "$default_padding_bytes" 2>&1 >/dev/tty) || return 1
  if ! XHTTP_PADDING_BYTES="$(xhttp_normalize_padding_bytes "$padding_input")"; then
    tui_error "Invalid padding size/range. The minimum must be positive and no larger than the maximum."
    return 1
  fi
  XHTTP_PADDING_OBFS=$(whiptail --title "XHTTP padding obfuscation" --default-item "$default_padding_obfs" \
    --menu "Padding obfuscation mode (shared by server and generated client links):" 16 84 2 \
    "false" "Disabled (legacy padding, default)" \
    "true" "Enabled (xPaddingObfsMode)" 2>&1 >/dev/tty) || return 1
  case "$XHTTP_PADDING_OBFS" in true | false) ;; *) return 1 ;; esac
  XHTTP_FINGERPRINT="$(select_xhttp_fingerprint "$default_fingerprint")" || return 1

  if [[ "$XHTTP_TLS_MODE" == "selfsigned" ]]; then
    XHTTP_INSECURE="true"
  else
    XHTTP_INSECURE="$(select_xhttp_insecure "$default_insecure")" || return 1
  fi
}

xhttp_create_selfsigned_certificate() {
  local target_dir="$1" sni="$2" openssl_config="$1/openssl.cnf"

  command -v openssl >/dev/null 2>&1 || {
    tui_error "OpenSSL is required to create the XHTTP certificate."
    return 1
  }

  cat >"$openssl_config" <<EOF_XHTTP_OPENSSL
[req]
distinguished_name = subject
x509_extensions = extensions
prompt = no

[subject]
CN = $sni

[extensions]
subjectAltName = DNS:$sni
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
basicConstraints = critical, CA:FALSE
EOF_XHTTP_OPENSSL

  if ! openssl req -x509 -nodes -newkey rsa:2048 -sha256 -days 3650 \
    -keyout "$target_dir/server.key" \
    -out "$target_dir/server.crt" \
    -config "$openssl_config" >/dev/null 2>&1; then
    rm -f "$openssl_config"
    tui_error "Could not create the self-signed XHTTP certificate."
    return 1
  fi
  rm -f "$openssl_config"
  chmod 0600 "$target_dir/server.key"
  chmod 0644 "$target_dir/server.crt"
}

XHTTP_RESTART_SERVICES=()

xhttp_restart_http_services() {
  local unit
  for unit in "${XHTTP_RESTART_SERVICES[@]}"; do
    systemctl start "$unit" >/dev/null 2>&1 || true
  done
  XHTTP_RESTART_SERVICES=()
}

xhttp_stop_port_80_services() {
  local pid unit existing
  local -a pids
  XHTTP_RESTART_SERVICES=()

  command -v lsof >/dev/null 2>&1 || return 0
  mapfile -t pids < <(lsof -nP -t -iTCP:80 -sTCP:LISTEN 2>/dev/null | sort -u)
  for pid in "${pids[@]}"; do
    [[ -r "/proc/$pid/cgroup" ]] || continue
    unit=$(awk -F/ '{for (i = 1; i <= NF; i++) if ($i ~ /\.service$/) {print $i; exit}}' "/proc/$pid/cgroup")
    if [[ -z "$unit" ]]; then
      xhttp_restart_http_services
      tui_error "Port 80 is used by PID $pid and its systemd service could not be identified. Stop it before requesting a certificate."
      return 1
    fi
    existing=" $(printf '%s ' "${XHTTP_RESTART_SERVICES[@]}")"
    if [[ "$existing" != *" $unit "* ]] && systemctl is-active --quiet "$unit"; then
      if ! systemctl stop "$unit"; then
        xhttp_restart_http_services
        tui_error "Could not temporarily stop $unit to free port 80 for Let's Encrypt."
        return 1
      fi
      XHTTP_RESTART_SERVICES+=("$unit")
    fi
  done
}

xhttp_obtain_letsencrypt_certificate() {
  local target_dir="$1" domain="$2" cert_dir="/etc/letsencrypt/live/$2" status

  command -v certbot >/dev/null 2>&1 || {
    tui_error "Certbot is required for Let's Encrypt. Install certbot or choose a self-signed certificate."
    return 1
  }

  if [[ ! -s "$cert_dir/fullchain.pem" || ! -s "$cert_dir/privkey.pem" ]] || \
    ! openssl x509 -checkend 604800 -noout -in "$cert_dir/fullchain.pem" >/dev/null 2>&1; then
    xhttp_stop_port_80_services || return 1
    certbot certonly --standalone --preferred-challenges http \
      --non-interactive --agree-tos --register-unsafely-without-email \
      --keep-until-expiring -d "$domain"
    status=$?
    xhttp_restart_http_services
    if ((status != 0)); then
      tui_error "Let's Encrypt certificate generation failed. Verify DNS and inbound TCP port 80, or choose self-signed TLS."
      return 1
    fi
  fi

  if [[ ! -s "$cert_dir/fullchain.pem" || ! -s "$cert_dir/privkey.pem" ]]; then
    tui_error "Let's Encrypt completed without creating the expected certificate files."
    return 1
  fi
  install -m 0644 "$cert_dir/fullchain.pem" "$target_dir/server.crt" || return 1
  install -m 0600 "$cert_dir/privkey.pem" "$target_dir/server.key"
}

xhttp_prepare_certificate() {
  local target_dir="$1" certificate_mode="$2" sni="$3"
  if [[ "$certificate_mode" == "letsencrypt" ]]; then
    xhttp_obtain_letsencrypt_certificate "$target_dir" "$sni"
  else
    xhttp_create_selfsigned_certificate "$target_dir" "$sni"
  fi
}

# =======================================================
# XHTTP core selection. XHTTP can run on Xray-core or on
# sing-box-extended, the same way Reality does.
# =======================================================
xhttp_detect_core() {
  local saved="" version_line=""
  if [[ -f "$XHTTP_CORE_FILE" ]]; then
    saved="$(tr -d '[:space:]' <"$XHTTP_CORE_FILE")"
    if [[ "$saved" == "xray" || "$saved" == "sing-box" ]]; then
      printf '%s' "$saved"
      return 0
    fi
  fi
  # Older installs have no marker file: recognise the config shape instead.
  if [[ -s "$XHTTP_DIR/config.json" ]] &&
    jq -e '.inbounds[0].settings.clients' "$XHTTP_DIR/config.json" >/dev/null 2>&1; then
    printf 'xray'
    return 0
  fi
  if [[ -x "/usr/bin/$XHTTP_SERVICE" ]]; then
    version_line="$("/usr/bin/$XHTTP_SERVICE" version 2>/dev/null | head -n 1)"
    case "$version_line" in
      Xray\ *) printf 'xray'; return 0 ;;
      sing-box\ version\ *) printf 'sing-box'; return 0 ;;
    esac
  fi
  return 1
}

xhttp_save_core() {
  local core="$1"
  [[ "$core" == "xray" || "$core" == "sing-box" ]] || return 1
  mkdir -p "$XHTTP_DIR" || return 1
  printf '%s\n' "$core" >"$XHTTP_CORE_FILE" || return 1
  chmod 0600 "$XHTTP_CORE_FILE" 2>/dev/null || true
}

select_xhttp_core() {
  local default_core="${1:-sing-box}" default_item choice
  if [[ "$default_core" == "xray" ]]; then
    default_item="xray"
  else
    default_item="sing-box"
  fi
  choice=$(whiptail --clear --title "XHTTP Core" --default-item "$default_item" \
    --menu "Select the core for VLESS + XHTTP + TLS:" 16 76 2 \
    "xray" "Xray-core (XTLS/Xray-core)" \
    "sing-box" "sing-box-extended" \
    2>&1 >/dev/tty) || return 1
  printf '%s' "$choice"
}

xhttp_install_core() {
  local core="$1"
  case "$core" in
    xray) install_xray_core "$XHTTP_SERVICE" ;;
    sing-box) install_core "$XHTTP_SERVICE" ;;
    *) tui_error "Unknown XHTTP core: $core"; return 1 ;;
  esac
}

# Validate a candidate config with whichever core is installed. Temporary
# candidates need a .json suffix: Xray checks it even with -format=json.
xhttp_check_config() {
  local config_file="$1" core="${2:-}"
  [[ -n "$core" ]] || core="$(xhttp_detect_core 2>/dev/null)" || core="sing-box"
  case "$core" in
    xray) "/usr/bin/$XHTTP_SERVICE" run -test -format=json -c "$config_file" ;;
    *) "/usr/bin/$XHTTP_SERVICE" check -c "$config_file" ;;
  esac
}

# Users are stored differently by each core. These helpers hide that and
# always speak the neutral {name, uuid} form used by the link generator.
xhttp_list_users() {
  local config_file="$1" core="${2:-}"
  [[ -n "$core" ]] || core="$(xhttp_detect_core 2>/dev/null)" || core="sing-box"
  if [[ "$core" == "xray" ]]; then
    jq -r '.inbounds[0].settings.clients[]? | [(.email // ""), .id] | @tsv' "$config_file"
  else
    jq -r '.inbounds[0].users[]? | [.name, .uuid] | @tsv' "$config_file"
  fi
}

xhttp_users_json() {
  local config_file="$1" core="${2:-}"
  [[ -n "$core" ]] || core="$(xhttp_detect_core 2>/dev/null)" || core="sing-box"
  if [[ "$core" == "xray" ]]; then
    jq -c '[.inbounds[0].settings.clients[]? | {name: (.email // ""), uuid: .id}]' "$config_file"
  else
    jq -c '[.inbounds[0].users[]? | {name: .name, uuid: .uuid}]' "$config_file"
  fi
}

xhttp_user_count() {
  local config_file="$1" core="${2:-}"
  xhttp_list_users "$config_file" "$core" | grep -c . || true
}

xhttp_add_user_to_config() {
  local config_file="$1" name="$2" uuid="$3" core="${4:-}"
  [[ -n "$core" ]] || core="$(xhttp_detect_core 2>/dev/null)" || core="sing-box"
  if [[ "$core" == "xray" ]]; then
    jq --arg name "$name" --arg uuid "$uuid" \
      '.inbounds[0].settings.clients += [{"id":$uuid,"email":$name}]' "$config_file"
  else
    jq --arg name "$name" --arg uuid "$uuid" \
      '.inbounds[0].users += [{"name":$name,"uuid":$uuid}]' "$config_file"
  fi
}

xhttp_remove_user_from_config() {
  local config_file="$1" name="$2" core="${3:-}"
  [[ -n "$core" ]] || core="$(xhttp_detect_core 2>/dev/null)" || core="sing-box"
  if [[ "$core" == "xray" ]]; then
    jq --arg name "$name" \
      '.inbounds[0].settings.clients |= map(select((.email // "") != $name))' "$config_file"
  else
    jq --arg name "$name" \
      '.inbounds[0].users |= map(select(.name != $name))' "$config_file"
  fi
}

# Xray-core flavour of the same VLESS + XHTTP + TLS inbound.
xhttp_build_xray_config() {
  local output_file="$1" cert_path="$2" key_path="$3" users_json="$4"
  local headers="${XHTTP_HEADERS:-}"
  [[ -n "$headers" ]] || headers='{}'
  jq -n \
    --arg decryption "${XHTTP_DECRYPTION:-none}" \
    --argjson port "$XHTTP_PORT" \
    --arg sni "$XHTTP_SNI" \
    --arg host "$XHTTP_HOST" \
    --arg cert_path "$cert_path" \
    --arg key_path "$key_path" \
    --arg path "$XHTTP_PATH" \
    --argjson headers "$headers" \
    --arg padding_bytes "${XHTTP_PADDING_BYTES:-100-1000}" \
    --argjson padding_obfs "${XHTTP_PADDING_OBFS:-false}" \
    --argjson users "$users_json" \
    '{
      "log": {
        "loglevel": "none"
      },
      "inbounds": [
        {
          "tag": "vless-xhttp-in",
          "listen": "::",
          "port": $port,
          "protocol": "vless",
          "settings": {
            "clients": [$users[] | {"id": .uuid, "email": .name}],
            "decryption": $decryption
          },
          "streamSettings": {
            "network": "xhttp",
            "security": "tls",
            "tlsSettings": {
              "serverName": $sni,
              "alpn": ["h2"],
              "certificates": [
                {
                  "certificateFile": $cert_path,
                  "keyFile": $key_path
                }
              ]
            },
            "xhttpSettings": ({
              "path": $path,
              "mode": "auto",
              "headers": $headers,
              "xPaddingBytes": $padding_bytes,
              "xPaddingObfsMode": $padding_obfs,
              "noSSEHeader": false,
              "scMaxEachPostBytes": 1000000,
              "scMaxBufferedPosts": 30,
              "scStreamUpServerSecs": "20-80"
            } + (if $host == "" then {} else {"host": $host} end))
          },
          "sniffing": {
            "enabled": true,
            "destOverride": ["http", "tls", "quic"],
            "routeOnly": true
          }
        }
      ],
      "outbounds": [
        {
          "protocol": "freedom",
          "tag": "direct"
        }
      ],
      "routing": {
        "domainStrategy": "AsIs",
        "rules": []
      }
    }' >"$output_file" || return 1

  gecko_warp_apply_xray_json "$output_file"
}

xhttp_build_server_config() {
  local output_file="$1" cert_path="$2" key_path="$3" users_json="$4"
  local core="${5:-}"
  local headers="${XHTTP_HEADERS:-}"
  [[ -n "$headers" ]] || headers='{}'
  [[ -n "$core" ]] || core="$(xhttp_detect_core 2>/dev/null)" || core="sing-box"
  if [[ "$core" == "xray" ]]; then
    xhttp_build_xray_config "$output_file" "$cert_path" "$key_path" "$users_json"
    return $?
  fi
  jq -n \
    --arg decryption "${XHTTP_DECRYPTION:-none}" \
    --argjson port "$XHTTP_PORT" \
    --arg sni "$XHTTP_SNI" \
    --arg cert_path "$cert_path" \
    --arg key_path "$key_path" \
    --arg path "$XHTTP_PATH" \
    --argjson headers "$headers" \
    --arg padding_bytes "${XHTTP_PADDING_BYTES:-100-1000}" \
    --argjson padding_obfs "${XHTTP_PADDING_OBFS:-false}" \
    --argjson users "$users_json" \
    '{
      "log": {
        "disabled": true,
        "level": "error",
        "timestamp": false
      },
      "inbounds": [
        {
          "type": "vless",
          "tag": "vless-xhttp-in",
          "listen": "::",
          "listen_port": $port,
          "users": $users,
          "decryption": $decryption,
          "tls": {
            "enabled": true,
            "server_name": $sni,
            "alpn": "h2",
            "certificate_path": $cert_path,
            "key_path": $key_path
          },
          "transport": {
            "type": "xhttp",
            "mode": "auto",
            "host": "",
            "path": $path,
            "headers": $headers,
            "x_padding_bytes": $padding_bytes,
            "x_padding_obfs_mode": $padding_obfs,
            "no_sse_header": false,
            "sc_max_each_post_bytes": 1000000,
            "sc_max_buffered_posts": 30,
            "sc_stream_up_server_secs": "20-80"
          }
        }
      ],
      "outbounds": [
        {
          "type": "direct",
          "tag": "direct"
        }
      ],
      "route": {
        "rules": [
          {
            "action": "sniff"
          }
        ],
        "final": "direct",
        "auto_detect_interface": true
      }
    }' >"$output_file" || return 1

  gecko_warp_apply_singbox_json "$output_file"
}

xhttp_write_metadata() {
  local output_file="$1"
  local headers="${XHTTP_HEADERS:-}"
  [[ -n "$headers" ]] || headers='{}'
  jq -n \
    --arg encryption "${XHTTP_ENCRYPTION:-none}" \
    --arg encryption_mode "${XHTTP_ENCRYPTION_MODE:-none}" \
    --arg address "$XHTTP_ADDRESS" \
    --argjson port "$XHTTP_PORT" \
    --arg sni "$XHTTP_SNI" \
    --arg host "$XHTTP_HOST" \
    --arg path "$XHTTP_PATH" \
    --arg mode "$XHTTP_MODE" \
    --argjson headers "$headers" \
    --arg padding_bytes "${XHTTP_PADDING_BYTES:-100-1000}" \
    --argjson padding_obfs "${XHTTP_PADDING_OBFS:-false}" \
    --arg fingerprint "$XHTTP_FINGERPRINT" \
    --argjson insecure "$XHTTP_INSECURE" \
    --arg certificate_mode "$XHTTP_TLS_MODE" \
    '{
      "encryption": $encryption,
      "vless_encryption_mode": $encryption_mode,
      "address": $address,
      "port": $port,
      "sni": $sni,
      "host": $host,
      "path": $path,
      "mode": $mode,
      "headers": $headers,
      "x_padding_bytes": $padding_bytes,
      "x_padding_obfs_mode": $padding_obfs,
      "fingerprint": $fingerprint,
      "insecure": $insecure,
      "certificate_mode": $certificate_mode
    }' >"$output_file"
}

# Pin the leaf certificate actually configured for this XHTTP instance.
# Read the active path each time, including Let's Encrypt renewal symlinks.
xhttp_certificate_pin() {
  local config_file="$1" cert_path fingerprint
  cert_path="$(jq -er '.inbounds[0].streamSettings.tlsSettings.certificates[0].certificateFile // .inbounds[0].tls.certificate_path // empty' "$config_file" 2>/dev/null)" || {
    echo "Could not find this XHTTP config's TLS certificate path." >&2
    return 1
  }
  [[ "$cert_path" == /* ]] || cert_path="$(dirname "$config_file")/$cert_path"
  fingerprint="$(openssl x509 -in "$cert_path" -noout -fingerprint -sha256 2>/dev/null)" || {
    echo "Could not read this XHTTP config's TLS certificate for pcs." >&2
    return 1
  }
  fingerprint="${fingerprint#*=}"
  fingerprint="${fingerprint//:/}"
  fingerprint="${fingerprint,,}"
  [[ "$fingerprint" =~ ^[0-9a-f]{64}$ ]] || {
    echo "Invalid XHTTP certificate SHA-256 fingerprint." >&2
    return 1
  }
  printf '%s\n' "$fingerprint"
}

xhttp_build_link() {
  local metadata_file="$1" uuid="$2" name="$3" pcs="${4:-}"
  local address port sni host path mode fingerprint insecure authority query encryption extra

  [[ -n "$pcs" ]] || pcs="$(xhttp_certificate_pin "$(dirname "$metadata_file")/config.json")" || return 1
  [[ "$pcs" =~ ^[0-9a-f]{64}$ ]] || return 1

  address="$(jq -r '.address' "$metadata_file")"
  port="$(jq -r '.port' "$metadata_file")"
  sni="$(jq -r '.sni' "$metadata_file")"
  host="$(jq -r '.host // ""' "$metadata_file")"
  path="$(jq -r '.path' "$metadata_file")"
  mode="$(jq -r '.mode' "$metadata_file")"
  fingerprint="$(jq -r '.fingerprint' "$metadata_file")"
  insecure="$(jq -r '.insecure // false' "$metadata_file")"
  # Share canonical Xray-style extra with either core; sing-box's snake_case
  # transport keys stay internal to its generated server configuration.
  extra="$(jq -c '{
    headers: (.headers // {}),
    mode: (.mode // "auto"),
    xPaddingBytes: (.x_padding_bytes // "100-1000"),
    xPaddingObfsMode: (.x_padding_obfs_mode // false)
  }' "$metadata_file")" || return 1

  if [[ "$address" == *:* ]]; then
    authority="[$address]"
  else
    authority="$address"
  fi

  encryption="$(jq -r '.encryption // "none"' "$metadata_file")"
  query="encryption=$(xhttp_urlencode "$encryption")&security=tls&sni=$(xhttp_urlencode "$sni")&fp=$(xhttp_urlencode "$fingerprint")&pcs=$(xhttp_urlencode "$pcs")"
  if [[ "$insecure" == "true" ]]; then
    query+="&insecure=1&allowInsecure=1"
  fi
  query+="&type=xhttp"
  if [[ -n "$host" ]]; then
    query+="&host=$(xhttp_urlencode "$host")"
  fi
  query+="&path=$(xhttp_urlencode "$path")&mode=$(xhttp_urlencode "$mode")"
  query+="&extra=$(xhttp_urlencode "$extra")"

  printf 'vless://%s@%s:%s?%s#%s' \
    "$uuid" "$authority" "$port" "$query" "$(xhttp_urlencode "$name")"
}

xhttp_write_links() {
  local config_file="${1:-$XHTTP_DIR/config.json}"
  local metadata_file="${2:-$XHTTP_DIR/client.json}"
  local name uuid link pcs

  [[ -f "$config_file" && -f "$metadata_file" ]] || return 1
  pcs="$(xhttp_certificate_pin "$config_file")" || return 1
  : >"$XHTTP_DIR/user-config.txt"
  while IFS=$'\t' read -r name uuid; do
    [[ -n "$name" && -n "$uuid" ]] || continue
    link="$(xhttp_build_link "$metadata_file" "$uuid" "$name-XHTTP" "$pcs")" || return 1
    printf '%s\n' "$link" >>"$XHTTP_DIR/user-config.txt"
  done < <(xhttp_list_users "$config_file")

  xhttp_build_link "$metadata_file" "UUID" "NAME-XHTTP" "$pcs" >"$XHTTP_DIR/config.txt"
  printf '\n' >>"$XHTTP_DIR/config.txt"
}

xhttp_write_service() {
  local core="${1:-}" description documentation
  [[ -n "$core" ]] || core="$(xhttp_detect_core 2>/dev/null)" || core="sing-box"
  if [[ "$core" == "xray" ]]; then
    description="VLESS XHTTP TLS (Xray-core)"
    documentation="https://github.com/XTLS/Xray-core"
  else
    description="VLESS XHTTP TLS (sing-box-extended)"
    documentation="https://github.com/shtorm-7/sing-box-extended"
  fi
  cat >"/etc/systemd/system/${XHTTP_SERVICE}.service" <<EOF_XHTTP_SERVICE
[Unit]
Description=$description
Documentation=$documentation
After=network-online.target nss-lookup.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/usr/bin/$XHTTP_SERVICE run -c $XHTTP_DIR/config.json
StandardOutput=null
StandardError=null
Restart=on-failure
RestartSec=5s
LimitNOFILE=infinity

[Install]
WantedBy=multi-user.target
EOF_XHTTP_SERVICE
}

# Disable XHTTP logging for existing installations as well as new configs.
# Both the sing-box logger and the service stdout/stderr are silenced. Any
# failed migration restores the previous config and unit before returning.
xhttp_disable_logging() {
  local config_file="$XHTTP_DIR/config.json"
  local service_file="/etc/systemd/system/${XHTTP_SERVICE}.service"
  local candidate backup_dir config_changed="false" service_changed="false"
  local was_active="false" had_service="false" core

  [[ -s "$config_file" ]] || return 0
  [[ -x "/usr/bin/$XHTTP_SERVICE" ]] || return 0
  command -v jq >/dev/null 2>&1 || return 1

  candidate="$(mktemp --suffix=.json /tmp/xhttp-no-log.XXXXXX)" || return 1
  core="$(xhttp_detect_core 2>/dev/null)" || core="sing-box"
  if [[ "$core" == "xray" ]]; then
    jq '.log = {loglevel: "none"}' "$config_file" >"$candidate" || {
      rm -f "$candidate"
      return 1
    }
  elif ! jq '.log = ((.log // {}) + {disabled: true, level: "error", timestamp: false})' \
    "$config_file" >"$candidate"; then
    rm -f "$candidate"
    return 1
  fi
  if ! cmp -s "$candidate" "$config_file"; then
    config_changed="true"
    if ! xhttp_check_config "$candidate" "$core" >/dev/null 2>&1; then
      rm -f "$candidate"
      return 1
    fi
  fi
  if [[ ! -f "$service_file" ]] ||
    ! grep -Fxq 'StandardOutput=null' "$service_file" ||
    ! grep -Fxq 'StandardError=null' "$service_file"; then
    service_changed="true"
  fi
  if [[ "$config_changed" != "true" && "$service_changed" != "true" ]]; then
    rm -f "$candidate"
    return 0
  fi

  backup_dir="$(mktemp -d /tmp/xhttp-no-log-backup.XXXXXX)" || {
    rm -f "$candidate"
    return 1
  }
  cp -a "$config_file" "$backup_dir/config.json" || {
    rm -f "$candidate"
    rm -rf "$backup_dir"
    return 1
  }
  if [[ -f "$service_file" ]]; then
    had_service="true"
    if ! cp -a "$service_file" "$backup_dir/service"; then
      rm -f "$candidate"
      rm -rf "$backup_dir"
      return 1
    fi
  fi
  systemctl is-active --quiet "$XHTTP_SERVICE" && was_active="true"

  if [[ "$config_changed" == "true" ]] &&
    ! install -m 0644 "$candidate" "$config_file"; then
    rm -f "$candidate"
    rm -rf "$backup_dir"
    return 1
  fi
  if [[ "$service_changed" == "true" ]] &&
    (! xhttp_write_service || ! systemctl daemon-reload); then
    cp -a "$backup_dir/config.json" "$config_file"
    if [[ "$had_service" == "true" ]]; then
      cp -a "$backup_dir/service" "$service_file"
    else
      rm -f "$service_file"
    fi
    systemctl daemon-reload >/dev/null 2>&1 || true
    rm -f "$candidate"
    rm -rf "$backup_dir"
    return 1
  fi
  if [[ "$was_active" == "true" ]] && ! systemctl restart "$XHTTP_SERVICE"; then
    cp -a "$backup_dir/config.json" "$config_file"
    if [[ "$had_service" == "true" ]]; then
      cp -a "$backup_dir/service" "$service_file"
    else
      rm -f "$service_file"
    fi
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl restart "$XHTTP_SERVICE" >/dev/null 2>&1 || true
    rm -f "$candidate"
    rm -rf "$backup_dir"
    return 1
  fi

  rm -f "$candidate"
  rm -rf "$backup_dir"
}

xhttp_show_config() {
  local metadata_file="$XHTTP_DIR/client.json" link index=0
  if [[ ! -f "$XHTTP_DIR/config.json" || ! -f "$metadata_file" ]]; then
    whiptail --msgbox "XHTTP is not installed yet." 10 45
    clear
    return
  fi

  xhttp_write_links || {
    tui_error "Could not regenerate XHTTP user links."
    return 1
  }

  clear
  echo "Config: ${XHTTP_INSTANCE_ID:-default} | Service: $XHTTP_SERVICE"
  echo "VLESS + XHTTP + TLS  [core: $(xhttp_detect_core 2>/dev/null || echo unknown)]"
  echo "Address : $(jq -r '.address' "$metadata_file"):$(jq -r '.port' "$metadata_file")"
  echo "SNI     : $(jq -r '.sni' "$metadata_file")"
  echo "Host    : $(jq -r 'if .host == "" then "(omitted)" else .host end' "$metadata_file")"
  echo "Path    : $(jq -r '.path' "$metadata_file")"
  echo "Mode    : $(jq -r '.mode' "$metadata_file") (server: auto)"
  echo "VLESS Enc: $(reality_encryption_label "$(jq -r '.vless_encryption_mode // "none"' "$metadata_file")")"
  echo
  while IFS= read -r link; do
    [[ -n "$link" ]] || continue
    ((index += 1))
    echo "[$index] $link"
    echo
  done <"$XHTTP_DIR/user-config.txt"
  echo -e "\e[31mPress Enter to return\e[0m"
  read -r
  clear
}

configure_xhttp_tui() {
  local operation="$1" stage_dir backup_dir="" service_backup=""
  local users_json uuid check_log final_config old_installed="false"
  local final_cert_path final_key_path user_port core previous_core="" final_status

  if [[ "$operation" == "install" && -f "$XHTTP_DIR/config.json" ]]; then
    whiptail --msgbox "XHTTP is already installed." 10 45
    clear
    return
  fi
  if [[ "$operation" == "modify" && ! -f "$XHTTP_DIR/config.json" ]]; then
    whiptail --msgbox "XHTTP is not installed yet." 10 45
    clear
    return
  fi

  xhttp_collect_settings "$XHTTP_DIR/client.json" || return 0
  previous_core="$(xhttp_detect_core 2>/dev/null)" || previous_core=""
  core="$(select_xhttp_core "${previous_core:-sing-box}")" || return 0
  xhttp_install_core "$core" || return 1
  xhttp_collect_encryption_settings "$core" "$XHTTP_DIR/client.json" || return 0

  stage_dir="$(mktemp -d /tmp/xhttp-stage.XXXXXX)" || {
    tui_error "Could not create the XHTTP staging directory."
    return 1
  }

  if [[ "$operation" == "modify" ]]; then
    users_json="$(xhttp_users_json "$XHTTP_DIR/config.json" "${previous_core:-sing-box}")"
    old_installed="true"
  else
    uuid="$(cat /proc/sys/kernel/random/uuid)"
    users_json="$(jq -nc --arg uuid "$uuid" '[{"name":"default","uuid":$uuid}]')"
  fi
  if [[ -z "$users_json" || "$users_json" == "null" ]]; then
    rm -rf "$stage_dir"
    tui_error "Could not read the XHTTP users."
    return 1
  fi

  if ! xhttp_prepare_certificate "$stage_dir" "$XHTTP_TLS_MODE" "$XHTTP_SNI"; then
    rm -rf "$stage_dir"
    return 1
  fi
  if ! xhttp_build_server_config "$stage_dir/config.json" \
    "$stage_dir/server.crt" "$stage_dir/server.key" "$users_json" "$core"; then
    rm -rf "$stage_dir"
    tui_error "Could not build the XHTTP server configuration."
    return 1
  fi
  if ! xhttp_write_metadata "$stage_dir/client.json"; then
    rm -rf "$stage_dir"
    tui_error "Could not build the XHTTP client metadata."
    return 1
  fi

  check_log="$(mktemp /tmp/xhttp-check.XXXXXX)" || {
    rm -rf "$stage_dir"
    return 1
  }
  if ! xhttp_check_config "$stage_dir/config.json" "$core" >"$check_log" 2>&1; then
    sed -i $'s/\033\\[[0-9;]*m//g' "$check_log" 2>/dev/null || true
    whiptail --title "XHTTP config error" --textbox "$check_log" 22 78
    rm -f "$check_log"
    rm -rf "$stage_dir"
    return 1
  fi
  rm -f "$check_log"

  final_config="$stage_dir/final-config.json"
  if [[ "$XHTTP_TLS_MODE" == "letsencrypt" ]]; then
    final_cert_path="/etc/letsencrypt/live/$XHTTP_SNI/fullchain.pem"
    final_key_path="/etc/letsencrypt/live/$XHTTP_SNI/privkey.pem"
  else
    final_cert_path="$XHTTP_DIR/server.crt"
    final_key_path="$XHTTP_DIR/server.key"
  fi
  if [[ "$core" == "xray" ]]; then
    jq --arg cert_path "$final_cert_path" --arg key_path "$final_key_path" \
      '.inbounds[0].streamSettings.tlsSettings.certificates =
         [{"certificateFile": $cert_path, "keyFile": $key_path}]' \
      "$stage_dir/config.json" >"$final_config"
  else
    jq --arg cert_path "$final_cert_path" --arg key_path "$final_key_path" \
      '.inbounds[0].tls.certificate_path = $cert_path |
       .inbounds[0].tls.key_path = $key_path' \
      "$stage_dir/config.json" >"$final_config"
  fi
  final_status=$?
  if ((final_status != 0)); then
    rm -rf "$stage_dir"
    tui_error "Could not finalize the XHTTP certificate paths."
    return 1
  fi

  if [[ -d "$XHTTP_DIR" ]]; then
    backup_dir="$(mktemp -d /tmp/xhttp-backup.XXXXXX)" || {
      rm -rf "$stage_dir"
      return 1
    }
    cp -a "$XHTTP_DIR/." "$backup_dir/"
  fi
  if [[ -f "/etc/systemd/system/${XHTTP_SERVICE}.service" ]]; then
    service_backup="$(mktemp /tmp/xhttp-service.XXXXXX)"
    cp -a "/etc/systemd/system/${XHTTP_SERVICE}.service" "$service_backup"
  fi

  systemctl stop "$XHTTP_SERVICE" >/dev/null 2>&1 || true
  mkdir -p "$XHTTP_DIR"
  install -m 0600 "$final_config" "$XHTTP_DIR/config.json"
  install -m 0600 "$stage_dir/client.json" "$XHTTP_DIR/client.json"
  install -m 0644 "$stage_dir/server.crt" "$XHTTP_DIR/server.crt"
  install -m 0600 "$stage_dir/server.key" "$XHTTP_DIR/server.key"
  xhttp_save_core "$core"
  xhttp_write_service "$core"
  systemctl daemon-reload

  user_port="$XHTTP_PORT"
  set_ufw tcp
  if ! systemctl enable --now "$XHTTP_SERVICE"; then
    systemctl stop "$XHTTP_SERVICE" >/dev/null 2>&1 || true
    systemctl disable "$XHTTP_SERVICE" >/dev/null 2>&1 || true
    if [[ -n "$backup_dir" ]]; then
      rm -rf "$XHTTP_DIR"
      mkdir -p "$XHTTP_DIR"
      cp -a "$backup_dir/." "$XHTTP_DIR/"
    else
      rm -rf "$XHTTP_DIR"
    fi
    if [[ -n "$service_backup" ]]; then
      cp -a "$service_backup" "/etc/systemd/system/${XHTTP_SERVICE}.service"
    else
      rm -f "/etc/systemd/system/${XHTTP_SERVICE}.service"
    fi
    systemctl daemon-reload
    [[ "$old_installed" == "true" ]] && systemctl start "$XHTTP_SERVICE" >/dev/null 2>&1 || true
    rm -rf "$stage_dir"
    [[ -n "$backup_dir" ]] && rm -rf "$backup_dir"
    [[ -n "$service_backup" ]] && rm -f "$service_backup"
    tui_error "XHTTP configuration was valid, but the service could not start. The previous installation was restored."
    return 1
  fi

  xhttp_update_restart_schedule || echo "Could not update this config's restart schedule."
  xhttp_write_links

  rm -rf "$stage_dir"
  [[ -n "$backup_dir" ]] && rm -rf "$backup_dir"
  [[ -n "$service_backup" ]] && rm -f "$service_backup"
  if [[ "$operation" == "modify" ]]; then
    echo "XHTTP configuration modified successfully."
  else
    echo "XHTTP installed successfully."
  fi
  xhttp_show_config
}

install_xhttp() {
  configure_xhttp_tui install
}

modify_xhttp_config() {
  configure_xhttp_tui modify
}

xhttp_commit_user_config() {
  local candidate="$1" backup restart_status=0 was_active="false"
  backup="$(mktemp /tmp/xhttp-config-backup.XXXXXX)" || return 1
  cp -a "$XHTTP_DIR/config.json" "$backup"
  systemctl is-active --quiet "$XHTTP_SERVICE" && was_active="true"
  install -m 0600 "$candidate" "$XHTTP_DIR/config.json"
  if [[ "$was_active" == "true" ]]; then
    systemctl restart "$XHTTP_SERVICE"
    restart_status=$?
  fi
  if ((restart_status != 0)) || ! xhttp_write_links; then
    cp -a "$backup" "$XHTTP_DIR/config.json"
    [[ "$was_active" == "true" ]] && systemctl restart "$XHTTP_SERVICE" >/dev/null 2>&1 || true
    xhttp_write_links >/dev/null 2>&1 || true
    rm -f "$backup"
    return 1
  fi
  rm -f "$backup"
}

add_xhttp_user() {
  local name uuid candidate check_log core
  if [[ ! -f "$XHTTP_DIR/config.json" ]]; then
    whiptail --msgbox "XHTTP is not installed yet." 10 45
    clear
    return
  fi

  name=$(whiptail --inputbox "User name (A-Z, 0-9, '.', '_' or '-'):" 10 60 2>&1 >/dev/tty) || return
  if ! xhttp_valid_user_name "$name"; then
    tui_error "Invalid name. Use 1-32 ASCII letters, numbers, '.', '_' or '-'."
    return 1
  fi
  core="$(xhttp_detect_core 2>/dev/null)" || core="sing-box"
  if xhttp_list_users "$XHTTP_DIR/config.json" "$core" | cut -f1 | grep -qxF "$name"; then
    tui_error "An XHTTP user with this name already exists."
    return 1
  fi

  uuid="$(cat /proc/sys/kernel/random/uuid)"
  candidate="$(mktemp --suffix=.json /tmp/xhttp-user.XXXXXX)" || return 1
  if ! xhttp_add_user_to_config "$XHTTP_DIR/config.json" "$name" "$uuid" "$core" \
    >"$candidate"; then
    rm -f "$candidate"
    tui_error "Could not add the XHTTP user."
    return 1
  fi

  check_log="$(mktemp /tmp/xhttp-check.XXXXXX)" || {
    rm -f "$candidate"
    return 1
  }
  if ! xhttp_check_config "$candidate" >"$check_log" 2>&1; then
    sed -i $'s/\033\\[[0-9;]*m//g' "$check_log" 2>/dev/null || true
    whiptail --title "XHTTP config error" --textbox "$check_log" 22 78
    rm -f "$check_log" "$candidate"
    return 1
  fi
  rm -f "$check_log"

  if ! xhttp_commit_user_config "$candidate"; then
    rm -f "$candidate"
    tui_error "The XHTTP service rejected the new user; the previous config was restored."
    return 1
  fi
  rm -f "$candidate"
  whiptail --msgbox "XHTTP user '$name' added successfully." 10 55
  xhttp_show_config
}

remove_xhttp_user() {
  local count choice candidate check_log core
  local name uuid
  local -a menu_items=()

  if [[ ! -f "$XHTTP_DIR/config.json" ]]; then
    whiptail --msgbox "XHTTP is not installed yet." 10 45
    clear
    return
  fi
  core="$(xhttp_detect_core 2>/dev/null)" || core="sing-box"
  count="$(xhttp_user_count "$XHTTP_DIR/config.json" "$core")"
  if ((count <= 1)); then
    whiptail --msgbox "The last XHTTP user cannot be removed." 10 50
    return
  fi

  while IFS=$'\t' read -r name uuid; do
    menu_items+=("$name" "$uuid")
  done < <(xhttp_list_users "$XHTTP_DIR/config.json" "$core")
  choice=$(whiptail --clear --title "Remove XHTTP User" \
    --menu "Select the user to remove:" 20 78 10 \
    "${menu_items[@]}" 2>&1 >/dev/tty) || return

  candidate="$(mktemp --suffix=.json /tmp/xhttp-user.XXXXXX)" || return 1
  if ! xhttp_remove_user_from_config "$XHTTP_DIR/config.json" "$choice" "$core" \
    >"$candidate"; then
    rm -f "$candidate"
    tui_error "Could not remove the XHTTP user."
    return 1
  fi

  check_log="$(mktemp /tmp/xhttp-check.XXXXXX)" || {
    rm -f "$candidate"
    return 1
  }
  if ! xhttp_check_config "$candidate" >"$check_log" 2>&1; then
    sed -i $'s/\033\\[[0-9;]*m//g' "$check_log" 2>/dev/null || true
    whiptail --title "XHTTP config error" --textbox "$check_log" 22 78
    rm -f "$check_log" "$candidate"
    return 1
  fi
  rm -f "$check_log"

  if ! xhttp_commit_user_config "$candidate"; then
    rm -f "$candidate"
    tui_error "The XHTTP service rejected the change; the previous config was restored."
    return 1
  fi
  rm -f "$candidate"
  whiptail --msgbox "XHTTP user '$choice' removed successfully." 10 55
  clear
}

update_xhttp_core() {
  local check_log core
  if [[ ! -f "$XHTTP_DIR/config.json" ]]; then
    whiptail --msgbox "XHTTP is not installed yet." 10 45
    return
  fi
  core="$(xhttp_detect_core 2>/dev/null)" || core="sing-box"
  xhttp_install_core "$core" || return 1
  check_log="$(mktemp /tmp/xhttp-check.XXXXXX)" || return 1
  if ! xhttp_check_config "$XHTTP_DIR/config.json" "$core" >"$check_log" 2>&1; then
    sed -i $'s/\033\\[[0-9;]*m//g' "$check_log" 2>/dev/null || true
    whiptail --title "XHTTP config error" --textbox "$check_log" 22 78
    rm -f "$check_log"
    return 1
  fi
  rm -f "$check_log"
  if systemctl restart "$XHTTP_SERVICE"; then
    whiptail --msgbox "The XHTTP $core core was updated successfully." 10 60
  else
    tui_error "The XHTTP core was updated, but its service could not restart."
    return 1
  fi
}

uninstall_xhttp() {
  local crontab_file
  if ! whiptail --title "Uninstall XHTTP" --yesno \
    "Remove only config '${XHTTP_INSTANCE_ID:-default}', its users, certificates and links?" 12 68; then
    return
  fi
  systemctl disable --now "$XHTTP_SERVICE" >/dev/null 2>&1 || true
  rm -f "/usr/bin/$XHTTP_SERVICE"
  rm -rf "$XHTTP_DIR"
  rm -f "/etc/systemd/system/${XHTTP_SERVICE}.service"
  crontab_file="$(mktemp /tmp/xhttp-crontab.XXXXXX)" || crontab_file=""
  if [[ -n "$crontab_file" ]] && crontab -l >"$crontab_file" 2>/dev/null; then
    awk -v service="$XHTTP_SERVICE" '$0 !~ ("systemctl (try-)?restart " service "([[:space:]]|$)")' "$crontab_file" | crontab -
  fi
  [[ -n "$crontab_file" ]] && rm -f "$crontab_file"
  systemctl daemon-reload
  whiptail --msgbox "XHTTP uninstalled successfully. Let's Encrypt account data was kept." 10 70
  clear
}

# Keep the upstream WS screens and link format, while making its certificate
# path independent of the destructive upstream get_ssl/check_dep helpers.
gecko_ws_lock() {
  exec 9>"$GECKO_WS_LOCK_FILE" && flock -n 9 && return 0
  tui_error "Another WebSocket operation is in progress."
  return 1
}

gecko_ws_detect_core() {
  if [[ -f "$GECKO_WS_UNIT_FILE.d/60-gecko-ws-core.conf" ]]; then
    printf 'xray'
  else
    printf 'sing-box'
  fi
}

# config.json stays authoritative for both cores, including the upstream user
# and WARP menus. Xray renders its own configuration at every service start.
gecko_ws_write_xray_filter() {
  cat <<'JQ_WS_XRAY'
def list: if . == null then [] elif type == "array" then . else [.] end;
def only($keys; $where):
  (keys_unsorted - $keys) as $extra
  | if $extra == [] then . else error("Unsupported \($where) fields: \($extra | join(", "))") end;
def endpoint:
  (.server | if contains(":") and (startswith("[") | not) then "[" + . + "]" else . end)
  + ":" + (.server_port | tostring);
def outbound:
  {tag: (.tag // .type)} + (
    if .type == "direct" then
      only(["type", "tag"]; "direct outbound") | {protocol: "freedom"}
    elif .type == "block" then
      {protocol: "blackhole"}
    elif .type == "wireguard" then
      only(["type", "tag", "server", "server_port", "local_address", "private_key",
            "peer_public_key", "pre_shared_key", "reserved", "mtu", "system_interface"]; "WARP outbound")
      | {protocol: "wireguard", settings: {
          secretKey: .private_key, address: (.local_address | list), noKernelTun: (.system_interface != true),
          mtu: (.mtu // 1408), reserved: (.reserved // [0, 0, 0]),
          peers: [{endpoint: endpoint, publicKey: .peer_public_key,
                   allowedIPs: ["0.0.0.0/0", "::/0"]}
                  + if (.pre_shared_key // "") != "" then {preSharedKey: .pre_shared_key} else {} end]
        }}
    else error("Unsupported WebSocket outbound type: \(.type)") end
  );
def geo($sets):
  . as $tag | $sets[$tag] as $set
  | if $set.type == "remote" and $set.format == "binary"
      and $set.url == ("https://raw.githubusercontent.com/Chocolate4U/Iran-sing-box-rules/rule-set/" + $tag + ".srs")
      and ($tag | test("^geo(site|ip)-[a-z0-9-]+$"))
    then sub("^(?<kind>geosite|geoip)-"; "\(.kind):")
    else error("Unsupported WebSocket rule set: \($tag)") end;
def routing($sets):
  if .action == "sniff" then only(["action"]; "sniff rule") | empty
  else
    only(["action", "outbound", "inbound", "network", "rule_set",
          "domain", "domain_suffix", "domain_keyword", "domain_regex", "ip_cidr"]; "routing rule")
    | if .action != null and .action != "route" and .action != "reject"
      then error("Unsupported WebSocket routing action: \(.action)") else . end
    | . as $rule
    | (if .action == "reject" or .outbound == "block" then "gecko-ws-reject"
       else .outbound // error("Missing outbound in WebSocket routing rule") end) as $out
    | ({type: "field", outboundTag: $out, network: (if .network == null then "tcp,udp" else .network | list | join(",") end)}
      + (if $rule.inbound then {inboundTag: ($rule.inbound | list)} else {} end)) as $base
    | [($rule.rule_set | list | .[] | geo($sets))] as $geo
    | ([($rule.domain | list | .[] | "full:" + .), ($rule.domain_suffix | list | .[] | "domain:" + .),
        ($rule.domain_keyword | list | .[] | "plain:" + .), ($rule.domain_regex | list | .[] | "regexp:" + .)]
       + ($geo | map(select(startswith("geosite:"))))) as $domains
    | (($rule.ip_cidr | list) + ($geo | map(select(startswith("geoip:"))))) as $ips
    | if ($domains + $ips) == [] then $base
      else (if $domains != [] then $base + {domain: $domains} else empty end),
           (if $ips != [] then $base + {ip: $ips} else empty end)
      end
  end;

only(["log", "inbounds", "outbounds", "route", "experimental"]; "configuration")
| (.inbounds[0] | only(["type", "tag", "listen", "listen_port", "users", "tls", "transport",
                        "multiplex", "sniff", "sniff_override_destination"]; "inbound")) as $in
| ($in.tls | only(["enabled", "server_name", "alpn", "certificate_path", "key_path",
                   "min_version", "max_version"]; "TLS")) as $tls
| ($in.transport | only(["type", "path", "headers", "max_early_data", "early_data_header_name"]; "WebSocket")) as $ws
| if (.inbounds | length) != 1 or $in.type != "vless" or $ws.type != "ws" or $tls.enabled != true
  then error("Expected one VLESS WebSocket TLS inbound") else . end
| if ($ws.headers // {}) != {} or ($ws.max_early_data // 0) != 0
  then error("Custom WebSocket response headers or early data require sing-box") else . end
| if $in.multiplex.padding == true or $in.multiplex.brutal.enabled == true
  then error("WebSocket multiplex padding or TCP Brutal require sing-box") else . end
| ($in.tag // "vless-in") as $tag
| ((.route // {}) | only(["rules", "rule_set", "final"]; "routing")) as $route
| ([$route.rule_set[]? | {key: .tag, value: .}] | from_entries) as $sets
| ([($route.rules // [])[] | routing($sets)]
   + if ($route.final // "") != "" then [{type: "field", network: "tcp,udp", outboundTag: $route.final}]
     else [] end) as $rules
| (.outbounds | map(outbound)) as $outbounds
| ($outbounds + if any($rules[]; .outboundTag == "gecko-ws-reject") then
    [{tag: "gecko-ws-reject", protocol: "blackhole"}] else [] end) as $targets
| if $outbounds == [] or any($rules[]; .outboundTag as $out | all($targets[]; .tag != $out)) then
    error("Missing outbound for WebSocket routing")
  else . end
| {
    log: {loglevel: (if .log.disabled then "none" else
      (.log.level // "info") | if . == "warn" then "warning" elif . == "trace" then "debug"
      elif . == "fatal" or . == "panic" then "error" else . end end)},
    inbounds: [{
      tag: $tag, protocol: "vless", port: $in.listen_port, listen: ($in.listen // "::"),
      settings: {decryption: "none", clients: [$in.users[] |
        only(["name", "uuid", "flow"]; "VLESS user")
        | if (.flow // "") != "" then error("VLESS flow requires a compatible transport") else
            {email: (.name // ""), id: .uuid} end]},
      streamSettings: {
        network: "ws", security: "tls", wsSettings: {path: ($ws.path // "/")},
        tlsSettings: ({
          serverName: ($tls.server_name // ""), alpn: (($tls.alpn // ["http/1.1"]) | list),
          certificates: [{certificateFile: $tls.certificate_path, keyFile: $tls.key_path}]
        } + (if $tls.min_version then {minVersion: $tls.min_version} else {} end)
          + (if $tls.max_version then {maxVersion: $tls.max_version} else {} end))
      },
      sniffing: {
        enabled: ($in.sniff == true or any($route.rules[]?; .action == "sniff")),
        destOverride: ["http", "tls", "quic"],
        routeOnly: ($in.sniff == true and $in.sniff_override_destination != true)
      }
    }],
    outbounds: $targets,
    routing: {domainStrategy: "AsIs", rules: $rules}
  }
JQ_WS_XRAY
}

gecko_ws_check_core_config() {
  local core="$1" config="$2" rendered="$3" core_dir="$4"
  if [[ "$core" == xray ]]; then
    jq -e -f "$core_dir/config.jq" "$config" >"$rendered" &&
      XRAY_LOCATION_ASSET="$core_dir" "$core_dir/WS" run -test -format=json -c "$rendered"
  else
    "$GECKO_WS_BINARY" check -c "$config"
  fi
}

gecko_ws_wait_listener() {
  local port="$1" pid attempt
  for ((attempt = 0; attempt < 10; attempt++)); do
    pid="$(systemctl show --property=MainPID --value WS.service)" || return 1
    if [[ "$pid" =~ ^[1-9][0-9]*$ ]] &&
      ss -H -ltnp "sport = :$port" | grep -Fq "pid=$pid,"; then
      systemctl is-active --quiet WS.service && return 0
    fi
    sleep 0.5
  done
  return 1
}

gecko_ws_apply_core() (
  local target="$1" current work port asset was_active=false changed=false committed=false
  local config="$GECKO_WS_DIR/config.json" core_dir="$GECKO_WS_DIR/xray"
  local dropin_dir="$GECKO_WS_UNIT_FILE.d" dropin="$GECKO_WS_UNIT_FILE.d/60-gecko-ws-core.conf"
  umask 077
  gecko_ws_lock || return 1
  [[ -s "$config" && -f "$GECKO_WS_UNIT_FILE" ]] || { tui_error "WebSocket is not installed yet."; return 1; }
  [[ "$target" == xray || "$target" == sing-box ]] || return 1
  current="$(gecko_ws_detect_core)"
  [[ "$current" != "$target" ]] || return 0
  port="$(jq -er '.inbounds[0].listen_port | numbers | select(. == floor and . > 0 and . < 65536)' "$config")" || return 1
  work="$(mktemp -d "$GECKO_WS_DIR/.core-switch.XXXXXX")" || return 1

  gecko_ws_finish_switch() {
    local status="$1" restored=true
    trap - EXIT INT TERM
    if [[ "$changed" == true && "$committed" != true ]]; then
      if [[ "$target" == xray ]]; then
        rm -f "$dropin" || restored=false
        [[ -d "$work/xray" ]] || rm -rf "$core_dir" || restored=false
        [[ ! -d "$work/old-xray" ]] || mv "$work/old-xray" "$core_dir" || restored=false
      else
        install -m 0644 "$work/old-dropin" "$dropin" || restored=false
      fi
      systemctl daemon-reload || restored=false
      if [[ "$was_active" == true ]]; then
        systemctl restart WS.service && gecko_ws_wait_listener "$port" || restored=false
      fi
      if [[ "$restored" == true ]]; then
        tui_error "WebSocket failed to start with the selected core. The previous core was restored."
      else
        tui_error "WebSocket core rollback failed. Recovery files are in $work."
        exit 1
      fi
    fi
    rm -rf "$work"
    exit "$status"
  }
  trap 'gecko_ws_finish_switch "$?"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  cp -a "$config" "$work/source.json" || return 1
  if [[ "$target" == xray ]]; then
    mkdir "$work/xray" || return 1
    gecko_ws_write_xray_filter >"$work/xray/config.jq" || return 1
    if ! jq -e -f "$work/xray/config.jq" "$work/source.json" >"$work/xray.json"; then
      tui_error "Xray cannot translate this WebSocket configuration. See the error above."
      return 1
    fi
    install_xray_core WS "$work/xray/WS" || return 1
    if jq -e 'any(.route.rules[]?; ((.rule_set // []) | length) > 0)' "$work/source.json" >/dev/null; then
      # The upstream .srs rules have Xray assets from the same publisher.
      for asset in geosite.dat geoip.dat; do
        curl -fsSL --retry 3 --connect-timeout 15 --max-time 120 \
          -o "$work/xray/$asset" \
          "https://raw.githubusercontent.com/Chocolate4U/Iran-v2ray-rules/release/$asset" || {
          tui_error "Could not download $asset for WebSocket routing."; return 1
        }
      done
    fi
    if ! XRAY_LOCATION_ASSET="$work/xray" "$work/xray/WS" run -test -format=json -c "$work/xray.json"; then
      tui_error "Xray rejected the WebSocket configuration."; return 1
    fi
    cat >"$work/dropin" <<EOF_WS_XRAY
[Service]
ExecStartPre=/bin/sh -ec 'umask 077; jq -e -f "$core_dir/config.jq" "$config" >"$core_dir/config.json"'
ExecStart=
ExecStart=$core_dir/WS run -format=json -c $core_dir/config.json
ExecReload=
Environment=XRAY_LOCATION_ASSET=$core_dir
EOF_WS_XRAY
  else
    [[ -x "$GECKO_WS_BINARY" ]] || install_core WS || return 1
    if ! gecko_ws_check_core_config sing-box "$work/source.json" "" ""; then
      tui_error "The installed sing-box core rejected the WebSocket configuration."; return 1
    fi
    cp -a "$dropin" "$work/old-dropin" || return 1
  fi

  if ! cmp -s "$config" "$work/source.json"; then
    tui_error "WebSocket settings were edited during preparation. Retry the core change."
    return 1
  fi
  systemctl is-active --quiet WS.service && was_active=true
  changed=true
  if [[ "$target" == xray ]]; then
    install -d -m 0755 "$dropin_dir" || return 1
    [[ ! -e "$core_dir" ]] || mv "$core_dir" "$work/old-xray" || return 1
    mv "$work/xray" "$core_dir" || return 1
    install -m 0644 "$work/dropin" "$dropin" || return 1
  else
    rm -f "$dropin" || return 1
  fi
  systemctl daemon-reload || return 1
  if [[ "$was_active" == true ]]; then
    systemctl restart WS.service && gecko_ws_wait_listener "$port" || return 1
  fi
  committed=true
  [[ "$target" != sing-box ]] || rm -rf "$core_dir"
  return 0
)

gecko_ws_open_tcp_port() {
  local port="$1"
  if command -v ufw >/dev/null 2>&1 && ufw status | grep -q 'Status: active'; then
    ufw allow "$port/tcp" || return 1
  fi
  if command -v csf >/dev/null 2>&1 && [[ -f /etc/csf/csf.conf ]]; then
    if ! csf_port_exists_in_conf TCP_IN "$port"; then
      csf_add_port_to_conf TCP_IN "$port" && csf -r || return 1
    fi
  fi
}

gecko_ws_migrate_config() {
  local source_file="$1" output_file="$2" port="$3" domain="$4" listen="0.0.0.0"
  [[ ! -r /proc/sys/net/ipv6/conf/all/disable_ipv6 ]] ||
    [[ "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6)" != 0 ]] || listen="::"
  jq --argjson port "$port" --arg domain "$domain" --arg dir "$GECKO_WS_DIR" --arg listen "$listen" '
    ([.outbounds[]? | select(.type == "block") | .tag]) as $blocked
    | (any(.inbounds[]?; .sniff == true)) as $sniff
    | .inbounds[0].listen_port = $port
    | .inbounds[0].tls.server_name = $domain
    | .inbounds[0].tls.certificate_path = ($dir + "/server.crt")
    | .inbounds[0].tls.key_path = ($dir + "/server.key")
    | if (.inbounds[0].listen // "::") == "::" then .inbounds[0].listen = $listen else . end
    | .inbounds |= map(del(.sniff, .sniff_override_destination, .sniff_timeout))
    | .outbounds |= map(select(.type != "block"))
    | .route.rules = ((.route.rules // []) | walk(
        if type == "object" and has("outbound") then
          .outbound as $target
          | if ($blocked | index($target)) != null then .action = "reject" | del(.outbound) else . end
        else . end))
    | if $sniff and (any(.route.rules[]?; .action == "sniff") | not) then
        .route.rules = ([{action:"sniff"}] + .route.rules)
      else . end
  ' "$source_file" >"$output_file"
}

gecko_ws_prepare_renewal() {
  local domain="$1" cert_dir="$GECKO_WS_LE_LIVE_DIR/$1"
  ln -sfn "$cert_dir/fullchain.pem" "$GECKO_WS_DIR/server.crt" || return 1
  ln -sfn "$cert_dir/privkey.pem" "$GECKO_WS_DIR/server.key" || return 1
  install -d -m 0755 "$(dirname "$GECKO_WS_RENEW_HOOK")" || return 1
  {
    printf '#!/bin/bash\n'
    printf '[[ "$RENEWED_LINEAGE" == %q ]] || exit 0\n' "$cert_dir"
    printf 'systemctl try-restart WS.service\n'
  } >"$GECKO_WS_RENEW_HOOK" || return 1
  chmod 0755 "$GECKO_WS_RENEW_HOOK"
}

if declare -F install_ws >/dev/null 2>&1; then
  eval "$(declare -f install_ws | sed '1s/^install_ws[[:space:]]*()/gecko_upstream_install_ws()/')"
fi
if declare -F modify_ws_config >/dev/null 2>&1; then
  eval "$(declare -f modify_ws_config | sed '1s/^modify_ws_config[[:space:]]*()/gecko_upstream_modify_ws_config()/')"
fi
if declare -F uninstall_ws >/dev/null 2>&1; then
  eval "$(declare -f uninstall_ws | sed '1s/^uninstall_ws[[:space:]]*()/gecko_upstream_uninstall_ws()/')"
fi

gecko_ws_safe_setup() (
  local operation="$1" work core committed=false was_active=false was_enabled=false
  [[ "$(id -u)" == 0 ]] || { tui_error "Run as root."; return 1; }
  gecko_tui_check_dependencies || return 1
  gecko_ws_lock || return 1
  if [[ "$operation" == install && -f "$GECKO_WS_DIR/config.json" ]]; then
    tui_error "WebSocket is already installed. Use Modify Config."; return 1
  fi
  if [[ "$operation" == modify && ! -f "$GECKO_WS_DIR/config.json" ]]; then
    tui_error "WebSocket is not installed yet."; return 1
  fi
  core="$(gecko_ws_detect_core)"
  work="$(mktemp -d /tmp/gecko-ws-setup.XXXXXX)" || return 1
  # Back up everything before the upstream installer writes or removes files.
  [[ ! -d "$GECKO_WS_DIR" ]] || cp -a "$GECKO_WS_DIR" "$work/old-dir" || { rm -rf "$work"; return 1; }
  [[ ! -e "$GECKO_WS_BINARY" ]] || cp -a "$GECKO_WS_BINARY" "$work/old-core" || { rm -rf "$work"; return 1; }
  [[ ! -f "$GECKO_WS_UNIT_FILE" ]] || cp -a "$GECKO_WS_UNIT_FILE" "$work/old-unit" || { rm -rf "$work"; return 1; }
  [[ ! -f "$GECKO_WS_RENEW_HOOK" ]] || cp -a "$GECKO_WS_RENEW_HOOK" "$work/old-hook" || { rm -rf "$work"; return 1; }
  command systemctl is-active --quiet WS.service && was_active=true
  command systemctl is-enabled --quiet WS.service && was_enabled=true
  gecko_ws_finish() {
    local status="$1"
    xhttp_restart_http_services
    if [[ "$committed" != true ]]; then
      command systemctl stop WS.service >/dev/null 2>&1 || true
      command systemctl disable WS.service >/dev/null 2>&1 || true
      rm -rf "$GECKO_WS_DIR"
      rm -f "$GECKO_WS_BINARY" "$GECKO_WS_UNIT_FILE" "$GECKO_WS_RENEW_HOOK"
      [[ ! -d "$work/old-dir" ]] || cp -a "$work/old-dir" "$GECKO_WS_DIR"
      [[ ! -f "$work/old-core" ]] || install -m 0755 "$work/old-core" "$GECKO_WS_BINARY"
      [[ ! -f "$work/old-unit" ]] || cp -a "$work/old-unit" "$GECKO_WS_UNIT_FILE"
      [[ ! -f "$work/old-hook" ]] || cp -a "$work/old-hook" "$GECKO_WS_RENEW_HOOK"
      command systemctl daemon-reload >/dev/null 2>&1 || true
      [[ "$was_enabled" != true ]] || command systemctl enable WS.service >/dev/null 2>&1 || true
      [[ "$was_active" != true ]] || command systemctl start WS.service >/dev/null 2>&1 || true
    fi
    rm -rf "$work"
    trap - EXIT
    exit "$status"
  }
  trap 'gecko_ws_finish "$?"' EXIT
  # Local overrides are confined to this subshell; other protocol/legacy
  # installers keep their original helpers and behavior.
  set_ufw() { gecko_ws_open_tcp_port "$user_port" || exit 1; }
  get_ssl() {
    [[ "$1" == ws ]] || exit 1
    domain="${2,,}"
    xhttp_is_hostname "$domain" || { tui_error "Invalid certificate domain."; exit 1; }
    [[ "$user_port" =~ ^[0-9]{1,5}$ ]] && ((10#$user_port >= 1 && 10#$user_port <= 65535)) || { tui_error "Invalid WS TCP port."; exit 1; }
    user_port=$((10#$user_port))
    gecko_ws_open_tcp_port 80 || exit 1
    if ! xhttp_obtain_letsencrypt_certificate "$GECKO_WS_DIR" "$domain"; then
      tui_error "WS certificate issuance failed. Previous WS files/accounts will be restored. Check DNS and inbound TCP 80."
      exit 1
    fi
    # Modify must keep all existing users, paths, headers and routing policies.
    if [[ "$operation" == modify ]]; then
      cp "$work/old-dir/config.json" "$work/source.json" || exit 1
    else
      cp "$GECKO_WS_DIR/config.json" "$work/source.json" || exit 1
    fi
    gecko_ws_migrate_config "$work/source.json" "$work/config.json" "$user_port" "$domain" || exit 1
    install -m 0600 "$work/config.json" "$GECKO_WS_DIR/config.json" || exit 1
    uuid="$(jq -er '.inbounds[0].users[0].uuid' "$GECKO_WS_DIR/config.json")" || exit 1
    if [[ "$core" == xray ]]; then
      cp -a "$work/old-dir/xray" "$GECKO_WS_DIR/xray" || exit 1
    fi
    gecko_ws_check_core_config "$core" "$GECKO_WS_DIR/config.json" \
      "$work/check-xray.json" "$GECKO_WS_DIR/xray" || exit 1
  }
  systemctl() {
    if [[ "$1" == enable && "$*" == *'--now WS'* ]]; then
      gecko_ws_prepare_renewal "$domain" || exit 1
      gecko_ws_check_core_config "$core" "$GECKO_WS_DIR/config.json" \
        "$work/check-xray.json" "$GECKO_WS_DIR/xray" || exit 1
      command systemctl "$@" || exit 1
      command systemctl is-active --quiet WS.service || exit 1
      [[ "$core" != xray ]] || gecko_ws_wait_listener "$user_port" || exit 1
      committed=true
    else
      command systemctl "$@"
    fi
  }
  set -e
  case "$operation" in
    install) gecko_upstream_install_ws ;;
    modify) gecko_upstream_modify_ws_config ;;
    *) return 1 ;;
  esac
)

install_ws() { gecko_ws_safe_setup install; }
modify_ws_config() { gecko_ws_safe_setup modify; }
uninstall_ws() (
  gecko_ws_lock || return 1
  gecko_upstream_uninstall_ws
  local status="$?"
  if [[ ! -d "$GECKO_WS_DIR" ]]; then
    rm -f "$GECKO_WS_RENEW_HOOK" "$GECKO_WS_UNIT_FILE.d/60-gecko-ws-core.conf"
    rmdir "$GECKO_WS_UNIT_FILE.d" 2>/dev/null || true
    systemctl daemon-reload || return 1
  fi
  return "$status"
)

gecko_ws_change_core() {
  local current target
  [[ -s "$GECKO_WS_DIR/config.json" ]] || { tui_error "WebSocket is not installed yet."; return 1; }
  current="$(gecko_ws_detect_core)"
  target=$(whiptail --clear --title "VLESS WebSocket TLS Core" --default-item "$current" \
    --menu "Select the core for WS.service:" 15 68 2 \
    "sing-box" "sing-box-extended" "xray" "Xray-core" 2>&1 >/dev/tty) || return 0
  [[ "$current" != "$target" ]] || return 0
  if gecko_ws_apply_core "$target"; then
    whiptail --msgbox "WebSocket core changed to $target. Existing user links are ready to use." 10 70
  else
    return 1
  fi
}

gecko_ws_locked_command() (
  gecko_ws_lock && "$@"
)

gecko_ws_manager_menu() {
  local choice core
  while true; do
    core="not installed"
    if [[ -s "$GECKO_WS_DIR/config.json" ]]; then
      case "$(gecko_ws_detect_core)" in
        xray) core="Xray-core" ;;
        sing-box) core="sing-box-extended" ;;
      esac
    fi
    choice=$(whiptail --clear --title "VLESS + TLS + WebSocket ($core)" \
      --menu "Please select an option:" 22 72 9 \
      1 "Install" 2 "Modify Config" 3 "Add a new user" 4 "Remove an existing user" \
      5 "Show User Configs" 6 "Enable/Disable WARP" 7 "Uninstall" 8 "Change Core" \
      0 "Back to Main Menu" 2>&1 >/dev/tty) || return 0
    clear
    case "$choice" in
      1) install_ws ;;
      2) modify_ws_config ;;
      3) gecko_ws_locked_command add_ws_user ;;
      4) gecko_ws_locked_command remove_ws_user ;;
      5) show_ws_config ;;
      6) gecko_ws_locked_command toggle_warp_ws ;;
      7) uninstall_ws ;;
      8) gecko_ws_change_core ;;
      0) return 0 ;;
    esac
  done
}

# VMess AEAD over plain TCP. Metadata is core-neutral so users survive edits
# and core switches; links use the v2 Base64(JSON) VMess sharing format.
vmess_tcp_validate_metadata() {
  python3 - "$1" <<'PY_VMESS_VALIDATE'
import ipaddress, json, re, sys, uuid
try:
    with open(sys.argv[1]) as f:
        m = json.load(f)
    if m['core'] not in ('xray', 'sing-box'):
        raise ValueError('Invalid VMess core')
    if type(m['port']) is not int or not 1 <= m['port'] <= 65535:
        raise ValueError('Invalid TCP port')
    address = m['address']
    if not isinstance(address, str) or not 1 <= len(address) <= 253:
        raise ValueError('Invalid client address')
    try:
        ipaddress.ip_address(address)
    except ValueError:
        if not all(re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?', label) for label in address.split('.')):
            raise ValueError('Enter an IP address or hostname without a scheme, port or path')
    if not isinstance(m['remark'], str) or not 1 <= len(m['remark']) <= 128 or any(ord(c) < 32 or ord(c) == 127 for c in m['remark']):
        raise ValueError('Invalid remark')
    if not isinstance(m['users'], list) or not m['users']:
        raise ValueError('At least one VMess user is required')
    names, ids = set(), set()
    for user in m['users']:
        name, user_id = user['name'], str(uuid.UUID(user['uuid']))
        if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]{0,31}', name):
            raise ValueError('Invalid user name')
        if user_id != user['uuid'] or name in names or user_id in ids:
            raise ValueError('UUIDs must be canonical and user names/UUIDs must be unique')
        names.add(name)
        ids.add(user_id)
except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
    print(str(error), file=sys.stderr)
    sys.exit(1)
PY_VMESS_VALIDATE
}

vmess_tcp_collect_user() {
  local uuid_input
  VMESS_TCP_USER_NAME=$(whiptail --inputbox "User name (letters, numbers, '.', '_' or '-'):" 10 78 default 2>&1 >/dev/tty) || return 1
  xhttp_valid_user_name "$VMESS_TCP_USER_NAME" || { tui_error "Invalid VMess user name."; return 1; }
  uuid_input=$(whiptail --inputbox "VMess UUID (a random UUID is supplied):" 10 78 "$(cat /proc/sys/kernel/random/uuid)" 2>&1 >/dev/tty) || return 1
  VMESS_TCP_USER_UUID="$(python3 -c 'import sys,uuid; print(uuid.UUID(sys.argv[1]))' "$uuid_input" 2>/dev/null)" || {
    tui_error "Enter a valid UUID."; return 1;
  }
}

vmess_tcp_collect_settings() {
  local current="$1" output="$2" core=xray port=1701 address="${WAN4:-${WAN6:-}}" remark=V-TCP users old_port="" listeners
  if [[ -f "$current" ]]; then
    vmess_tcp_validate_metadata "$current" || return 1
    core="$(jq -r .core "$current")"; port="$(jq -r .port "$current")"; old_port="$port"
    address="$(jq -r .address "$current")"; remark="$(jq -r .remark "$current")"
    users="$(jq -c .users "$current")"
  fi
  core=$(whiptail --title "VMess + TCP core" --default-item "$core" --menu "Select core (plain TCP, no TLS):" 16 78 2 \
    xray "Xray-core" sing-box "sing-box-extended" 2>&1 >/dev/tty) || return 1
  case "$core" in xray | sing-box) ;; *) return 1 ;; esac
  port=$(whiptail --inputbox "Listening TCP port:" 10 64 "$port" 2>&1 >/dev/tty) || return 1
  [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((10#$port >= 1 && 10#$port <= 65535)) || { tui_error "Invalid TCP port."; return 1; }
  port=$((10#$port))
  if [[ "$port" != "$old_port" ]] || ! systemctl is-active --quiet "$VMESS_TCP_SERVICE"; then
    listeners="$(ss -H -lnt)" || { tui_error "Could not inspect listening TCP ports."; return 1; }
    if awk -v p="$port" '{n=split($4,a,":"); if(a[n]==p) busy=1} END {exit !busy}' <<<"$listeners"; then
      tui_error "TCP port $port is already listening."; return 1
    fi
  fi
  address=$(whiptail --inputbox "Client connection address (this server's public IP or hostname):" 11 86 "$address" 2>&1 >/dev/tty) || return 1
  address="$(xhttp_normalize_address "$address")" || { tui_error "Invalid client address."; return 1; }
  remark=$(whiptail --inputbox "Link remark:" 10 70 "$remark" 2>&1 >/dev/tty) || return 1
  if [[ ! -f "$current" ]]; then
    vmess_tcp_collect_user || return 1
    users="$(jq -nc --arg name "$VMESS_TCP_USER_NAME" --arg uuid "$VMESS_TCP_USER_UUID" '[{name:$name,uuid:$uuid}]')" || return 1
  fi
  (umask 077; jq -n --arg core "$core" --argjson port "$port" --arg address "$address" --arg remark "$remark" \
    --argjson users "$users" '{core:$core,port:$port,address:$address,remark:$remark,users:$users}' >"$output") || return 1
  vmess_tcp_validate_metadata "$output" || { tui_error "Invalid VMess settings."; return 1; }
}

vmess_tcp_build_config() {
  local meta="$1" output="$2" core listen="0.0.0.0"
  vmess_tcp_validate_metadata "$meta" || return 1
  core="$(jq -r .core "$meta")"
  [[ ! -r /proc/sys/net/ipv6/conf/all/disable_ipv6 ]] ||
    [[ "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6)" != 0 ]] || listen="::"
  if [[ "$core" == xray ]]; then
    jq --arg listen "$listen" '{
      log:{loglevel:"none"},
      inbounds:[{tag:"vmess-tcp-in",listen:$listen,port:.port,protocol:"vmess",
        settings:{users:[.users[] | {id:.uuid,email:.name,level:0}]},
        streamSettings:{network:"raw",security:"none",rawSettings:{header:{type:"none"}}},
        sniffing:{enabled:true,destOverride:["http","tls","quic"],routeOnly:true}}],
      outbounds:[{tag:"direct",protocol:"freedom"}],routing:{domainStrategy:"AsIs",rules:[]}
    }' "$meta" >"$output" || return 1
    gecko_warp_apply_xray_json "$output"
  else
    jq --arg listen "$listen" '{
      log:{level:"error"},
      inbounds:[{type:"vmess",tag:"vmess-tcp-in",listen:$listen,listen_port:.port,
        users:[.users[] | {name:.name,uuid:.uuid,alterId:0}]}],
      outbounds:[{type:"direct",tag:"direct"}],route:{rules:[{action:"sniff"}],final:"direct"}
    }' "$meta" >"$output" || return 1
    gecko_warp_apply_singbox_json "$output"
  fi
}

vmess_tcp_check_config() {
  case "$2" in
    xray) "$VMESS_TCP_BINARY" run -test -format=json -c "$1" ;;
    sing-box) "$VMESS_TCP_BINARY" check -c "$1" ;;
    *) return 1 ;;
  esac
}

vmess_tcp_write_links() {
  vmess_tcp_validate_metadata "$1/meta.json" || return 1
  python3 - "$1" <<'PY_VMESS_LINKS'
import base64, json, os, sys
directory = sys.argv[1]
with open(os.path.join(directory, 'meta.json')) as f:
    meta = json.load(f)
with open(os.path.join(directory, 'user-config.txt'), 'w') as f:
    os.chmod(f.name, 0o600)
    for user in meta['users']:
        name = meta['remark'] if user['name'] == 'default' else meta['remark'] + '-' + user['name']
        profile = dict(v='2', ps=name, add=meta['address'], port=str(meta['port']), id=user['uuid'],
            aid='0', scy='auto', net='tcp', type='none', host='', path='', tls='', sni='',
            alpn='', fp='', insecure='0', vcn='', pcs='')
        encoded = base64.b64encode(json.dumps(profile, ensure_ascii=False, separators=(',', ':')).encode()).decode()
        f.write('vmess://' + encoded + '\n')
PY_VMESS_LINKS
}

vmess_tcp_write_service() {
  cat >"$1" <<EOF_VMESS_SERVICE
[Unit]
Description=VMess AEAD TCP ($2)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=$VMESS_TCP_BINARY run -c $VMESS_TCP_DIR/config.json
Restart=on-failure
RestartSec=5
LimitNOFILE=1048576
LogRateLimitIntervalSec=30s
LogRateLimitBurst=100

[Install]
WantedBy=multi-user.target
EOF_VMESS_SERVICE
}

# Validate before replacing live files; roll back core, accounts, unit and
# running/enabled state together if installation, validation or restart fails.
vmess_tcp_apply() (
  local meta="$1" update_core="${2:-false}" work core old_core="" changed=false success=false
  local was_active=false was_enabled=false fresh=true
  vmess_tcp_validate_metadata "$meta" || return 1
  work="$(mktemp -d /tmp/vmess-tcp-apply.XXXXXX)" || return 1
  vmess_tcp_finish() {
    local status="$1"
    if [[ "$changed" == true && "$success" != true ]]; then
      systemctl stop "$VMESS_TCP_SERVICE" >/dev/null 2>&1 || true
      systemctl disable "$VMESS_TCP_SERVICE" >/dev/null 2>&1 || true
      rm -rf "$VMESS_TCP_DIR"
      [[ ! -d "$work/old-dir" ]] || cp -a "$work/old-dir" "$VMESS_TCP_DIR"
      rm -f "$VMESS_TCP_BINARY" "$VMESS_TCP_UNIT_FILE"
      [[ ! -f "$work/old-core" ]] || install -m 0755 "$work/old-core" "$VMESS_TCP_BINARY"
      [[ ! -f "$work/old-unit" ]] || cp -a "$work/old-unit" "$VMESS_TCP_UNIT_FILE"
      systemctl daemon-reload >/dev/null 2>&1 || true
      if [[ "$was_enabled" == true ]]; then systemctl enable "$VMESS_TCP_SERVICE" >/dev/null 2>&1 || true
      else systemctl disable "$VMESS_TCP_SERVICE" >/dev/null 2>&1 || true; fi
      [[ "$was_active" != true ]] || systemctl start "$VMESS_TCP_SERVICE" >/dev/null 2>&1 || true
      tui_error "VMess update failed; the previous installation was restored."
    fi
    rm -rf "$work"
    trap - EXIT
    exit "$status"
  }
  trap 'vmess_tcp_finish "$?"' EXIT
  mkdir "$work/new" || return 1
  cp "$meta" "$work/new/meta.json" || return 1
  if [[ -d "$VMESS_TCP_DIR" ]]; then cp -a "$VMESS_TCP_DIR" "$work/old-dir" || return 1; fi
  if [[ -f "$VMESS_TCP_DIR/meta.json" ]]; then
    fresh=false
    old_core="$(jq -r .core "$VMESS_TCP_DIR/meta.json")"
  fi
  [[ ! -e "$VMESS_TCP_BINARY" ]] || cp -a "$VMESS_TCP_BINARY" "$work/old-core" || return 1
  [[ ! -f "$VMESS_TCP_UNIT_FILE" ]] || cp -a "$VMESS_TCP_UNIT_FILE" "$work/old-unit" || return 1
  systemctl is-active --quiet "$VMESS_TCP_SERVICE" && was_active=true
  systemctl is-enabled --quiet "$VMESS_TCP_SERVICE" && was_enabled=true
  core="$(jq -r .core "$meta")"
  if [[ ! -x "$VMESS_TCP_BINARY" || "$old_core" != "$core" || "$update_core" == true ]]; then
    changed=true
    systemctl stop "$VMESS_TCP_SERVICE" >/dev/null 2>&1 || true
    case "$core" in
      xray) install_xray_core "$VMESS_TCP_CORE_NAME" || return 1 ;;
      sing-box) install_core "$VMESS_TCP_CORE_NAME" || return 1 ;;
    esac
  fi
  vmess_tcp_build_config "$work/new/meta.json" "$work/new/config.json" || return 1
  if ! vmess_tcp_check_config "$work/new/config.json" "$core" >"$work/check.log" 2>&1; then
    cat "$work/check.log" >&2
    tui_error "The selected core rejected the VMess configuration."; return 1
  fi
  vmess_tcp_write_links "$work/new" || return 1
  vmess_tcp_write_service "$work/new/unit" "$core" || return 1
  changed=true
  install -d -m 0700 "$VMESS_TCP_DIR" || return 1
  local file
  for file in meta.json config.json user-config.txt; do
    install -m 0600 "$work/new/$file" "$VMESS_TCP_DIR/$file" || return 1
  done
  install -m 0644 "$work/new/unit" "$VMESS_TCP_UNIT_FILE" || return 1
  systemctl daemon-reload || return 1
  if [[ "$fresh" == true ]]; then
    systemctl enable --now "$VMESS_TCP_SERVICE" || return 1
    systemctl is-active --quiet "$VMESS_TCP_SERVICE" || return 1
  elif [[ "$was_active" == true ]]; then
    systemctl restart "$VMESS_TCP_SERVICE" || return 1
    systemctl is-active --quiet "$VMESS_TCP_SERVICE" || return 1
  fi
  success=true
)

vmess_tcp_show_links() {
  local link user_name index=0
  [[ -f "$VMESS_TCP_DIR/meta.json" ]] || { tui_error "VMess TCP is not installed."; return 1; }
  vmess_tcp_write_links "$VMESS_TCP_DIR" || return 1
  clear
  echo "VMess + TCP (no TLS) [core: $(jq -r .core "$VMESS_TCP_DIR/meta.json")]"
  echo "Links saved: $VMESS_TCP_DIR/user-config.txt"
  echo
  while IFS= read -r link; do
    [[ -n "$link" ]] || continue
    user_name="$(jq -r --argjson index "$index" '.users[$index].name' "$VMESS_TCP_DIR/meta.json")"
    ((index += 1))
    printf '[%s] %s\n%s\n\n' "$index" "$user_name" "$link"
  done <"$VMESS_TCP_DIR/user-config.txt"
  read -rp "Press Enter to return..." || true
  clear
}

vmess_tcp_configure() (
  local operation="$1" work port
  if [[ "$operation" == install && -e "$VMESS_TCP_DIR" ]]; then
    tui_error "VMess TCP already exists. Use Edit settings."; return 1
  fi
  if [[ "$operation" == modify && ! -f "$VMESS_TCP_DIR/meta.json" ]]; then
    tui_error "VMess TCP is not installed."; return 1
  fi
  work="$(mktemp -d /tmp/vmess-tcp-edit.XXXXXX)" || return 1
  trap 'rm -rf "$work"' EXIT
  vmess_tcp_collect_settings "$VMESS_TCP_DIR/meta.json" "$work/meta.json" || return 1
  vmess_tcp_apply "$work/meta.json" || return 1
  port="$(jq -r .port "$work/meta.json")"
  if command -v ufw >/dev/null 2>&1 && ufw status | grep -q 'Status: active'; then
    ufw allow "$port/tcp" || echo "Could not open TCP $port in UFW."
  fi
  if command -v csf >/dev/null 2>&1 && [[ -f /etc/csf/csf.conf ]]; then
    if { csf_port_exists_in_conf TCP_IN "$port" || csf_add_port_to_conf TCP_IN "$port"; } &&
      { csf_port_exists_in_conf TCP_OUT "$port" || csf_add_port_to_conf TCP_OUT "$port"; }; then
      csf -r >/dev/null 2>&1 || echo "Could not reload CSF."
    fi
  fi
  vmess_tcp_show_links
)

vmess_tcp_change_user() (
  local action="$1" work choice name uuid
  [[ -f "$VMESS_TCP_DIR/meta.json" ]] || { tui_error "VMess TCP is not installed."; return 1; }
  work="$(mktemp -d /tmp/vmess-tcp-user.XXXXXX)" || return 1
  trap 'rm -rf "$work"' EXIT
  if [[ "$action" == add ]]; then
    vmess_tcp_collect_user || return 1
    jq --arg name "$VMESS_TCP_USER_NAME" --arg uuid "$VMESS_TCP_USER_UUID" \
      '.users += [{name:$name,uuid:$uuid}]' "$VMESS_TCP_DIR/meta.json" >"$work/meta.json" || return 1
  else
    [[ "$(jq '.users | length' "$VMESS_TCP_DIR/meta.json")" -gt 1 ]] || { tui_error "The last VMess user cannot be removed."; return 1; }
    local -a items=()
    while IFS=$'\t' read -r name uuid; do items+=("$name" "$uuid"); done < <(jq -r '.users[] | [.name,.uuid] | @tsv' "$VMESS_TCP_DIR/meta.json")
    choice=$(whiptail --title "Remove VMess user" --menu "Select a user:" 20 86 10 "${items[@]}" 2>&1 >/dev/tty) || return 1
    jq --arg name "$choice" '.users |= map(select(.name != $name))' "$VMESS_TCP_DIR/meta.json" >"$work/meta.json" || return 1
  fi
  vmess_tcp_validate_metadata "$work/meta.json" || { tui_error "Duplicate or invalid VMess user/UUID."; return 1; }
  vmess_tcp_apply "$work/meta.json" && vmess_tcp_show_links
)

vmess_tcp_uninstall() {
  whiptail --title "Delete VMess TCP" --defaultno --yesno "Delete VMess TCP and all its users?" 10 76 || return 0
  systemctl disable --now "$VMESS_TCP_SERVICE" || return 1
  rm -f "$VMESS_TCP_UNIT_FILE" "$VMESS_TCP_BINARY"
  rm -rf "$VMESS_TCP_DIR"
  systemctl daemon-reload
}

vmess_tcp_refresh_egress() {
  [[ -f "$VMESS_TCP_DIR/meta.json" ]] || return 0
  [[ -x "$VMESS_TCP_BINARY" ]] || { echo "VMess TCP core is missing."; return 1; }
  vmess_tcp_apply "$VMESS_TCP_DIR/meta.json"
}

gecko_ensure_system_tools() {
  local tool manager package
  local -a required=("$@")
  local -a missing=() packages=(ca-certificates)
  for tool in "${required[@]}"; do
    command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
  done
  ((${#missing[@]} > 0)) || return 0
  if command -v apt-get >/dev/null 2>&1; then manager=apt-get
  elif command -v dnf >/dev/null 2>&1; then manager=dnf
  elif command -v yum >/dev/null 2>&1; then manager=yum
  else
    tui_error "Missing programs: ${missing[*]}. Automatic installation requires apt-get, dnf or yum."
    return 1
  fi
  for tool in "${missing[@]}"; do
    case "$tool" in
      ss) if [[ "$manager" == apt-get ]]; then package=iproute2; else package=iproute; fi ;;
      ssh) if [[ "$manager" == apt-get ]]; then package=openssh-client; else package=openssh-clients; fi ;;
      whiptail) if [[ "$manager" == apt-get ]]; then package=whiptail; else package=newt; fi ;;
      crontab) if [[ "$manager" == apt-get ]]; then package=cron; else package=cronie; fi ;;
      flock) package=util-linux ;;
      sha256sum | sort | install) package=coreutils ;;
      find) package=findutils ;;
      awk) package=gawk ;;
      *) package="$tool" ;;
    esac
    [[ " ${packages[*]} " == *" $package "* ]] || packages+=("$package")
  done
  echo "Installing missing system dependencies: ${missing[*]}"
  if [[ "$manager" == apt-get ]]; then
    apt-get update || { tui_error "Could not refresh package lists. Check package repositories/network and retry."; return 1; }
    DEBIAN_FRONTEND=noninteractive apt-get install -y "${packages[@]}" || {
      tui_error "Could not install system dependencies."; return 1;
    }
  elif ! "$manager" install -y "${packages[@]}"; then
    tui_error "Could not install system dependencies."; return 1
  fi
  for tool in "${required[@]}"; do
    command -v "$tool" >/dev/null 2>&1 || { tui_error "Required program is still missing after installation: $tool"; return 1; }
  done
}

vmess_tcp_check_dependencies() {
  gecko_ensure_system_tools jq python3 curl ss whiptail tar sha256sum find awk grep sed sort install
}

gecko_tui_check_dependencies() {
  # Select packages by package-manager availability rather than NAME from
  # os-release (Debian normally identifies itself as "Debian GNU/Linux").
  # These menus use Python's standard library; no pip packages are required.
  gecko_ensure_system_tools curl wget jq python3 whiptail openssl certbot lsof ss tar \
    sha256sum find awk grep sed sort install crontab qrencode flock
}

vmess_tcp_manager_menu() {
  local choice
  [[ "$(id -u)" == 0 ]] || { tui_error "Run as root."; return 1; }
  vmess_tcp_check_dependencies || return 1
  while true; do
    choice=$(whiptail --title "VMess + TCP (no TLS)" --menu "VMess AEAD, alterId=0, security=auto, TCP header=none:" 24 90 12 \
      1 "Install" 2 "Edit settings / switch core" 3 "Add user" 4 "Remove user" 5 "Show VMess links" \
      6 "Update core" 7 "Delete VMess TCP" 8 "Status" 9 "Start" 10 "Stop" 11 "Restart" 0 "Back" 2>&1 >/dev/tty) || return 0
    case "$choice" in
      1) vmess_tcp_configure install ;;
      2) vmess_tcp_configure modify ;;
      3) vmess_tcp_change_user add ;;
      4) vmess_tcp_change_user remove ;;
      5) vmess_tcp_show_links ;;
      6) vmess_tcp_apply "$VMESS_TCP_DIR/meta.json" true ;;
      7) vmess_tcp_uninstall ;;
      8) systemctl --no-pager --full status "$VMESS_TCP_SERVICE" || true; read -rp "Press Enter to return..." ;;
      9) systemctl start "$VMESS_TCP_SERVICE" ;;
      10) systemctl stop "$VMESS_TCP_SERVICE" ;;
      11) systemctl restart "$VMESS_TCP_SERVICE" ;;
      0) return 0 ;;
    esac
  done
}

inject_vmess_tcp_tui_menu() {
  local script="$1" marker='        "VLESS-gRPC-tls" "Manage VLESS-gRPC-tls" \' case_marker='    "VLESS-WebSocket-tls")'
  local entry='        "VMess-TCP" "Manage VMess + TCP (no TLS)" \' handler
  IFS= read -r -d '' handler <<'EOF_VMESS_TUI_CASE' || true
    "VMess-TCP")
        vmess_tcp_manager_menu
        ;;
EOF_VMESS_TUI_CASE
  if [[ "$script" != *'"VMess-TCP" "Manage VMess + TCP (no TLS)"'* ]]; then
    [[ "$script" == *"$marker"* ]] || return 1
    script="${script/"$marker"/"$marker"$'\n'"$entry"}"
  fi
  if [[ "$script" != *'"VMess-TCP")'* ]]; then
    [[ "$script" == *"$case_marker"* ]] || return 1
    script="${script/"$case_marker"/"$handler"$'\n'"$case_marker"}"
  fi
  printf '%s\n' "$script"
}

inject_xhttp_tui_menu() {
  local script="$1"
  local main_marker='        "VLESS-gRPC-tls" "Manage VLESS-gRPC-tls" \'
  local main_entry='        "VLESS-XHTTP-tls" "Manage VLESS-XHTTP-tls" \'
  local case_marker='    "VLESS-WebSocket-tls")'
  local xhttp_case

  IFS= read -r -d '' xhttp_case <<'EOF_XHTTP_TUI_CASE' || true
    "VLESS-XHTTP-tls")
        xhttp_manager_menu
        ;;
EOF_XHTTP_TUI_CASE

  if [[ "$script" != *'"VLESS-XHTTP-tls" "Manage VLESS-XHTTP-tls"'* ]]; then
    [[ "$script" == *"$main_marker"* ]] || return 1
    script="${script/"$main_marker"/"$main_marker"$'\n'"$main_entry"}"
  fi
  if [[ "$script" != *'"VLESS-XHTTP-tls")'* ]]; then
    [[ "$script" == *"$case_marker"* ]] || return 1
    script="${script/"$case_marker"/"$xhttp_case"$'\n'"$case_marker"}"
  fi
  printf '%s\n' "$script"
}

inject_ws_tui_menu() {
  printf '%s\n' "$1" | awk '
    /^    "VLESS-WebSocket-tls"\)$/ {
      print
      print "        gecko_ws_manager_menu"
      print "        ;;"
      replacing = 1
      found++
      next
    }
    replacing && /^    "VLESS-gRPC-tls"\)$/ { replacing = 0 }
    !replacing { print }
    END { if (found != 1 || replacing) exit 1 }
  '
}

# Load the upstream TUI menu in the current shell, but omit its Source.sh line.
# This keeps the menu UI current while retaining the overrides defined above.
tui() {
  local tui_script filtered_script status

  gecko_tui_check_dependencies || return 1

  if ! tui_script="$(curl -fsSL --retry 3 --connect-timeout 15 "$TUI_MENU_URL")"; then
    tui_error "Could not download the TUI menu."
    return 1
  fi

  filtered_script="$(printf '%s\n' "$tui_script" | \
    sed '/^[[:space:]]*source <(curl .*Sing-Box_Config_Installer\/Source\.sh)/d')"
  if [[ -z "$filtered_script" ]]; then
    tui_error "The downloaded TUI menu is empty."
    return 1
  fi
  if ! filtered_script="$(inject_reality_tui_menu "$filtered_script")"; then
    tui_error "The upstream TUI menu changed and the Reality manager could not be inserted safely."
    return 1
  fi
  if ! filtered_script="$(inject_xhttp_tui_menu "$filtered_script")"; then
    tui_error "The upstream TUI menu changed and the XHTTP item could not be inserted safely."
    return 1
  fi
  if ! filtered_script="$(inject_vmess_tcp_tui_menu "$filtered_script")"; then
    tui_error "The upstream TUI menu changed and the VMess TCP item could not be inserted safely."
    return 1
  fi
  if ! filtered_script="$(inject_ws_tui_menu "$filtered_script")"; then
    tui_error "The upstream TUI menu changed and the WebSocket core menu could not be inserted safely."
    return 1
  fi

  # Source the downloaded menu from FD 3 so stdin remains attached to the
  # terminal.  Otherwise link screens immediately consume EOF and disappear.
  source /dev/fd/3 3<<<"$filtered_script"
  status=$?
  exit "$status"
}

root_check
add_alias
get_cpu_usage
get_ram_usage
get_storage_usage
check_system_info
check_system_ip

processes=("SH:Hysteria2:/etc/hysteria2/server.json" "ST:ShadowTLS:/etc/shadowtls/config.json" "WS:WebSocket:/etc/ws/config.json" "RS:Reality:/etc/reality/config.json" "NS:Naive:/etc/naive/config.json" "TS:TUIC:/etc/tuic/server.json" "GS:gRPC:/etc/grpc/config.json" "XH:XHTTP:/etc/xhttp/config.json" "VMESS-TCP:VMess-TCP:/etc/vmess-tcp/config.json")


apply_hy2_network_and_limits_optimize() {
  echo "======================================================="
  echo " Apply Optimize 10 + 12: Network Settings + System Limits"
  echo "======================================================="

  if [ "$(id -u)" -ne 0 ]; then
    echo "Please run as root."
    return 1
  fi

  BACKUP_DIR="/root/hy2-optimize-backup-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$BACKUP_DIR"

  echo "Creating backups in: $BACKUP_DIR"
  [ -f /etc/sysctl.conf ] && cp -a /etc/sysctl.conf "$BACKUP_DIR/sysctl.conf.bak"
  [ -f /etc/security/limits.conf ] && cp -a /etc/security/limits.conf "$BACKUP_DIR/limits.conf.bak"
  [ -f /etc/profile ] && cp -a /etc/profile "$BACKUP_DIR/profile.bak"

  echo
  echo "[1/2] Applying Network settings optimization..."
  cat > /etc/sysctl.d/99-hysteria2-network-optimize.conf <<'EOF_SYSCTL'
# Hysteria2 / QUIC network optimization
# Equivalent target: Linux Optimizer menu option 10 - Network settings

fs.file-max = 67108864

net.core.default_qdisc = fq
net.core.netdev_max_backlog = 32768
net.core.optmem_max = 262144
net.core.somaxconn = 65536
net.core.rmem_max = 33554432
net.core.wmem_max = 33554432
net.core.rmem_default = 1048576
net.core.wmem_default = 1048576

net.ipv4.tcp_congestion_control = bbr
net.ipv4.tcp_rmem = 16384 1048576 33554432
net.ipv4.tcp_wmem = 16384 1048576 33554432
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_fin_timeout = 25
net.ipv4.tcp_keepalive_time = 1200
net.ipv4.tcp_keepalive_probes = 7
net.ipv4.tcp_keepalive_intvl = 30
net.ipv4.tcp_max_orphans = 819200
net.ipv4.tcp_max_syn_backlog = 20480
net.ipv4.tcp_max_tw_buckets = 1440000
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_notsent_lowat = 32768
net.ipv4.tcp_retries2 = 8
net.ipv4.tcp_sack = 1
net.ipv4.tcp_dsack = 1
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_adv_win_scale = -2
net.ipv4.tcp_ecn = 1
net.ipv4.tcp_ecn_fallback = 1
net.ipv4.tcp_syncookies = 1

net.unix.max_dgram_qlen = 256

vm.min_free_kbytes = 65536
vm.swappiness = 10
vm.vfs_cache_pressure = 250
vm.dirty_ratio = 20

net.ipv4.conf.default.rp_filter = 2
net.ipv4.conf.all.rp_filter = 2
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv4.neigh.default.gc_thresh1 = 512
net.ipv4.neigh.default.gc_thresh2 = 2048
net.ipv4.neigh.default.gc_thresh3 = 16384
net.ipv4.neigh.default.gc_stale_time = 60
net.ipv4.conf.default.arp_announce = 2
net.ipv4.conf.lo.arp_announce = 2
net.ipv4.conf.all.arp_announce = 2
kernel.panic = 1
EOF_SYSCTL

  # udp_mem exists on many kernels, but not all. Apply only when available to avoid noisy failures.
  if [ -e /proc/sys/net/ipv4/udp_mem ]; then
    cat >> /etc/sysctl.d/99-hysteria2-network-optimize.conf <<'EOF_UDP'
net.ipv4.udp_mem = 65536 1048576 33554432
EOF_UDP
  fi

  modprobe tcp_bbr >/dev/null 2>&1 || true
  echo tcp_bbr > /etc/modules-load.d/99-hysteria2-bbr.conf 2>/dev/null || true

  sysctl --system >/dev/null 2>&1 || sysctl -p /etc/sysctl.d/99-hysteria2-network-optimize.conf || true

  echo
  echo "[2/2] Applying System Limits optimization..."
  cat > /etc/security/limits.d/99-hysteria2-limits.conf <<'EOF_LIMITS'
# Hysteria2 / high connection count limits
# Equivalent target: Linux Optimizer menu option 12 - System Limits

* soft nofile 1048576
* hard nofile 1048576
root soft nofile 1048576
root hard nofile 1048576

* soft nproc 1048576
* hard nproc 1048576
root soft nproc 1048576
root hard nproc 1048576

* soft memlock unlimited
* hard memlock unlimited
root soft memlock unlimited
root hard memlock unlimited
EOF_LIMITS

  mkdir -p /etc/systemd/system.conf.d /etc/systemd/user.conf.d
  cat > /etc/systemd/system.conf.d/99-hysteria2-limits.conf <<'EOF_SYSTEMD_SYSTEM'
[Manager]
DefaultLimitNOFILE=1048576
DefaultLimitNPROC=1048576
DefaultLimitMEMLOCK=infinity
EOF_SYSTEMD_SYSTEM

  cat > /etc/systemd/user.conf.d/99-hysteria2-limits.conf <<'EOF_SYSTEMD_USER'
[Manager]
DefaultLimitNOFILE=1048576
DefaultLimitNPROC=1048576
DefaultLimitMEMLOCK=infinity
EOF_SYSTEMD_USER

  # Keep profile ulimit idempotent: remove old block and append a clean one.
  sed -i '/# BEGIN HYSTERIA2 OPTIMIZE LIMITS/,/# END HYSTERIA2 OPTIMIZE LIMITS/d' /etc/profile 2>/dev/null || true
  cat >> /etc/profile <<'EOF_PROFILE'
# BEGIN HYSTERIA2 OPTIMIZE LIMITS
ulimit -n 1048576 2>/dev/null || true
ulimit -u 1048576 2>/dev/null || true
ulimit -l unlimited 2>/dev/null || true
# END HYSTERIA2 OPTIMIZE LIMITS
EOF_PROFILE

  systemctl daemon-reexec >/dev/null 2>&1 || systemctl daemon-reload >/dev/null 2>&1 || true

  # Ensure the custom Hysteria service also has explicit runtime limits.
  if [ -f /etc/systemd/system/hysteria2-gecko.service ]; then
    mkdir -p /etc/systemd/system/hysteria2-gecko.service.d
    cat > /etc/systemd/system/hysteria2-gecko.service.d/override.conf <<'EOF_HY2_LIMITS'
[Service]
LimitNOFILE=1048576
LimitNPROC=1048576
LimitMEMLOCK=infinity
EOF_HY2_LIMITS
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl restart hysteria2-gecko.service >/dev/null 2>&1 || true
  fi

  echo
  echo "======================================================="
  echo "Optimize 10 + 12 applied successfully."
  echo "Network sysctl: /etc/sysctl.d/99-hysteria2-network-optimize.conf"
  echo "Limits file:     /etc/security/limits.d/99-hysteria2-limits.conf"
  echo "Backups:         $BACKUP_DIR"
  echo "BBR status:      $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo unknown)"
  echo "Current nofile:  $(ulimit -n 2>/dev/null || echo unknown)"
  echo "======================================================="
  echo
  read -rp "Reboot now to fully apply system/user limits? [y/N]: " REBOOT_NOW
  case "$REBOOT_NOW" in
    y|Y|yes|YES|Yes)
      echo "Rebooting..."
      reboot
      ;;
    *)
      echo "Reboot skipped. Recommended: reboot once later."
      ;;
  esac
}


hy2_disable_ipv6() {
  local grub_file=/etc/default/grub sysctl_file=/etc/sysctl.conf backup
  if [[ "$(id -u)" != 0 ]]; then
    echo "Please run as root."
    return 1
  fi
  if [[ ! -f "$grub_file" ]] || ! command -v update-grub >/dev/null || ! command -v sysctl >/dev/null; then
    echo "This option requires sysctl, $grub_file and update-grub."
    return 1
  fi

  backup="$(mktemp -d /root/hy2-ipv6-backup.XXXXXX)" || return 1
  cp -p "$grub_file" "$backup/grub" || return 1
  if [[ -e "$sysctl_file" ]]; then
    cp -p "$sysctl_file" "$backup/sysctl.conf" || return 1
  else
    : > "$backup/sysctl.conf" || return 1
  fi
  echo "Backups: $backup"

  if ! awk '
    BEGIN { sq = sprintf("%c", 39) }
    match($0, /^[[:blank:]]*(export[[:blank:]]+)?GRUB_CMDLINE_LINUX(_DEFAULT)?=/) {
      prefix = substr($0, 1, RLENGTH)
      rest = substr($0, RLENGTH + 1)
      if (match(rest, /^"([^"\\]|\\.)*"/) || match(rest, "^" sq "[^" sq "]*" sq)) {
        quote = substr(rest, 1, 1)
        value = substr(rest, 2, RLENGTH - 2)
      } else {
        match(rest, /^[[:alnum:]_./:=,+-]*/)
        quote = "\""
        value = substr(rest, 1, RLENGTH)
      }
      suffix = substr(rest, RLENGTH + 1)
      if (suffix !~ /^([[:blank:]]+#[^[:cntrl:]]*|[[:blank:]]*)$/) exit 1
      original = value
      while (sub(/(^|[[:space:]])ipv6[.]disable(=[^[:space:]]*)?([[:space:]]|$)/, " ", value)) {}
      if (value != original) sub(/[[:blank:]]+$/, "", value)
      if (prefix !~ /_DEFAULT=$/) {
        value = (value == "" ? "" : value " ") "ipv6.disable=1"
        found = 1
      }
      if (value != original) $0 = prefix quote value quote suffix
    }
    { print }
    END { if (!found) print "GRUB_CMDLINE_LINUX=\"ipv6.disable=1\"" }
  ' "$backup/grub" > "$backup/grub.new" || ! sh -n "$backup/grub.new"; then
    echo "Unable to update the GRUB arguments safely. No settings changed."
    return 1
  fi
  awk '
    $0 != "# GECKO: Disable IPv6" &&
    !/^[[:blank:]]*-?[[:blank:]]*net[./]ipv6[./]conf[./](all|default|lo)[./]disable_ipv6[[:blank:]]*=/ { print }
    END {
      print "# GECKO: Disable IPv6"
      print "net.ipv6.conf.all.disable_ipv6 = 1"
      print "net.ipv6.conf.default.disable_ipv6 = 1"
      print "net.ipv6.conf.lo.disable_ipv6 = 1"
    }
  ' "$backup/sysctl.conf" > "$backup/sysctl.conf.new" || return 1

  if ! cat "$backup/grub.new" > "$grub_file" || ! update-grub; then
    cat "$backup/grub" > "$grub_file" || echo "Restore GRUB defaults from $backup/grub."
    echo "GRUB update failed; IPv6 sysctl settings were not applied."
    return 1
  fi
  if ! cat "$backup/sysctl.conf.new" > "$sysctl_file"; then
    echo "GRUB was updated, but $sysctl_file could not be written."
    return 1
  fi
  if [[ ! -e /proc/sys/net/ipv6/conf/all/disable_ipv6 ]] &&
    grep -Eq '(^|[[:space:]])ipv6\.disable=1([[:space:]]|$)' /proc/cmdline; then
    echo "IPv6 is already disabled by the running kernel."
  elif ! sysctl -p "$sysctl_file"; then
    echo "GRUB was updated, but sysctl reported an error. Check the output above."
    return 1
  else
    echo "IPv6 disabled on the running system."
  fi
  echo "Reboot manually to apply the GRUB setting: sudo reboot"
}


hysteria_version_from_binary() {
  local bin="$1" out version
  [[ -x "$bin" ]] || return 1

  out="$("$bin" version 2>&1 || true)"
  if [[ ! "$out" =~ [vV]?([0-9]+\.[0-9]+\.[0-9]+) ]]; then
    out="$("$bin" -v 2>&1 || true)"
  fi
  if [[ "$out" =~ [vV]?([0-9]+\.[0-9]+\.[0-9]+) ]]; then
    version="${BASH_REMATCH[1]}"
    printf 'v%s\n' "$version"
    return 0
  fi
  return 1
}

HYSTERIA_CORE_VERSION_FILE="/var/lib/gecko/hysteria-core-version"

hysteria_core_version() {
  local bin="/usr/local/bin/hysteria" version
  if [[ ! -x "$bin" ]]; then
    echo "not-installed"
    return 0
  fi
  version="$(hysteria_version_from_binary "$bin" 2>/dev/null || true)"
  if [[ -n "$version" ]]; then
    echo "$version"
    return 0
  fi
  if [[ -s "$HYSTERIA_CORE_VERSION_FILE" ]]; then
    head -n 1 "$HYSTERIA_CORE_VERSION_FILE"
    return 0
  fi
  echo "unknown"
}

hysteria_record_core_version() {
  local version="$1"
  [[ "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  install -d -m 0755 /var/lib/gecko || return 1
  printf '%s\n' "$version" > "$HYSTERIA_CORE_VERSION_FILE" || return 1
  chmod 0644 "$HYSTERIA_CORE_VERSION_FILE" 2>/dev/null || true
}

hysteria_linux_arch() {
  case "$(uname -m)" in
    x86_64|amd64) echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    i386|i486|i586|i686) echo 386 ;;
    armv7l|armv7) echo armv7 ;;
    armv6l|armv6) echo armv6 ;;
    riscv64|s390x) uname -m ;;
    *) echo "Unsupported CPU architecture: $(uname -m)" >&2; return 1 ;;
  esac
}

hysteria_latest_release_info() {
  local arch release_data
  local -a curl_options=(--retry 3 --connect-timeout 15)
  (( $# == 0 )) || curl_options=("$@")
  arch="$(hysteria_linux_arch)" || return 1

  if ! command -v python3 >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1; then
      apt-get update -y >/dev/null 2>&1 && apt-get install -y python3 >/dev/null 2>&1 || {
        echo "python3 is required to query Hysteria releases." >&2
        return 1
      }
    else
      echo "python3 is required to query Hysteria releases." >&2
      return 1
    fi
  fi

  release_data="$(
    curl -fsSL "${curl_options[@]}" \
      -H 'Accept: application/vnd.github+json' \
      -H 'X-GitHub-Api-Version: 2022-11-28' \
      -H 'Cache-Control: no-cache' \
      -H 'User-Agent: GECKO-Hysteria-updater' \
      'https://api.github.com/repos/apernet/hysteria/releases?per_page=20' |
    python3 -c '
import json, sys
arch = sys.argv[1]
asset_name = "hysteria-linux-" + arch
try:
    releases = json.load(sys.stdin)
except Exception:
    sys.exit(1)

matches = []
for release in releases:
    tag = release.get("tag_name", "")
    if release.get("draft") or release.get("prerelease") or not tag.startswith("app/v"):
        continue
    for asset in release.get("assets", []):
        if asset.get("name") == asset_name:
            matches.append((
                release.get("published_at", ""),
                tag,
                asset.get("browser_download_url", ""),
                asset.get("digest") or "",
            ))
            break

if not matches:
    sys.exit(2)
matches.sort(key=lambda x: x[0], reverse=True)
_, tag, url, digest = matches[0]
print("\t".join((tag, url, digest)))
' "$arch"
  )" || return 1
  [[ -n "$release_data" ]] || { echo "No compatible stable Hysteria release found." >&2; return 1; }
  printf '%s\n' "$release_data"
}

hysteria_latest_version() {
  local info tag url digest
  info="$(hysteria_latest_release_info)" || return 1
  IFS=$'\t' read -r tag url digest <<<"$info"
  [[ "$tag" =~ ^app/v[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  echo "${tag#app/}"
}

update_hysteria2_gecko_core() {
  local bin="/usr/local/bin/hysteria" info tag url digest latest current
  local tmp_dir new_bin backup_bin expected_sha actual_sha downloaded_version current_sha
  local digest_verified="false" was_active="false"

  clear
  echo "======================================================="
  echo " Hysteria2 Core Update - Preserve Config / Accounts"
  echo "======================================================="
  [[ "$(id -u)" -eq 0 ]] || { echo "Please run as root."; return 1; }
  [[ -x "$bin" ]] || { echo "Hysteria core is not installed yet."; return 1; }

  current="$(hysteria_core_version)"
  echo "Current Core: $current"
  echo "Checking official apernet/hysteria stable releases..."

  info="$(hysteria_latest_release_info)" || { echo "Could not determine latest Hysteria release."; return 1; }
  IFS=$'\t' read -r tag url digest <<<"$info"
  latest="${tag#app/}"
  echo "Latest Core : $latest"

  if [[ "$current" == "$latest" ]]; then
    echo "Already latest. No files were changed."
    return 0
  fi

  if [[ "$digest" =~ ^sha256:([0-9A-Fa-f]{64})$ ]]; then
    expected_sha="${BASH_REMATCH[1],,}"
    current_sha="$(sha256sum "$bin" 2>/dev/null | awk '{print $1}')"
    if [[ -n "$current_sha" && "$current_sha" == "$expected_sha" ]]; then
      hysteria_record_core_version "$latest" || true
      echo "Installed binary SHA-256 already matches $latest."
      echo "Core version recorded as: $latest"
      return 0
    fi
  fi

  tmp_dir="$(mktemp -d /tmp/gecko-hysteria-core.XXXXXX)" || return 1
  new_bin="$tmp_dir/hysteria.new"
  backup_bin="$tmp_dir/hysteria.old"

  if ! curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$new_bin" "$url"; then
    rm -rf "$tmp_dir"
    echo "Core download failed. Existing installation is unchanged."
    return 1
  fi
  chmod 0755 "$new_bin"

  if [[ "$digest" =~ ^sha256:([0-9A-Fa-f]{64})$ ]]; then
    expected_sha="${BASH_REMATCH[1],,}"
    actual_sha="$(sha256sum "$new_bin" | awk '{print $1}')"
    if [[ "$actual_sha" != "$expected_sha" ]]; then
      rm -rf "$tmp_dir"
      echo "SHA-256 verification failed. Existing installation is unchanged."
      return 1
    fi
    digest_verified="true"
    echo "SHA-256 verified."
  fi

  downloaded_version="$(hysteria_version_from_binary "$new_bin" 2>/dev/null || true)"
  if [[ -n "$downloaded_version" && "$downloaded_version" != "$latest" ]]; then
    rm -rf "$tmp_dir"
    echo "Downloaded binary reports $downloaded_version but release metadata says $latest. Existing installation is unchanged."
    return 1
  fi
  if [[ -z "$downloaded_version" && "$digest_verified" != "true" ]]; then
    rm -rf "$tmp_dir"
    echo "Could not verify downloaded core version and GitHub did not provide a SHA-256 digest. Existing installation is unchanged."
    return 1
  fi
  if [[ -z "$downloaded_version" ]]; then
    echo "Version command is not parseable on this server; trusted official SHA-256 verification instead."
  fi

  cp -a "$bin" "$backup_bin" || { rm -rf "$tmp_dir"; return 1; }
  systemctl is-active --quiet hysteria2-gecko.service && was_active="true"

  if ! install -m 0755 "$new_bin" "$bin"; then
    rm -rf "$tmp_dir"
    echo "Could not replace Hysteria core. Existing binary is unchanged."
    return 1
  fi

  if [[ "$was_active" == "true" ]]; then
    if ! systemctl restart hysteria2-gecko.service || ! systemctl is-active --quiet hysteria2-gecko.service; then
      echo "New core failed to start. Rolling back old core..."
      install -m 0755 "$backup_bin" "$bin" || true
      systemctl restart hysteria2-gecko.service >/dev/null 2>&1 || true
      rm -rf "$tmp_dir"
      echo "Rollback completed. Core: $(hysteria_core_version)"
      return 1
    fi
  fi

  hysteria_record_core_version "$latest" || true
  gecko_configure_hysteria_service_logging >/dev/null 2>&1 || true
  rm -rf "$tmp_dir"
  echo "Update successful."
  echo "Core Before: $current"
  echo "Core After : $(hysteria_core_version)"
  echo "Config/accounts preserved: /etc/hysteria2 was not modified."
}

# SHA-256 of the leaf certificate, encoded as 64 hexadecimal characters.
hysteria2_certificate_pin() {
  local fingerprint
  fingerprint="$(openssl x509 -in "$1" -noout -fingerprint -sha256 2>/dev/null)" || {
    echo "Could not read Hysteria2 certificate fingerprint." >&2
    return 1
  }
  fingerprint="${fingerprint#*=}"
  fingerprint="${fingerprint//:/}"
  fingerprint="${fingerprint,,}"
  [[ "$fingerprint" =~ ^[0-9a-f]{64}$ ]] || {
    echo "Invalid Hysteria2 SHA-256 certificate fingerprint." >&2
    return 1
  }
  printf '%s\n' "$fingerprint"
}

# Match the native Gecko bounds: 1 <= minPacketSize <= maxPacketSize <= 2048.
hysteria2_choose_gecko_packet_sizes() {
  local value default_max=1200
  GECKO_MIN=512
  GECKO_MAX=1200
  echo
  echo "Gecko handshake packet sizes (bytes):"
  echo "Choose a range from 1 to 2048; maximum must be at least minimum."
  while true; do
    read -rp "Minimum packet size [512]: " value || return 1
    value="${value:-512}"
    if [[ "$value" =~ ^[0-9]{1,4}$ ]] && ((10#$value >= 1 && 10#$value <= 2048)); then
      GECKO_MIN=$((10#$value))
      break
    fi
    echo "Invalid minimum packet size. Enter a whole number from 1 to 2048."
  done
  ((GECKO_MIN > default_max)) && default_max="$GECKO_MIN"
  while true; do
    read -rp "Maximum packet size [$default_max]: " value || return 1
    value="${value:-$default_max}"
    if [[ "$value" =~ ^[0-9]{1,4}$ ]] && ((10#$value >= GECKO_MIN && 10#$value <= 2048)); then
      GECKO_MAX=$((10#$value))
      break
    fi
    echo "Invalid maximum packet size. Enter a whole number from $GECKO_MIN to 2048."
  done
}

# Native BBR profiles are supported by Hysteria2 2.8.0 and newer.
hysteria2_choose_bbr_profile() {
  local version="${1#v}" choice minor
  HY2_BBR_PROFILE="standard"
  HY2_CONGESTION_CONFIG=""
  if [[ ! "$version" =~ ^2\.([0-9]+)\.[0-9]+$ ]]; then
    echo "Cannot determine BBR profile support for version: $version" >&2
    return 1
  fi
  minor="${BASH_REMATCH[1]}"
  if (( 10#$minor < 8 )); then
    echo "Hysteria2 $version does not support configurable BBR profiles (requires 2.8.0+)."
    echo "Keeping this version's default congestion control."
    return 0
  fi

  echo
  echo "Hysteria2 BBR profile:"
  echo "  1) standard (default)"
  echo "  2) conservative"
  echo "  3) aggressive"
  echo "This profile controls server sending; it is not negotiated with clients."
  echo "It applies when BBR is used; client bandwidth settings can select Brutal."
  while true; do
    read -rp "Choose BBR profile [1]: " choice || return 1
    case "${choice:-1}" in
      1|standard) HY2_BBR_PROFILE="standard"; break ;;
      2|conservative) HY2_BBR_PROFILE="conservative"; break ;;
      3|aggressive) HY2_BBR_PROFILE="aggressive"; break ;;
      *) echo "Invalid BBR profile. Choose 1, 2 or 3." ;;
    esac
  done
  HY2_CONGESTION_CONFIG="congestion:
  type: bbr
  bbrProfile: $HY2_BBR_PROFILE"
}

# Native ACME keeps certificates renewed and reloads them in memory. Do not pin
# a renewable leaf certificate in share links: its fingerprint changes on renewal.
hysteria2_choose_certificate() {
  local choice
  HY2_TLS_MODE="selfsigned"
  HY2_ACME_EMAIL=""
  HY2_ACME_TYPE="http"
  HY2_ACME_PORT=80
  echo
  echo "TLS certificate:"
  echo "  1) Self-signed (default)"
  echo "  2) Let's Encrypt (own domain, automatic renewal)"
  while true; do
    read -rp "Choose certificate [1]: " choice || return 1
    case "${choice:-1}" in
      1) break ;;
      2) HY2_TLS_MODE="letsencrypt"; break ;;
      *) echo "Invalid certificate choice. Choose 1 or 2." ;;
    esac
  done
  if [[ "$HY2_TLS_MODE" == "letsencrypt" ]]; then
    echo "Point the domain's A/AAAA records to this server (DNS only, no CDN proxy)."
    read -rp "Your domain / SNI: " HY2_SNI || return 1
  else
    read -rp "SNI / certificate CN [www.google.com]: " HY2_SNI || return 1
    HY2_SNI="${HY2_SNI:-www.google.com}"
  fi
  HY2_SNI="${HY2_SNI,,}"
  xhttp_is_hostname "$HY2_SNI" || { echo "Invalid domain. Enter a hostname, not an IP address or URL."; return 1; }
  [[ "$HY2_TLS_MODE" == "letsencrypt" ]] || return 0

  read -rp "ACME account email (optional): " HY2_ACME_EMAIL || return 1
  if [[ -n "$HY2_ACME_EMAIL" && ! "$HY2_ACME_EMAIL" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]]; then
    echo "Invalid email address."
    return 1
  fi
  echo "ACME validation:"
  echo "  1) HTTP-01: TCP 80 (default)"
  echo "  2) TLS-ALPN-01: TCP 443 (separate from the Hysteria UDP port)"
  while true; do
    read -rp "Choose validation [1]: " choice || return 1
    case "${choice:-1}" in
      1) break ;;
      2) HY2_ACME_TYPE="tls"; HY2_ACME_PORT=443; break ;;
      *) echo "Invalid validation choice. Choose 1 or 2." ;;
    esac
  done
  echo "TCP $HY2_ACME_PORT must remain available and reachable for issuance and renewal."
  echo "Let's Encrypt certificates are renewed automatically before expiry, not on day 90."
  echo "Continuing with Let's Encrypt accepts its subscriber agreement."
}

hysteria2_acme_preflight() {
  local domain="$1" port="$2"
  python3 - "$domain" "$port" <<'PY_HY2_ACME_PREFLIGHT'
import errno, socket, sys
domain, port = sys.argv[1], int(sys.argv[2])
try:
    socket.getaddrinfo(domain, None, type=socket.SOCK_STREAM)
except OSError as e:
    print(f'Cannot resolve {domain}: {e}', file=sys.stderr)
    sys.exit(1)
for family, addr in [(socket.AF_INET, '0.0.0.0'), (socket.AF_INET6, '::')]:
    try:
        with socket.socket(family, socket.SOCK_STREAM) as sock:
            if family == socket.AF_INET6:
                sock.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
            sock.bind((addr, port))
    except OSError as e:
        if family == socket.AF_INET6 and e.errno in (errno.EAFNOSUPPORT, errno.EADDRNOTAVAIL):
            continue
        print(f'ACME TCP port {port} is unavailable: {e}. Choose the other validation method or free the port.', file=sys.stderr)
        sys.exit(1)
PY_HY2_ACME_PREFLIGHT
}

hysteria2_tls_config() {
  local dir="$1" sni_yaml email_yaml dir_yaml
  if [[ "$HY2_TLS_MODE" == "letsencrypt" ]]; then
    sni_yaml="$(python3 -c 'import sys,json; print(json.dumps(sys.argv[1]))' "$HY2_SNI")" || return 1
    email_yaml="$(python3 -c 'import sys,json; print(json.dumps(sys.argv[1]))' "$HY2_ACME_EMAIL")" || return 1
    dir_yaml="$(python3 -c 'import sys,json; print(json.dumps(sys.argv[1]))' "$dir/acme")" || return 1
    cat <<EOF_HY2_ACME
acme:
  domains:
    - $sni_yaml
  email: $email_yaml
  ca: letsencrypt
  dir: $dir_yaml
  type: $HY2_ACME_TYPE
EOF_HY2_ACME
  else
    cat <<EOF_HY2_TLS
tls:
  cert: $dir/server.crt
  key: $dir/server.key
  sniGuard: disable
EOF_HY2_TLS
  fi
}

hysteria2_link_tls_parameters() {
  if [[ "$1" == "letsencrypt" ]]; then
    printf 'insecure=0&allowInsecure=0'
  else
    [[ "$2" =~ ^[0-9a-f]{64}$ ]] || return 1
    printf 'insecure=1&allowInsecure=1&pinSHA256=%s' "$2"
  fi
}

# ACME issuance happens during startup, after the UDP socket has been bound.
# Wait for the certificate as well as the service; a listening socket alone
# does not prove that issuance succeeded. Existing ACME state is reused on repair.
hysteria2_wait_acme_certificate() {
  local dir="$1" domain="$2" timeout="${3:-180}" deadline cert
  deadline=$((SECONDS + timeout))
  while ((SECONDS < deadline)); do
    while IFS= read -r cert; do
      # x509 -checkhost prints a mismatch but can still return exit status 0.
      # verify checks both the requested hostname and certificate validity.
      if openssl verify -partial_chain -trusted "$cert" -verify_hostname "$domain" "$cert" >/dev/null 2>&1; then
        sleep 1
        if systemctl is-active --quiet hysteria2-gecko.service; then
          echo "Let's Encrypt certificate ready for $domain."
          return 0
        fi
      fi
    done < <(find "$dir/acme/certificates" -type f -name "$domain.crt" 2>/dev/null)
    if [[ "$(systemctl show hysteria2-gecko.service -p NRestarts --value)" != 0 ]]; then
      break
    fi
    sleep 2
  done
  echo "Certificate issuance/startup did not complete. No new client link was generated."
  echo "Check DNS and inbound TCP $HY2_ACME_PORT; keep this port available for renewals."
  echo "Inspect: journalctl -u hysteria2-gecko.service -n 50 --no-pager"
  return 1
}

# Hysteria Realms runs alongside the direct Hysteria service.
HY2_REALM_HUB_DIR="/etc/hysteria-realm-server"
HY2_REALM_HUB_UNIT="hysteria-realm-server.service"
HY2_REALM_DIR="/etc/hysteria2-realm"
HY2_REALM_UNIT="hysteria2-realm.service"
HY2_REALM_RENEW_HOOK="/etc/letsencrypt/renewal-hooks/deploy/gecko-hysteria-realm"

hysteria_realm_lock() {
  [[ "$(id -u)" -eq 0 ]] || { echo "Please run as root."; return 1; }
  systemctl show -p SystemState --value >/dev/null 2>&1 || { echo "A running systemd is required."; return 1; }
  exec 9>/run/gecko-hysteria-realm.lock || return 1
  flock -n 9 || { echo "Another Realm operation is in progress."; return 1; }
}

hysteria_realm_download() {
  local url="$1" digest="$2" file="$3"
  shift 3
  local -a curl_options=(--retry 2 --connect-timeout 10 --max-time 120)
  (( $# == 0 )) || curl_options=("$@")
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ && "$url" == https://github.com/* ]] || {
    echo "Missing or invalid SHA-256 metadata for the official release." >&2
    return 1
  }
  curl -fsSL "${curl_options[@]}" --proto '=https' --proto-redir '=https' \
    -o "$file" "$url" &&
    hysteria_realm_verify_digest "$digest" "$file" || {
      echo "Download or SHA-256 verification failed." >&2
      return 1
    }
  chmod 0755 "$file"
}

hysteria_realm_verify_digest() {
  [[ "$1" =~ ^sha256:[0-9a-f]{64}$ ]] &&
    printf '%s  %s\n' "${1#sha256:}" "$2" | sha256sum --check --status
}

hysteria_realm_publish() {
  local stage="$1" dir="$2" unit="$3" unit_file="/etc/systemd/system/$3"
  [[ ! -e "$dir" && ! -L "$dir" && ! -e "$unit_file" && ! -L "$unit_file" ]] || {
    echo "Realm files already exist. Use the Realm menu to manage or remove them."
    return 1
  }
  mv -T -- "$stage" "$dir" || return 1
  if mv -- "$dir/service" "$unit_file" &&
    systemctl daemon-reload && systemctl enable --now "$unit"; then
    return 0
  fi
  hysteria_realm_remove_files "$dir" "$unit"
  return 1
}

hysteria_realm_remove_files() {
  local dir="$1" unit="$2"
  if [[ -f "/etc/systemd/system/$unit" ]]; then
    systemctl disable --now "$unit" || return 1
    rm -- "/etc/systemd/system/$unit" || return 1
  fi
  rm -rf -- "$dir" && systemctl daemon-reload
}

hysteria_realm_valid_port() {
  [[ "$1" =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 ))
}

hysteria_realm_tls_files() {
  local name="$1" cert="$2" key="$3" cert_pub key_pub
  [[ "$cert" == /* && "$key" == /* && -f "$cert" && -f "$key" ]] || {
    echo "Enter absolute paths to the full certificate chain and its private key." >&2
    return 1
  }
  openssl verify -purpose sslserver -verify_hostname "$name" -untrusted "$cert" "$cert" >/dev/null || return 1
  cert_pub="$(openssl x509 -in "$cert" -noout -pubkey)" &&
    key_pub="$(openssl pkey -in "$key" -passin pass: -pubout)" &&
    [[ "$cert_pub" == "$key_pub" ]] || {
      echo "The certificate and unencrypted private key must match." >&2
      return 1
    }
}

hysteria_realm_renew_hook() (
  [[ -d /etc/letsencrypt ]] || return 0
  local stage
  stage="$(mktemp /etc/letsencrypt/.gecko-realm.XXXXXX)" || return 1
  trap 'rm -f -- "$stage"' EXIT
  cat >"$stage" <<'EOF' || return 1
#!/bin/sh
[ -n "${RENEWED_LINEAGE:-}" ] || exit 0
result=0
if [ "$RENEWED_LINEAGE/fullchain.pem" -ef /etc/hysteria-realm-server/server.crt ]; then
  systemctl try-restart hysteria-realm-server.service || result=1
fi
if [ "$RENEWED_LINEAGE/fullchain.pem" -ef /etc/hysteria2-realm/server.crt ]; then
  systemctl try-restart hysteria2-realm.service || result=1
fi
exit "$result"
EOF
  install -d -m 0755 /etc/letsencrypt/renewal-hooks/deploy &&
    chmod 0755 "$stage" && mv -- "$stage" "$HY2_REALM_RENEW_HOOK"
)

hysteria_realm_install_hub() (
  local domain port endpoint mode cert key token stage arch release url digest sockets tries
  local cert_default=1 cert_name webroot http_listener
  local -a acme_args
  hysteria_realm_lock || return 1
  if [[ -e "$HY2_REALM_HUB_DIR" || -e "/etc/systemd/system/$HY2_REALM_HUB_UNIT" ]]; then
    echo "Realm rendezvous is already installed. Use the Realm menu to manage it."
    return 1
  fi
  case "$(uname -m)" in
    x86_64|amd64) arch=amd64 ;;
    aarch64|arm64) arch=arm64 ;;
    *) echo "Official Realm rendezvous binaries are available for amd64 and arm64."; return 1 ;;
  esac
  gecko_ensure_system_tools curl jq openssl ss sha256sum || return 1

  read -rp "Realm DNS hostname: " domain || return 1
  xhttp_is_hostname "$domain" || { echo "Enter a valid DNS hostname."; return 1; }
  domain="${domain,,}"
  read -rp "Realm HTTPS port [443]: " port || return 1
  port="${port:-443}"
  hysteria_realm_valid_port "$port" || { echo "Invalid TCP port."; return 1; }
  port="$((10#$port))"
  sockets="$(ss -H -ltn "sport = :$port")" || return 1
  [[ -z "$sockets" ]] || { echo "TCP $port is already in use. Choose a free port, such as 8443."; return 1; }
  endpoint="$domain"
  [[ "$port" == 443 ]] || endpoint="$domain:$port"

  http_listener="$(ss -H -ltn 'sport = :80')" || return 1
  if [[ "$port" == 80 ]]; then
    cert_default=2
  elif [[ -n "$http_listener" ]]; then
    cert_default=3
    echo "TCP 80 is already in use. Webroot can issue a certificate through the existing web server."
  fi
  echo "HTTPS certificate"
  echo " 1) Let's Encrypt standalone (free TCP 80)"
  echo " 2) Existing certificate and key"
  echo " 3) Let's Encrypt Webroot (existing web server on TCP 80)"
  read -rp "Choose [$cert_default]: " mode || return 1
  mode="${mode:-$cert_default}"
  if [[ "$mode" == 1 && -n "$http_listener" ]]; then
    echo "Switching to Webroot to keep the TCP 80 listener running."
    mode=3
  fi
  case "$mode" in
    1|3)
      [[ "$port" != 80 ]] || {
        echo "Let's Encrypt HTTP-01 needs TCP 80 for renewal. Choose a different Realm HTTPS port or use an existing certificate."
        return 1
      }
      if [[ "$mode" == 3 ]]; then
        read -rp "Absolute webroot path serving http://$domain/.well-known/acme-challenge/: " webroot || return 1
        [[ "$webroot" == /* && -d "$webroot" ]] || {
          echo "Enter the existing web server's absolute document root for $domain."
          return 1
        }
        acme_args=(--webroot --webroot-path "$webroot")
        # Keep renewal settings separate from older standalone installations.
        cert_name="gecko-realm-webroot-$domain"
      else
        acme_args=(--standalone)
        cert_name="gecko-realm-$domain"
      fi
      gecko_ensure_system_tools certbot || return 1
      certbot certonly "${acme_args[@]}" --non-interactive --agree-tos --keep-until-expiring \
        --register-unsafely-without-email --cert-name "$cert_name" -d "$domain" || return 1
      cert="/etc/letsencrypt/live/$cert_name/fullchain.pem"
      key="/etc/letsencrypt/live/$cert_name/privkey.pem"
      ;;
    2)
      read -rp "Full certificate chain path: " cert || return 1
      read -rp "Private key path: " key || return 1
      ;;
    *) echo "Invalid certificate option."; return 1 ;;
  esac
  hysteria_realm_tls_files "$domain" "$cert" "$key" || return 1
  token="$(openssl rand -hex 32)" || return 1

  release="$(curl -fsSL --retry 2 --connect-timeout 10 --max-time 30 \
    'https://api.github.com/repos/HyNetworks/hysteria-realm-server/releases/latest' |
    jq -er --arg name "hysteria-realm-server-linux-$arch" \
      '.assets[] | select(.name == $name) | [.browser_download_url, .digest] | @tsv')" || {
      echo "Could not find the official Realm release for $arch."
      return 1
    }
  IFS=$'\t' read -r url digest <<<"$release"
  stage="$(mktemp -d /etc/.gecko-realm-hub.XXXXXX)" || return 1
  trap 'rm -rf -- "$stage"' EXIT
  umask 077
  hysteria_realm_download "$url" "$digest" "$stage/realm-server" || return 1
  ln -s -- "$cert" "$stage/server.crt" && ln -s -- "$key" "$stage/server.key" || return 1
  printf 'HYSTERIA_REALM_TOKEN=%s\nHYSTERIA_REALM_LISTEN=:%s\n' "$token" "$port" >"$stage/service.env" &&
    printf '%s\n' "$endpoint" >"$stage/endpoint" || return 1
  chmod 0755 "$stage" || return 1
  cat >"$stage/service" <<EOF || return 1
[Unit]
Description=Hysteria Realm HTTPS rendezvous
Wants=network-online.target
After=network-online.target

[Service]
Type=exec
EnvironmentFile=$HY2_REALM_HUB_DIR/service.env
LoadCredential=server.crt:$HY2_REALM_HUB_DIR/server.crt
LoadCredential=server.key:$HY2_REALM_HUB_DIR/server.key
ExecStart=/bin/sh -c 'exec $HY2_REALM_HUB_DIR/realm-server --cert "\$\${CREDENTIALS_DIRECTORY}/server.crt" --key "\$\${CREDENTIALS_DIRECTORY}/server.key"'
DynamicUser=yes
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
Restart=on-failure
RestartSec=3s

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$stage/service" || return 1
  hysteria_realm_publish "$stage" "$HY2_REALM_HUB_DIR" "$HY2_REALM_HUB_UNIT" || return 1
  for ((tries=0; tries<10; tries++)); do
    if curl --silent --noproxy '*' --max-time 2 --resolve "$domain:$port:127.0.0.1" \
      --output /dev/null "https://$endpoint/"; then
      break
    fi
    sleep 1
  done
  if (( tries == 10 )); then
    echo "Realm HTTPS did not pass the local certificate and listener check."
    journalctl -u "$HY2_REALM_HUB_UNIT" -n 12 --no-pager
    hysteria_realm_remove_files "$HY2_REALM_HUB_DIR" "$HY2_REALM_HUB_UNIT"
    return 1
  fi

  hysteria_realm_renew_hook || echo "Warning: Could not install the certificate renewal restart hook."
  printf 'Realm HTTPS is ready. Allow inbound TCP %s in the firewall.\n' "$port"
  hysteria_realm_show_hub
)

hysteria_realm_show_hub() {
  local key token
  [[ -r "$HY2_REALM_HUB_DIR/endpoint" && -r "$HY2_REALM_HUB_DIR/service.env" ]] || {
    echo "Realm rendezvous is not installed."
    return 1
  }
  IFS='=' read -r key token <"$HY2_REALM_HUB_DIR/service.env" || return 1
  [[ "$key" == HYSTERIA_REALM_TOKEN && -n "$token" ]] || return 1
  printf 'Realm endpoint: %s\nPrivate token: %s\n' "$(<"$HY2_REALM_HUB_DIR/endpoint")" "$token"
}

hysteria_realm_core_supports() {
  local version="$1" minimum="$2"
  [[ "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ &&
    "$(printf '%s\n' "$minimum" "$version" | sort -V | head -n 1)" == "$minimum" ]]
}

hysteria_realm_pinned_core() {
  local arch digest version=v2.14.0
  arch="$(hysteria_linux_arch)" || return 1
  # Official GitHub release asset digests used when the release API cannot be reached.
  case "$arch" in
    amd64) digest=fc25edff9948708cb00a4ff01f3bccde677660aca050133bb1ad46c6860362d2 ;;
    arm64) digest=e7c52241299fe85aba11e9d36e85d8d88ddbb5799ac0e33d272219d20e313bab ;;
    386) digest=a30c618690b4aecf521c10ea2ec199aa13cff54696d3cecd5fa4502abdb2985a ;;
    riscv64) digest=b506a84bfc8ca80af612917e533698d96120ca4e0749a19aafbab47b5c9eeb0f ;;
    s390x) digest=c001e9bfa2126d96b12d6408d0b4d5d7efeccf446ecb11dd63750100c7ead85f ;;
    *) return 1 ;;
  esac
  printf 'app/%s\thttps://github.com/HyNetworks/hysteria/releases/download/app/%s/hysteria-linux-%s\tsha256:%s\n' \
    "$version" "$version" "$arch" "$digest"
}

hysteria_realm_ssh_core() {
  local target="$1" url="$2" digest="$3" realm_host="$4"
  local answer host username port
  read -rp "Download automatically through SSH on the Realm server? [Y/n]: " answer || return 1
  case "${answer,,}" in ""|y|yes) ;; *) return 1 ;; esac
  gecko_ensure_system_tools ssh || return 1
  read -rp "Realm SSH address [$realm_host]: " host || return 1
  host="${host:-$realm_host}"
  read -rp "Realm SSH user [root]: " username || return 1
  username="${username:-root}"
  read -rp "Realm SSH port [22]: " port || return 1
  port="${port:-22}"
  [[ "$host" =~ ^[[:alnum:]][[:alnum:].:-]*$ && "$username" =~ ^[[:alnum:]_][[:alnum:]_.-]*$ ]] &&
    hysteria_realm_valid_port "$port" || { echo "Invalid SSH address, username or port."; return 1; }
  [[ "$url" =~ ^https://github\.com/[[:alnum:]_.%-]+(/[[:alnum:]_.%-]+)+$ ]] || return 1
  ssh -T -o StrictHostKeyChecking=ask -o ConnectTimeout=8 -o ConnectionAttempts=1 \
    -p "$((10#$port))" -l "$username" -- "$host" \
    "curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 90 -- '$url'" \
    >"$target" && hysteria_realm_verify_digest "$digest" "$target" && chmod 0755 "$target" || {
      echo "Realm SSH download or SHA-256 verification failed."
      return 1
    }
}

hysteria_realm_auto_core() {
  local target="$1" minimum="$2" realm_host="$3" info="" pinned tag url digest version last_url=""
  gecko_ensure_system_tools sha256sum || return 1
  pinned="$(hysteria_realm_pinned_core || true)"
  if command -v python3 >/dev/null 2>&1; then
    echo "Checking the official Hysteria release on GitHub..."
    info="$(hysteria_latest_release_info --connect-timeout 6 --max-time 12 || true)"
  fi
  if [[ -n "$info" ]]; then
    IFS=$'\t' read -r tag url digest <<<"$info"
    if [[ "$tag" == app/* && "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] &&
      hysteria_realm_core_supports "${tag#app/}" "$minimum"; then
      last_url="$url"
      if hysteria_realm_download "$url" "$digest" "$target" --connect-timeout 8 --max-time 90 &&
        version="$(hysteria_version_from_binary "$target")" && [[ "$version" == "${tag#app/}" ]]; then
        return 0
      fi
      [[ -n "$pinned" ]] || pinned="$info"
    fi
  fi
  [[ -n "$pinned" ]] || { echo "No verified fallback Core for this CPU architecture."; return 1; }
  IFS=$'\t' read -r tag url digest <<<"$pinned"
  hysteria_realm_core_supports "${tag#app/}" "$minimum" || return 1
  if [[ "$url" != "$last_url" ]]; then
    printf 'Trying the official %s download directly.\n' "${tag#app/}"
    if hysteria_realm_download "$url" "$digest" "$target" --connect-timeout 8 --max-time 90 &&
      version="$(hysteria_version_from_binary "$target")" && [[ "$version" == "${tag#app/}" ]]; then
      return 0
    fi
  fi
  hysteria_realm_ssh_core "$target" "$url" "$digest" "$realm_host" &&
    version="$(hysteria_version_from_binary "$target")" && [[ "$version" == "${tag#app/}" ]]
}

hysteria_realm_prepare_core() {
  local target="$1" minimum="$2" realm_host="$3" installed="/usr/local/bin/hysteria" current=""
  local choice default=2 source version
  if [[ ! -x "$installed" ]]; then
    installed="$(type -P hysteria || true)"
  fi
  current="$(hysteria_version_from_binary "$installed" || true)"
  if hysteria_realm_core_supports "$current" "$minimum"; then
    default=1
    printf ' 1) Use installed Hysteria Core (%s)\n' "$current"
  fi
  echo " 2) Download an official Hysteria Core automatically"
  echo " 3) Use an official Hysteria binary already copied to this server"
  read -rp "Hysteria Core source [$default]: " choice || return 1
  choice="${choice:-$default}"

  if [[ "$choice" == 2 ]]; then
    hysteria_realm_auto_core "$target" "$minimum" "$realm_host" && return 0
    echo "Could not fetch and verify the official Hysteria Core. You can continue with a local binary."
    choice=3
  fi

  case "$choice" in
    1)
      hysteria_realm_core_supports "$current" "$minimum" || {
        echo "No compatible Hysteria Core was found. Realm needs $minimum or later for these settings."
        return 1
      }
      source="$installed"
      ;;
    3)
      read -rp "Path to the official Hysteria binary (blank to cancel): " source || return 1
      [[ -n "$source" ]] || return 1
      [[ -f "$source" && -r "$source" ]] || { echo "The Hysteria binary is not readable."; return 1; }
      ;;
    *) echo "Invalid Hysteria Core source."; return 1 ;;
  esac

  # Install an independent copy with a process name separate from direct Hysteria.
  install -m 0755 -- "$source" "$target" || return 1
  version="$(hysteria_version_from_binary "$target" || true)"
  hysteria_realm_core_supports "$version" "$minimum" || {
    echo "Use a Hysteria Linux binary for this server's CPU architecture, version $minimum or later."
    return 1
  }
  printf 'Using local Hysteria Core %s.\n' "$version"
}

hysteria_realm_install_backend() (
  local endpoint domain port token encoded_token name auth stage mode sni="" cert key pin=""
  local minimum_version=v2.9.0 version uri link tls_query invocation tries
  local obfs_type="" obfs_password obfs_config="" obfs_query=""
  hysteria_realm_lock || return 1
  if [[ -e "$HY2_REALM_DIR" || -e "/etc/systemd/system/$HY2_REALM_UNIT" ]]; then
    echo "Hysteria 2 Realm is already installed. Use the Realm menu to manage it."
    return 1
  fi
  gecko_ensure_system_tools curl jq openssl || return 1
  read -rp "Realm endpoint (hostname or hostname:port): " endpoint || return 1
  domain="${endpoint%%:*}"
  xhttp_is_hostname "$domain" || { echo "Enter a valid Realm DNS hostname."; return 1; }
  port=443
  if [[ "$endpoint" == *:* ]]; then
    port="${endpoint#*:}"
    hysteria_realm_valid_port "$port" || { echo "Invalid TCP port."; return 1; }
    port="$((10#$port))"
  fi
  endpoint="${domain,,}"
  [[ "$port" == 443 ]] || endpoint="$endpoint:$port"
  curl -sS --noproxy '*' --max-time 10 --output /dev/null "https://$endpoint/" || return 1

  read -rsp "Private Realm token: " token || return 1
  printf '\n'
  [[ -n "$token" && "$token" != *[[:cntrl:]]* ]] || { echo "Invalid Realm token."; return 1; }
  encoded_token="$(printf '%s' "$token" | jq -sRr @uri)" || return 1
  name="$(openssl rand -hex 12)" && auth="$(openssl rand -hex 24)" || return 1
  uri="realm://$encoded_token@$endpoint/$name"

  stage="$(mktemp -d /etc/.gecko-realm-hy2.XXXXXX)" || return 1
  trap 'rm -rf -- "$stage"' EXIT
  umask 077
  read -rp "Hysteria TLS: 1) Generate a pinned certificate  2) Use a trusted certificate [1]: " mode || return 1
  case "${mode:-1}" in
    1)
      openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
        -subj "/CN=$name" -keyout "$stage/server.key" -out "$stage/server.crt" || return 1
      pin="$(hysteria2_certificate_pin "$stage/server.crt")" || return 1
      tls_query="insecure=1&pinSHA256=$pin"
      ;;
    2)
      read -rp "Hysteria certificate DNS name (SNI): " sni || return 1
      xhttp_is_hostname "$sni" || { echo "Enter a valid Hysteria certificate DNS name."; return 1; }
      read -rp "Full certificate chain path: " cert || return 1
      read -rp "Private key path: " key || return 1
      hysteria_realm_tls_files "$sni" "$cert" "$key" || return 1
      ln -s -- "$cert" "$stage/server.crt" && ln -s -- "$key" "$stage/server.key" || return 1
      tls_query="sni=$sni"
      ;;
    *) echo "Invalid certificate option."; return 1 ;;
  esac
  read -rp "Hysteria obfuscation: 1) Off  2) Salamander  3) Gecko [1]: " mode || return 1
  case "${mode:-1}" in
    1) ;;
    2) obfs_type=salamander ;;
    3) obfs_type=gecko; minimum_version=v2.9.2 ;;
    *) echo "Invalid obfuscation option."; return 1 ;;
  esac
  if [[ -n "$obfs_type" ]]; then
    obfs_password="$(openssl rand -hex 24)" || return 1
    printf -v obfs_config 'obfs:\n  type: %s\n  %s:\n    password: "%s"\n' \
      "$obfs_type" "$obfs_type" "$obfs_password"
    obfs_query="&obfs=$obfs_type&obfs-password=$obfs_password"
  fi
  hysteria_realm_prepare_core "$stage/hy2-realm-core" "$minimum_version" "${domain,,}" || return 1
  version="$(hysteria_version_from_binary "$stage/hy2-realm-core")" || return 1

  {
    printf 'listen: "%s"\ntls:\n  cert: server.crt\n  key: server.key\n' "$uri"
    [[ -z "$pin" ]] || printf '  sniGuard: disable\n'
    printf 'auth:\n  type: password\n  password: "%s"\n%s' "$auth" "$obfs_config"
  } >"$stage/server.yaml" || return 1
  {
    printf 'server: "%s"\nauth: "%s"\ntls:\n' "$uri" "$auth"
    if [[ -n "$pin" ]]; then
      printf '  insecure: true\n  pinSHA256: "%s"\n' "$pin"
    else
      printf '  sni: "%s"\n' "$sni"
    fi
    printf '%ssocks5:\n  listen: 127.0.0.1:1080\n' "$obfs_config"
  } >"$stage/client.yaml" || return 1
  link="hysteria2+realm://${uri#realm://}?auth=$auth&$tls_query$obfs_query#Hysteria-Realm"
  printf '%s\n' "$link" >"$stage/client.link" || return 1
  chmod 0755 "$stage" || return 1
  cat >"$stage/service" <<EOF || return 1
[Unit]
Description=Hysteria 2 Realm backend
Wants=network-online.target
After=network-online.target

[Service]
Type=exec
Environment=HYSTERIA_LOG_LEVEL=info
LoadCredential=server.yaml:$HY2_REALM_DIR/server.yaml
LoadCredential=server.crt:$HY2_REALM_DIR/server.crt
LoadCredential=server.key:$HY2_REALM_DIR/server.key
ExecStart=/bin/sh -c 'cd "\$\${CREDENTIALS_DIRECTORY}" && exec $HY2_REALM_DIR/hy2-realm-core server -c server.yaml'
DynamicUser=yes
NoNewPrivileges=yes
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$stage/service" || return 1
  hysteria_realm_publish "$stage" "$HY2_REALM_DIR" "$HY2_REALM_UNIT" || return 1
  if [[ -n "$sni" ]]; then
    hysteria_realm_renew_hook || echo "Warning: Could not install the certificate renewal restart hook."
  fi

  for ((tries=0; tries<30; tries++)); do
    invocation="$(systemctl show -p InvocationID --value "$HY2_REALM_UNIT")"
    if [[ "$invocation" =~ ^[0-9a-f]{32}$ ]] && systemctl is-active --quiet "$HY2_REALM_UNIT" &&
      journalctl -b "_SYSTEMD_INVOCATION_ID=$invocation" -o cat --no-pager | grep 'realm registered' >/dev/null; then
      echo "Hysteria $version registered with Realm successfully."
      hysteria_realm_show_client
      return
    fi
    sleep 1
  done
  echo "Realm registration has not been confirmed. Check the HTTPS endpoint, token and UDP access to STUN."
  echo "The backend will retry. See journalctl -u $HY2_REALM_UNIT for details."
  return 1
)

hysteria_realm_show_client() {
  [[ -r "$HY2_REALM_DIR/client.link" && -r "$HY2_REALM_DIR/client.yaml" ]] || {
    echo "Hysteria 2 Realm is not installed."
    return 1
  }
  printf 'Official client YAML: %s/client.yaml\nPrivate import link (apps that support hysteria2+realm):\n' "$HY2_REALM_DIR"
  cat -- "$HY2_REALM_DIR/client.link"
  printf '%s\n' "From the client network, run: hysteria client -c client.yaml" \
    "Then test traffic: curl --noproxy '' --proxy socks5h://127.0.0.1:1080 --max-time 20 https://www.cloudflare.com/cdn-cgi/trace"
}

hysteria_realm_remove() (
  local dir="$1" unit="$2" confirm
  hysteria_realm_lock || return 1
  [[ -d "$dir" || -f "/etc/systemd/system/$unit" ]] || { echo "$unit is not installed."; return 1; }
  read -rp "Remove $unit and its Realm credentials? [y/N]: " confirm || return 1
  [[ "${confirm,,}" == y ]] || return 0
  hysteria_realm_remove_files "$dir" "$unit" || return 1
  if [[ ! -d "$HY2_REALM_HUB_DIR" && ! -d "$HY2_REALM_DIR" ]]; then
    rm -f -- "$HY2_REALM_RENEW_HOOK" || return 1
  fi
  echo "Removed $unit."
)

hysteria2_realm_menu() {
  local choice
  [[ "$(id -u)" -eq 0 ]] || { echo "Please run as root."; return 1; }
  while true; do
    echo
    echo " Hysteria 2 Realms"
    echo " 1) Install HTTPS rendezvous (run on the Realm server)"
    echo " 2) Install Hysteria 2 Realm backend (run on the HY2 server)"
    echo " 3) Show Realm endpoint and token"
    echo " 4) Show client YAML path and link"
    echo " 5) Show Realm service status"
    echo " 6) Remove Realm rendezvous"
    echo " 7) Remove Hysteria 2 Realm backend"
    echo " 0) Back"
    read -rp "Choose: " choice || return 0
    case "$choice" in
      1) hysteria_realm_install_hub ;;
      2) hysteria_realm_install_backend ;;
      3) hysteria_realm_show_hub ;;
      4) hysteria_realm_show_client ;;
      5) systemctl --no-pager --lines=0 status "$HY2_REALM_HUB_UNIT" "$HY2_REALM_UNIT" ;;
      6) hysteria_realm_remove "$HY2_REALM_HUB_DIR" "$HY2_REALM_HUB_UNIT" ;;
      7) hysteria_realm_remove "$HY2_REALM_DIR" "$HY2_REALM_UNIT" ;;
      0) return 0 ;;
      *) echo "Invalid choice." ;;
    esac
  done
}

install_hysteria2_gecko_v292() {
  local HY2_PIN_SHA256="" HY2_LINK_HOST HY2_REQUESTED_VERSION
  local HY2_BBR_PROFILE HY2_CONGESTION_CONFIG HY2_TLS_MODE HY2_TLS_CONFIG HY2_TLS_QUERY
  local HY2_ACME_EMAIL HY2_ACME_TYPE HY2_ACME_PORT
  local GECKO_MIN=512 GECKO_MAX=1200 HY2_GECKO_QUERY=""
  set -e
  HYSTERIA_BIN="/usr/local/bin/hysteria"
  HYSTERIA_DIR="/etc/hysteria2"
  HYSTERIA_CONFIG="$HYSTERIA_DIR/server.yaml"
  HYSTERIA_SERVICE="/etc/systemd/system/hysteria2-gecko.service"

  detect_hysteria_arch() {
    case "$(uname -m)" in
      x86_64|amd64) echo "amd64" ;;
      aarch64|arm64) echo "arm64" ;;
      armv7l|armv7) echo "armv7" ;;
      armv6l|armv6) echo "armv6" ;;
      i386|i686) echo "386" ;;
      *) echo "unsupported" ;;
    esac
  }

  HY2_ARCH="$(detect_hysteria_arch)"
  if [ "$HY2_ARCH" = "unsupported" ]; then
    echo "Unsupported architecture: $(uname -m)"
    return 1
  fi


  echo "======================================================="
  echo " Hysteria2 + Gecko / Salamander Obfuscation Installer"
  echo "======================================================="

  if [ "$(id -u)" -ne 0 ]; then
    echo "Please run as root."
    return 1
  fi

  command -v curl >/dev/null 2>&1 || { apt update -y && apt install -y curl; }
  command -v openssl >/dev/null 2>&1 || { apt update -y && apt install -y openssl; }
  command -v python3 >/dev/null 2>&1 || { apt update -y && apt install -y python3; }

  read -rp "Hysteria2 version (e.g. 2.9.2; Enter = latest stable): " HY2_REQUESTED_VERSION
  if [[ -z "$HY2_REQUESTED_VERSION" ]]; then
    HYSTERIA_VERSION="$(hysteria_latest_version)" || {
      echo "Could not determine latest stable Hysteria core."
      return 1
    }
  elif [[ "$HY2_REQUESTED_VERSION" =~ ^2\.[0-9]+\.[0-9]+$ ]]; then
    HYSTERIA_VERSION="v$HY2_REQUESTED_VERSION"
  else
    echo "Invalid version. Use a Hysteria2 version such as 2.9.2, or leave blank."
    return 1
  fi
  HYSTERIA_URL="https://github.com/apernet/hysteria/releases/download/app%2F${HYSTERIA_VERSION}/hysteria-linux-${HY2_ARCH}"
  echo "Selected Hysteria core: $HYSTERIA_VERSION"
  hysteria2_choose_bbr_profile "$HYSTERIA_VERSION" || return 1

  read -rp "Port [2020]: " HY2_PORT
  HY2_PORT="${HY2_PORT:-2020}"
  if ! [[ "$HY2_PORT" =~ ^[0-9]+$ ]] || [ "$HY2_PORT" -lt 1 ] || [ "$HY2_PORT" -gt 65535 ]; then
    echo "Invalid port."
    return 1
  fi

  DEFAULT_AUTH="$(openssl rand -hex 16)"
  read -rp "Auth password [$DEFAULT_AUTH]: " HY2_AUTH
  HY2_AUTH="${HY2_AUTH:-$DEFAULT_AUTH}"

  echo
  echo "Obfuscation type:"
  echo "  1) Gecko (default)"
  echo "  2) Salamander"
  read -rp "Choose obfuscation type [1]: " HY2_OBFS_CHOICE
  HY2_OBFS_CHOICE="${HY2_OBFS_CHOICE:-1}"
  case "$HY2_OBFS_CHOICE" in
    1)
      HY2_OBFS_TYPE="gecko"
      HY2_OBFS_NAME="Gecko"
      HY2_DEFAULT_REMARK="HY2-GECKO"
      ;;
    2)
      HY2_OBFS_TYPE="salamander"
      HY2_OBFS_NAME="Salamander"
      HY2_DEFAULT_REMARK="HY2-SALAMANDER"
      ;;
    *)
      echo "Invalid obfuscation type."
      return 1
      ;;
  esac

  DEFAULT_OBFS="$(openssl rand -base64 18 | tr -d '=+/')"
  read -rp "$HY2_OBFS_NAME obfs password [$DEFAULT_OBFS]: " HY2_OBFS
  HY2_OBFS="${HY2_OBFS:-$DEFAULT_OBFS}"

  hysteria2_choose_certificate || return 1
  if [[ "$HY2_TLS_MODE" == "letsencrypt" ]]; then
    hysteria2_acme_preflight "$HY2_SNI" "$HY2_ACME_PORT" || return 1
  fi

  if [[ "$HY2_OBFS_TYPE" == "gecko" ]]; then
    hysteria2_choose_gecko_packet_sizes || return 1
    # v2rayN-compatible extension; these fields are not in the official URI spec.
    HY2_GECKO_QUERY="&minPacketSize=$GECKO_MIN&maxPacketSize=$GECKO_MAX"
  fi

  read -rp "Remark [$HY2_DEFAULT_REMARK]: " HY2_REMARK
  HY2_REMARK="${HY2_REMARK:-$HY2_DEFAULT_REMARK}"

  echo
  echo "Masquerade mode:"
  echo "  1) Disable / default 404"
  echo "  2) Static file website"
  echo "  3) Reverse proxy to a website"
  echo "  4) Simple string response"
  read -rp "Choose masquerade mode [3]: " MASQ_MODE
  MASQ_MODE="${MASQ_MODE:-3}"

  MASQ_CONFIG=""
  case "$MASQ_MODE" in
    1)
      echo "Masquerade disabled. Hysteria will use the default 404 behavior for normal HTTP/3 requests."
      ;;
    2)
      read -rp "Static website directory [/var/www/hysteria2-masq]: " MASQ_DIR
      MASQ_DIR="${MASQ_DIR:-/var/www/hysteria2-masq}"
      mkdir -p "$MASQ_DIR"
      if [ ! -f "$MASQ_DIR/index.html" ]; then
        cat > "$MASQ_DIR/index.html" <<'EOF_STATIC_INDEX'
<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><title>Welcome</title></head>
<body><h1>Welcome</h1></body>
</html>
EOF_STATIC_INDEX
      fi
      MASQ_DIR_YAML="$(python3 -c 'import sys,json; print(json.dumps(sys.argv[1]))' "$MASQ_DIR")"
      MASQ_CONFIG=$(cat <<EOF_MASQ

masquerade:
  type: file
  file:
    dir: $MASQ_DIR_YAML
EOF_MASQ
)
      ;;
    3)
      read -rp "Proxy target URL [https://www.google.com/]: " MASQ_URL
      MASQ_URL="${MASQ_URL:-https://www.google.com/}"
      read -rp "Rewrite Host header? [Y/n]: " MASQ_REWRITE
      MASQ_REWRITE="${MASQ_REWRITE:-Y}"
      case "$MASQ_REWRITE" in
        n|N|no|NO|No) MASQ_REWRITE_BOOL="false" ;;
        *) MASQ_REWRITE_BOOL="true" ;;
      esac
      read -rp "Allow insecure upstream TLS? [y/N]: " MASQ_INSECURE
      MASQ_INSECURE="${MASQ_INSECURE:-N}"
      case "$MASQ_INSECURE" in
        y|Y|yes|YES|Yes) MASQ_INSECURE_BOOL="true" ;;
        *) MASQ_INSECURE_BOOL="false" ;;
      esac
      MASQ_URL_YAML="$(python3 -c 'import sys,json; print(json.dumps(sys.argv[1]))' "$MASQ_URL")"
      MASQ_CONFIG=$(cat <<EOF_MASQ

masquerade:
  type: proxy
  proxy:
    url: $MASQ_URL_YAML
    rewriteHost: $MASQ_REWRITE_BOOL
    insecure: $MASQ_INSECURE_BOOL
EOF_MASQ
)
      ;;
    4)
      read -rp "Response text [hello]: " MASQ_TEXT
      MASQ_TEXT="${MASQ_TEXT:-hello}"
      read -rp "HTTP status code [200]: " MASQ_STATUS
      MASQ_STATUS="${MASQ_STATUS:-200}"
      if ! [[ "$MASQ_STATUS" =~ ^[0-9]+$ ]] || [ "$MASQ_STATUS" -lt 100 ] || [ "$MASQ_STATUS" -gt 599 ]; then
        echo "Invalid status code. Using 200."
        MASQ_STATUS=200
      fi
      read -rp "Content-Type [text/plain]: " MASQ_CONTENT_TYPE
      MASQ_CONTENT_TYPE="${MASQ_CONTENT_TYPE:-text/plain}"
      MASQ_TEXT_YAML="$(python3 -c 'import sys,json; print(json.dumps(sys.argv[1]))' "$MASQ_TEXT")"
      MASQ_CT_YAML="$(python3 -c 'import sys,json; print(json.dumps(sys.argv[1]))' "$MASQ_CONTENT_TYPE")"
      MASQ_CONFIG=$(cat <<EOF_MASQ

masquerade:
  type: string
  string:
    content: $MASQ_TEXT_YAML
    statusCode: $MASQ_STATUS
    headers:
      content-type: $MASQ_CT_YAML
EOF_MASQ
)
      ;;
    *)
      echo "Invalid masquerade mode. Using reverse proxy default."
      MASQ_URL="https://www.google.com/"
      MASQ_URL_YAML="$(python3 -c 'import sys,json; print(json.dumps(sys.argv[1]))' "$MASQ_URL")"
      MASQ_CONFIG=$(cat <<EOF_MASQ

masquerade:
  type: proxy
  proxy:
    url: $MASQ_URL_YAML
    rewriteHost: true
    insecure: false
EOF_MASQ
)
      ;;
  esac

  AUTH_YAML="$(python3 -c 'import sys,json; print(json.dumps(sys.argv[1]))' "$HY2_AUTH")"
  OBFS_YAML="$(python3 -c 'import sys,json; print(json.dumps(sys.argv[1]))' "$HY2_OBFS")"
  case "$HY2_OBFS_TYPE" in
    gecko)
      OBFS_CONFIG=$(cat <<EOF_OBFS
obfs:
  type: gecko
  gecko:
    password: $OBFS_YAML
    minPacketSize: $GECKO_MIN
    maxPacketSize: $GECKO_MAX
EOF_OBFS
)
      ;;
    salamander)
      OBFS_CONFIG=$(cat <<EOF_OBFS
obfs:
  type: salamander
  salamander:
    password: $OBFS_YAML
EOF_OBFS
)
      ;;
  esac

  echo "Downloading Hysteria ${HYSTERIA_VERSION} linux-${HY2_ARCH}..."
  TMP_BIN="$(mktemp /tmp/hysteria-install.XXXXXX)"
  if ! curl -fL --retry 3 --retry-delay 2 -o "$TMP_BIN" "$HYSTERIA_URL"; then
    rm -f "$TMP_BIN"
    echo "Download failed for $HYSTERIA_VERSION ($HY2_ARCH). Check that this release exists."
    return 1
  fi
  chmod +x "$TMP_BIN"

  echo "Preparing Hysteria binary install..."
  systemctl stop hysteria2-gecko.service >/dev/null 2>&1 || true
  systemctl stop hysteria-server.service >/dev/null 2>&1 || true
  systemctl stop hysteria.service >/dev/null 2>&1 || true

  # If an old Hysteria process is still running from another service/manual start, stop it.
  if command -v pgrep >/dev/null 2>&1 && pgrep -x hysteria >/dev/null 2>&1; then
    pkill -x hysteria >/dev/null 2>&1 || true
    sleep 1
  fi

  # Atomic replacement prevents 'Text file busy' when the old binary was recently running.
  install -m 0755 "$TMP_BIN" "$HYSTERIA_BIN.new"
  mv -f "$HYSTERIA_BIN.new" "$HYSTERIA_BIN"
  rm -f "$TMP_BIN"

  mkdir -p "$HYSTERIA_DIR"
  if [[ "$HY2_TLS_MODE" == "letsencrypt" ]]; then
    install -d -m 0700 "$HYSTERIA_DIR/acme"
    echo "Hysteria2 will obtain and automatically renew the Let's Encrypt certificate."
  else
    echo "Generating self-signed certificate..."
    openssl req -x509 -nodes -newkey ec:<(openssl ecparam -name prime256v1) \
      -keyout "$HYSTERIA_DIR/server.key" \
      -out "$HYSTERIA_DIR/server.crt" \
      -subj "/CN=$HY2_SNI" \
      -days 3650 >/dev/null 2>&1
    chmod 600 "$HYSTERIA_DIR/server.key"
    HY2_PIN_SHA256="$(hysteria2_certificate_pin "$HYSTERIA_DIR/server.crt")" || return 1
  fi
  HY2_TLS_CONFIG="$(hysteria2_tls_config "$HYSTERIA_DIR")" || return 1
  HY2_TLS_QUERY="$(hysteria2_link_tls_parameters "$HY2_TLS_MODE" "$HY2_PIN_SHA256")" || return 1

  cat > "$HYSTERIA_CONFIG" <<EOF
listen: :$HY2_PORT

$HY2_TLS_CONFIG

auth:
  type: password
  password: $AUTH_YAML

${OBFS_CONFIG}${MASQ_CONFIG}

${HY2_CONGESTION_CONFIG}

quic:
  initStreamReceiveWindow: 8388608
  maxStreamReceiveWindow: 8388608
  initConnReceiveWindow: 20971520
  maxConnReceiveWindow: 20971520
  maxIdleTimeout: 60s
  keepAlivePeriod: 10s
  maxIncomingStreams: 1024
  disablePathMTUDiscovery: false
EOF
  chmod 600 "$HYSTERIA_CONFIG"

  cat > "$HYSTERIA_SERVICE" <<EOF
[Unit]
Description=Hysteria2 $HY2_OBFS_NAME Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
Environment=HYSTERIA_LOG_LEVEL=error
ExecStart=$HYSTERIA_BIN server -c $HYSTERIA_CONFIG
Restart=always
RestartSec=5
LimitNOFILE=1048576
LogRateLimitIntervalSec=30s
LogRateLimitBurst=100

[Install]
WantedBy=multi-user.target
EOF

  if command -v ufw >/dev/null 2>&1; then
    ufw allow "$HY2_PORT/udp" >/dev/null 2>&1 || true
    if [[ "$HY2_TLS_MODE" == "letsencrypt" ]]; then
      ufw allow "$HY2_ACME_PORT/tcp" >/dev/null 2>&1 || true
    fi
  fi
  if command -v csf >/dev/null 2>&1; then
    if ! grep -q "^UDP_IN.*$HY2_PORT" /etc/csf/csf.conf 2>/dev/null; then
      sed -i "s/^UDP_IN = \"\(.*\)\"/UDP_IN = \"\1,$HY2_PORT\"/" /etc/csf/csf.conf || true
    fi
    if [[ "$HY2_TLS_MODE" == "letsencrypt" ]] &&
      ! awk -F'"' '/^TCP_IN = / {n=split($2,p,","); for(i=1;i<=n;i++) if(p[i]==port) found=1} END {exit !found}' \
        port="$HY2_ACME_PORT" /etc/csf/csf.conf; then
      sed -i "s/^TCP_IN = \"\(.*\)\"/TCP_IN = \"\1,$HY2_ACME_PORT\"/" /etc/csf/csf.conf || true
    fi
    csf -r >/dev/null 2>&1 || true
  fi

  systemctl daemon-reload
  systemctl enable hysteria2-gecko.service
  systemctl restart hysteria2-gecko.service
  if [[ "$HY2_TLS_MODE" == "letsencrypt" ]]; then
    echo "Waiting for Let's Encrypt issuance (up to 180 seconds)..."
    hysteria2_wait_acme_certificate "$HYSTERIA_DIR" "$HY2_SNI" || return 1
  fi

  SERVER_IP="$(curl -4fsSL --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I | awk '{print $1}')"
  EN_AUTH="$(python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$HY2_AUTH")"
  EN_OBFS="$(python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$HY2_OBFS")"
  EN_SNI="$(python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$HY2_SNI")"
  EN_REMARK="$(python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$HY2_REMARK")"
  HY2_LINK_HOST="$SERVER_IP"
  if [[ "$HY2_LINK_HOST" == *:* && "$HY2_LINK_HOST" != \[*\] ]]; then
    HY2_LINK_HOST="[$HY2_LINK_HOST]"
  fi
  HY2_LINK="hy2://$EN_AUTH@$HY2_LINK_HOST:$HY2_PORT?sni=$EN_SNI&$HY2_TLS_QUERY&obfs=$HY2_OBFS_TYPE&obfs-password=$EN_OBFS$HY2_GECKO_QUERY&bbr_profile=$HY2_BBR_PROFILE#$EN_REMARK"

  cat > "$HYSTERIA_DIR/client-link.txt" <<EOF
$HY2_LINK
EOF

  echo
  echo "======================================================="
  echo "Hysteria2 $HY2_OBFS_NAME installed."
  if [[ -n "$HY2_CONGESTION_CONFIG" ]]; then
    echo "BBR profile: $HY2_BBR_PROFILE (server sending)"
  fi
  echo "Service: hysteria2-gecko.service"
  echo "Config: $HYSTERIA_CONFIG"
  echo "Link saved: $HYSTERIA_DIR/client-link.txt"
  if [[ "$HY2_TLS_MODE" == "letsencrypt" ]]; then
    echo "Certificate/SNI: $HY2_SNI (Let's Encrypt)"
    echo "Automatic renewal: native ACME, before expiry; no cron/Certbot required."
    echo "Certificate/account storage: $HYSTERIA_DIR/acme (preserved on repair)"
    echo "Keep TCP $HY2_ACME_PORT reachable and the DNS records pointing to this server."
  fi
  if [ "$HY2_OBFS_TYPE" = "gecko" ]; then
    echo "Gecko packet sizes: $GECKO_MIN-$GECKO_MAX bytes (config and client link)."
  fi
  echo "-------------------------------------------------------"
  echo "$HY2_LINK"
  echo "======================================================="
  echo
  echo "Useful commands:"
  echo "  systemctl status hysteria2-gecko --no-pager"
  echo "  journalctl -u hysteria2-gecko -f"
}




uninstall_hysteria2_gecko_v292() {
  clear
  echo "======================================================="
  echo " Uninstall Hysteria2 + Gecko / Salamander"
  echo "======================================================="
  echo "This will remove:"
  echo "  - hysteria2-gecko.service"
  echo "  - /usr/local/bin/hysteria"
  echo "  - /etc/hysteria2/ (config, certs, links)"
  echo "  - WARP routes file if present"
  echo "======================================================="
  read -rp "Are you sure? [y/N]: " CONFIRM_UNINSTALL
  case "$CONFIRM_UNINSTALL" in
    y|Y|yes|YES|Yes) ;;
    *) echo "Cancelled."; return 0 ;;
  esac

  systemctl disable --now hysteria2-gecko.service >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/hysteria2-gecko.service
  rm -f /etc/systemd/system/hysteria2-gecko.service.d/override.conf
  rmdir /etc/systemd/system/hysteria2-gecko.service.d 2>/dev/null || true
  rm -f /usr/local/bin/hysteria
  rm -rf /etc/hysteria2
  systemctl daemon-reload

  echo
  echo "Hysteria2 Gecko / Salamander removed."
  echo "======================================================="
}

detect_hysteria_arch_global() {
  case "$(uname -m)" in
    x86_64|amd64) echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    armv7l|armv7) echo "armv7" ;;
    armv6l|armv6) echo "armv6" ;;
    i386|i686) echo "386" ;;
    *) echo "unsupported" ;;
  esac
}

install_hysteria_binary_multiarch_global() {
  HYSTERIA_VERSION_GLOBAL="v2.9.2"
  HYSTERIA_BIN_GLOBAL="/usr/local/bin/hysteria"
  HY2_ARCH_GLOBAL="$(detect_hysteria_arch_global)"

  if [ "$HY2_ARCH_GLOBAL" = "unsupported" ]; then
    echo "Unsupported architecture: $(uname -m)"
    return 1
  fi

  command -v curl >/dev/null 2>&1 || { apt update -y && apt install -y curl; }
  command -v openssl >/dev/null 2>&1 || { apt update -y && apt install -y openssl; }
  command -v python3 >/dev/null 2>&1 || { apt update -y && apt install -y python3; }

  HYSTERIA_URL_GLOBAL="https://github.com/apernet/hysteria/releases/download/app%2F${HYSTERIA_VERSION_GLOBAL}/hysteria-linux-${HY2_ARCH_GLOBAL}"
  echo "Downloading Hysteria ${HYSTERIA_VERSION_GLOBAL} linux-${HY2_ARCH_GLOBAL}..."
  TMP_BIN_GLOBAL="$(mktemp /tmp/hysteria-global.XXXXXX)"

  if ! curl -fL --retry 3 --retry-delay 2 -o "$TMP_BIN_GLOBAL" "$HYSTERIA_URL_GLOBAL"; then
    rm -f "$TMP_BIN_GLOBAL"
    echo "Download failed: $HYSTERIA_URL_GLOBAL"
    return 1
  fi

  chmod +x "$TMP_BIN_GLOBAL"
  install -m 0755 "$TMP_BIN_GLOBAL" "$HYSTERIA_BIN_GLOBAL.new"
  mv -f "$HYSTERIA_BIN_GLOBAL.new" "$HYSTERIA_BIN_GLOBAL"
  rm -f "$TMP_BIN_GLOBAL"
}

install_socat_dep_global() {
  command -v socat >/dev/null 2>&1 && return 0

  if command -v apt >/dev/null 2>&1; then
    apt update -y && apt install -y socat curl python3 ca-certificates
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y socat curl python3 ca-certificates
  elif command -v yum >/dev/null 2>&1; then
    yum install -y socat curl python3 ca-certificates
  else
    echo "Unsupported package manager. Install socat manually."
    return 1
  fi
}

yaml_quote_hy2_global() {
  python3 -c 'import sys,json; print(json.dumps(sys.argv[1]))' "$1"
}

urlencode_hy2_global() {
  python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

b64url_decode_hy2_global() {
  python3 - "$1" <<'PY'
import sys, base64
s = sys.argv[1].strip()
s += "=" * (-len(s) % 4)
print(base64.urlsafe_b64decode(s.encode()).decode())
PY
}

json_get_hy2_global() {
  python3 -c 'import sys,json; print(json.loads(sys.stdin.read()).get(sys.argv[1], ""))' "$1"
}

validate_port_or_range_hy2_global() {
  VALUE="$1"
  if [[ "$VALUE" =~ ^[0-9]+$ ]]; then [ "$VALUE" -ge 1 ] && [ "$VALUE" -le 65535 ] && return 0; fi
  if [[ "$VALUE" =~ ^([0-9]+)-([0-9]+)$ ]]; then A="${BASH_REMATCH[1]}"; B="${BASH_REMATCH[2]}"; [ "$A" -ge 1 ] && [ "$B" -le 65535 ] && [ "$A" -lt "$B" ] && return 0; fi
  return 1
}

open_udp_firewall_hy2_global() {
  P="$1"
  if command -v ufw >/dev/null 2>&1; then
    if [[ "$P" =~ ^([0-9]+)-([0-9]+)$ ]]; then ufw allow "${BASH_REMATCH[1]}:${BASH_REMATCH[2]}/udp" >/dev/null 2>&1 || true; else ufw allow "$P/udp" >/dev/null 2>&1 || true; fi
  fi
}


# =======================================================
# CSF Firewall Manager
# Install, manage ports (TCP/UDP, IN/OUT), manage IPs
# Ubuntu/Debian compatible
# =======================================================

csf_ok_c()   { echo -e "\e[32m[OK]\e[0m $1"; }
csf_err_c()  { echo -e "\e[31m[ERR]\e[0m $1"; }
csf_info_c() { echo -e "\e[34m[*]\e[0m $1"; }
csf_warn_c() { echo -e "\e[33m[!]\e[0m $1"; }

csf_is_installed() { [ -x /usr/sbin/csf ]; }

csf_require_install() {
  if ! csf_is_installed; then
    csf_err_c "CSF is not installed. Please install it first (option 1)."
    return 1
  fi
}

csf_set_conf_value_c() {
  local key="$1" value="$2"

  if grep -Eq "^[[:space:]]*${key}[[:space:]]*=" /etc/csf/csf.conf; then
    sed -i "s|^[[:space:]]*${key}[[:space:]]*=.*|${key} = \"${value}\"|" /etc/csf/csf.conf
  else
    printf '%s = "%s"\n' "$key" "$value" >> /etc/csf/csf.conf
  fi
}

# Cloudflare One Client/WARP egress ports. This covers MASQUE plus WireGuard
# default and fallback UDP transports so WARP can change endpoints safely.
CSF_CLOUDFLARE_WARP_UDP_OUT_PORTS=(443 500 1701 2408 4443 4500 8095 8443)
CSF_DEFAULT_DENY_IPV4=(
  85.17.155.52 85.17.155.53 178.162.202.96 178.162.202.97
  64.62.203.97 64.62.203.98 46.165.199.7 46.165.199.9
  85.17.70.16 85.17.70.38 85.214.228.140 63.32.168.222
  34.229.166.50 35.212.43.152 35.212.64.89
)
# IPv6 addresses from the same resolved domains and abuse reports.
CSF_DEFAULT_DENY_IPV6=(
  2001:470:1:332::ef 2001:470:1:332::fe 2001:470:575::97
  2a01:238:42de:1700:85:214:228:140
)

csf_apply_install_deny_defaults_c() {
  if ! perl - /etc/csf/csf.deny "${CSF_DEFAULT_DENY_IPV4[@]}" "${CSF_DEFAULT_DENY_IPV6[@]}" <<'EOF_CSF_DENY'
use strict;
use warnings;
use Fcntl qw(O_RDWR O_CREAT LOCK_EX SEEK_SET);
use IO::Handle;
use Socket qw(AF_INET AF_INET6 inet_pton);

sub address_key {
  my ($entry) = @_;
  my ($ip, $prefix) = split m{/}, $entry, 2;
  my $family = index($ip, ':') >= 0 ? AF_INET6 : AF_INET;
  my $host_prefix = $family == AF_INET6 ? 128 : 32;
  return if defined($prefix) && $prefix ne "$host_prefix";
  my $packed = inet_pton($family, $ip);
  return defined($packed) ? $family . ':' . unpack('H*', $packed) : undef;
}

my ($file, @addresses) = @ARGV;
my %pending = map { address_key($_) => 1 } @addresses;

# CSF uses the same exclusive lock when updating csf.deny.
sysopen(my $deny, $file, O_RDWR | O_CREAT, 0600) or die "Cannot open $file: $!\n";
flock($deny, LOCK_EX) or die "Cannot lock $file: $!\n";
local $/;
local $! = 0;
my $original = <$deny> // '';
die "Cannot read $file: $!\n" if $!;

my $updated = $original;
$updated =~ s{^[ \t]*([0-9a-fA-F:.]+(?:/(?:32|128))?)[ \t]*(#[^\r\n]*)?(?=\r?$)}{
  my ($entry, $comment, $line) = ($1, $2, $&);
  my $key = address_key($entry);
  if (defined($key) && delete $pending{$key}) {
    $comment //= '# GECKO default deny';
    $comment .= ' - do not delete' unless $comment =~ /do not delete/i;
    $line = "$entry $comment";
  }
  $line;
}gme;

if (%pending) {
  $updated .= "\n" if length($updated) && $updated !~ /\n\z/;
  for my $ip (@addresses) {
    next unless delete $pending{address_key($ip)};
    $updated .= "$ip # GECKO default deny - do not delete\n";
  }
}

if ($updated ne $original) {
  seek($deny, 0, SEEK_SET) && print({$deny} $updated) && $deny->flush()
    && truncate($deny, length($updated)) or die "Cannot update $file: $!\n";
}
close($deny) or die "Cannot close $file: $!\n";
EOF_CSF_DENY
  then
    csf_err_c "Could not apply default permanent IP blocks."
    return 1
  fi
  csf_ok_c "Default permanent blocks saved for ${#CSF_DEFAULT_DENY_IPV4[@]} IPv4 and ${#CSF_DEFAULT_DENY_IPV6[@]} IPv6 addresses."
  if ! grep -Eq '^[[:space:]]*IPV6[[:space:]]*=[[:space:]]*"1"' /etc/csf/csf.conf; then
    csf_warn_c "IPv6 addresses were saved, but IPv6 blocking requires IPV6 = \"1\" in csf.conf."
  fi
}

csf_apply_install_port_defaults_c() {
  local key port

  [ -f /etc/csf/csf.conf ] || {
    csf_err_c "Cannot apply default ports: /etc/csf/csf.conf was not found."
    return 1
  }

  csf_info_c "Applying GECKO default CSF ports and ICMP settings..."

  # Keep inbound SSH available, but prevent new outbound SSH connections.
  if csf_port_exists_in_conf "TCP_OUT" "22"; then
    csf_remove_port_from_conf "TCP_OUT" "22"
    csf_ok_c "Removed 22 from TCP_OUT."
  fi

  # SMTP must not be exposed or usable for outbound delivery by default.
  # Users who intentionally run a mail server can add it again later.
  for key in TCP_IN TCP_OUT; do
    if csf_port_exists_in_conf "$key" "25"; then
      csf_remove_port_from_conf "$key" "25"
      csf_ok_c "Removed 25 from ${key}."
    fi
  done

  for port in "${CSF_CLOUDFLARE_WARP_UDP_OUT_PORTS[@]}"; do
    if ! csf_port_exists_in_conf "UDP_OUT" "$port"; then
      csf_add_port_to_conf "UDP_OUT" "$port"
    fi
  done
  csf_ok_c "Cloudflare WARP UDP_OUT ports allowed: ${CSF_CLOUDFLARE_WARP_UDP_OUT_PORTS[*]}"

  if ! csf_port_exists_in_conf "TCP_OUT" "40000"; then
    csf_add_port_to_conf "TCP_OUT" "40000"
  fi

  for port in 8443 2096 2083 2087; do
    if ! csf_port_exists_in_conf "TCP_IN" "$port"; then
      csf_add_port_to_conf "TCP_IN" "$port"
    fi
  done

  if ! csf_port_exists_in_conf "UDP_IN" "900"; then
    csf_add_port_to_conf "UDP_IN" "900"
  fi

  # Keep external monitoring and normal PING checks reliable. CSF's default
  # ICMP rate limit can create artificial packet loss when several probes run.
  csf_set_conf_value_c "ICMP_IN" "1"
  csf_set_conf_value_c "ICMP_IN_RATE" "0"
  csf_set_conf_value_c "ICMP_OUT" "1"
  csf_set_conf_value_c "ICMP_OUT_RATE" "0"

  csf_ok_c "PING enabled without ICMP rate limiting."
  csf_ok_c "Default TCP/UDP IN/OUT ports and ICMP settings applied."
}

# ---- 1) Install ----

csf_install_dependencies_c() (
  local os_release=/etc/os-release ID="" VERSION_ID="" VERSION_CODENAME="" csf_apt_tmp
  local -a apt_options=()

  [[ -r "$os_release" ]] || os_release=/usr/lib/os-release
  if [[ -r "$os_release" ]]; then
    . "$os_release" || return 1
  fi

  if [[ "$ID" == debian && ( "$VERSION_CODENAME" == bullseye || "$VERSION_ID" == 11 ) ]]; then
    csf_info_c "Using temporary Debian 11 (Bullseye) archive sources for CSF dependencies..."
    csf_apt_tmp=$(mktemp -d /tmp/csf-perl-apt.XXXXXX) || return 1
    trap 'rm -rf -- "$csf_apt_tmp"' EXIT

    chmod 0755 "$csf_apt_tmp" || return 1
    install -d -m 0755 "$csf_apt_tmp/sources.list.d" "$csf_apt_tmp/lists" || return 1
    cat >"$csf_apt_tmp/sources.list" <<'EOF_CSF_APT' || return 1
deb [check-valid-until=no] https://archive.debian.org/debian bullseye main
deb [check-valid-until=no] https://archive.debian.org/debian-security bullseye-security main
EOF_CSF_APT
    apt_options=(
      -o "Dir::Etc::sourcelist=$csf_apt_tmp/sources.list"
      -o "Dir::Etc::sourceparts=$csf_apt_tmp/sources.list.d"
      -o "Dir::State::lists=$csf_apt_tmp/lists"
    )
  fi

  if ! apt-get "${apt_options[@]}" -o APT::Update::Error-Mode=any update; then
    csf_err_c "Could not refresh APT indexes for CSF dependencies."
    return 1
  fi
  if ! apt-get "${apt_options[@]}" install -y wget vim perl libwww-perl liblwp-protocol-https-perl \
    libgd-graph-perl sendmail dnsutils iptables; then
    csf_err_c "Could not install CSF dependencies."
    return 1
  fi
  if ! perl -MFile::Find -MNet::SMTP -MMath::BigInt -e 'print "Perl modules OK\n";'; then
    csf_err_c "Required Perl modules failed to load."
    return 1
  fi
)

csf_install_c() {
  clear
  echo "======================================================="
  echo " CSF Firewall â€” Install"
  echo "======================================================="
  if csf_is_installed && [[ -s /etc/csf/csf.conf ]]; then
    csf_warn_c "CSF is already installed."
    csf --version 2>/dev/null || true
    csf_apply_install_port_defaults_c || return 1
    csf_apply_install_deny_defaults_c || return 1
    if ! csf -r >/dev/null || ! systemctl try-restart lfd; then
      csf_err_c "Default rules were saved, but CSF or LFD failed to reload."
      return 1
    fi
    csf_ok_c "CSF rules reloaded."
    return 0
  fi

  csf_info_c "Installing dependencies..."
  csf_install_dependencies_c || return 1

  csf_info_c "Downloading CSF..."
  cd /usr/src/ || { csf_err_c "Cannot cd to /usr/src/"; return 1; }
  wget -q --show-progress \
    https://github.com/centminmod/configserver-scripts/raw/refs/heads/main/csf.tgz \
    -O csf.tgz || { csf_err_c "Download failed."; return 1; }
  [ -s csf.tgz ] || { csf_err_c "Downloaded file is empty."; return 1; }

  csf_info_c "Extracting..."
  tar -xzf csf.tgz || { csf_err_c "Could not extract the CSF archive."; return 1; }
  cd csf || { csf_err_c "Cannot cd to csf directory."; return 1; }

  csf_info_c "Running installer..."
  if ! sh install.sh || ! csf_is_installed || [[ ! -s /etc/csf/csf.conf ]]; then
    csf_err_c "CSF setup did not complete. Check the installer output above."
    return 1
  fi

  # Disable firewalld if present
  if systemctl is-active --quiet firewalld 2>/dev/null; then
    csf_info_c "Stopping and disabling firewalld..."
    systemctl stop firewalld
    systemctl disable firewalld
  fi

  # Disable TESTING mode
  csf_info_c "Setting TESTING = 0 in csf.conf..."
  sed -i 's/^TESTING = "1"/TESTING = "0"/' /etc/csf/csf.conf || {
    csf_err_c "Could not disable CSF testing mode."
    return 1
  }

  csf_apply_install_port_defaults_c || return 1
  csf_apply_install_deny_defaults_c || return 1

  # Start and enable services
  if ! systemctl enable --now csf lfd; then
    csf_err_c "Default rules were saved, but CSF or LFD failed to start."
    return 1
  fi

  echo
  csf_ok_c "CSF installed and activated."
  echo
  echo "--- CSF test result ---"
  perl /usr/local/csf/bin/csftest.pl 2>/dev/null | tail -5
}

# ---- 2) Start / Stop / Reload ----

csf_control_c() {
  clear
  echo "======================================================="
  echo " CSF Firewall â€” Start / Stop / Reload"
  echo "======================================================="
  csf_require_install || return 1
  echo " 1) Start firewall     (csf -s)"
  echo " 2) Stop  firewall     (csf -f)"
  echo " 3) Reload rules       (csf -r)"
  echo " 4) Show status"
  echo " 0) Back"
  echo "======================================================="
  read -rp "Choose: " cc
  case "$cc" in
    1) csf -s && csf_ok_c "Firewall started." ;;
    2) csf -f && csf_ok_c "Firewall stopped." ;;
    3) csf -r && csf_ok_c "Rules reloaded." ;;
    4)
      echo
      echo "--- CSF status ---"
      systemctl is-active csf && echo "csf : active" || echo "csf : inactive"
      systemctl is-active lfd && echo "lfd : active" || echo "lfd : inactive"
      echo
      echo "--- TESTING mode ---"
      grep "^TESTING" /etc/csf/csf.conf
      ;;
    0) return ;;
    *) csf_err_c "Invalid choice." ;;
  esac
}

# ---- helpers: port conf keys ----

# direction: IN / OUT
# proto: tcp / udp
# csf.conf key: TCP_IN, TCP_OUT, UDP_IN, UDP_OUT

csf_conf_key() {
  # $1=proto(tcp|udp) $2=dir(IN|OUT)
  echo "${1^^}_${2^^}"
}

csf_read_port_list_from_conf() {
  local key="$1" raw item
  local raw_ports=() parsed_ports=()

  raw="$(sed -n "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*\"\([^\"]*\)\".*/\1/p" \
    /etc/csf/csf.conf | head -1)"
  if [ -n "$raw" ]; then
    IFS=',' read -ra raw_ports <<< "$raw"
    for item in "${raw_ports[@]}"; do
      item="$(printf '%s' "$item" | tr -d '[:space:]')"
      [ -n "$item" ] && parsed_ports+=("$item")
    done
  fi

  CSFC_PORT_LIST=("${parsed_ports[@]}")
}

csf_write_port_list_to_conf() {
  local key="$1" joined=""
  shift

  if [ "$#" -gt 0 ]; then
    local IFS=','
    joined="$*"
  fi
  csf_set_conf_value_c "$key" "$joined"
}

csf_port_exists_in_conf() {
  local key="$1" port="$2"
  local item
  csf_read_port_list_from_conf "$key"
  for item in "${CSFC_PORT_LIST[@]}"; do
    [ "$item" = "$port" ] && return 0
  done
  return 1
}

csf_add_port_to_conf() {
  local key="$1" port="$2"
  csf_read_port_list_from_conf "$key"
  CSFC_PORT_LIST+=("$port")
  csf_write_port_list_to_conf "$key" "${CSFC_PORT_LIST[@]}"
}

csf_remove_port_from_conf() {
  local key="$1" port="$2"
  local item found=0
  local kept_ports=()

  csf_read_port_list_from_conf "$key"
  for item in "${CSFC_PORT_LIST[@]}"; do
    if [ "$item" = "$port" ]; then
      found=1
    else
      kept_ports+=("$item")
    fi
  done
  [ "$found" -eq 1 ] || return 1

  csf_write_port_list_to_conf "$key" "${kept_ports[@]}" || return 1
  ! csf_port_exists_in_conf "$key" "$port"
}

csf_pick_proto_dir() {
  echo "Protocol:"
  echo "  1) TCP"
  echo "  2) UDP"
  read -rp "Choice: " pc
  case "$pc" in
    1) CSFC_PROTO="tcp" ;;
    2) CSFC_PROTO="udp" ;;
    *) csf_err_c "Invalid protocol."; return 1 ;;
  esac
  echo "Direction:"
  echo "  1) Incoming (IN)"
  echo "  2) Outgoing (OUT)"
  read -rp "Choice: " dc
  case "$dc" in
    1) CSFC_DIR="IN" ;;
    2) CSFC_DIR="OUT" ;;
    *) csf_err_c "Invalid direction."; return 1 ;;
  esac
}

# ---- 3) Add port ----

csf_show_all_ports() {
  # Print numbered list for one key, returns count in CSFC_COUNT_<key>
  local key="$1" color="$2"
  local port_list=()
  csf_read_port_list_from_conf "$key"
  port_list=("${CSFC_PORT_LIST[@]}")
  echo -e " ${color}${key}\e[0m (${#port_list[@]} ports):"
  if [ ${#port_list[@]} -eq 0 ]; then
    echo "   (none)"
  else
    local i=1
    for p in "${port_list[@]}"; do
      p="$(echo "$p" | tr -d ' ')"
      [ -n "$p" ] && { printf "   %3d) %s\n" "$i" "$p"; i=$((i+1)); }
    done
  fi
}

csf_get_port_list() {
  local key="$1"
  csf_read_port_list_from_conf "$key"
}

csf_port_mgmt_c() {
  csf_require_install || return 1

  while true; do
    clear
    echo "======================================================="
    echo " CSF Firewall â€” Port Management"
    echo "======================================================="
    csf_show_all_ports "TCP_IN"  "\e[92m"
    echo
    csf_show_all_ports "TCP_OUT" "\e[93m"
    echo
    csf_show_all_ports "UDP_IN"  "\e[96m"
    echo
    csf_show_all_ports "UDP_OUT" "\e[95m"
    echo "======================================================="
    echo " 1) Add port(s)"
    echo " 2) Remove port(s) by number"
    echo " 0) Back"
    echo "======================================================="
    read -rp " Choose: " action

    case "$action" in
      1)
        echo
        echo " Protocol:  1) TCP   2) UDP"
        read -rp " Choice: " pc
        case "$pc" in 1) CSFC_PROTO="tcp" ;; 2) CSFC_PROTO="udp" ;; *) csf_err_c "Invalid."; continue ;; esac
        echo " Direction: 1) IN    2) OUT"
        read -rp " Choice: " dc
        case "$dc" in 1) CSFC_DIR="IN" ;; 2) CSFC_DIR="OUT" ;; *) csf_err_c "Invalid."; continue ;; esac
        local key; key="$(csf_conf_key "$CSFC_PROTO" "$CSFC_DIR")"
        echo
        read -rp " Port(s) to add â€” comma separated (e.g. 443,8080,9000:9100): " input
        [ -n "$input" ] || { csf_err_c "Input required."; continue; }
        local added=0 skipped=0
        IFS=',' read -ra new_ports <<< "$input"
        for np in "${new_ports[@]}"; do
          np="$(echo "$np" | tr -d ' ')"
          [ -z "$np" ] && continue
          if csf_port_exists_in_conf "$key" "$np"; then
            csf_warn_c "Port $np already in ${key} â€” skipped."
            skipped=$((skipped+1))
          else
            csf_add_port_to_conf "$key" "$np"
            csf_ok_c "Added $np to ${key}."
            added=$((added+1))
          fi
        done
        echo " Done: $added added, $skipped skipped."
        read -rp " Reload CSF now? [Y/n]: " rr
        case "$rr" in n|N) ;; *) csf -r && csf_ok_c "Rules reloaded." ;; esac
        ;;
      2)
        echo
        echo " Protocol:  1) TCP   2) UDP"
        read -rp " Choice: " pc
        case "$pc" in 1) CSFC_PROTO="tcp" ;; 2) CSFC_PROTO="udp" ;; *) csf_err_c "Invalid."; continue ;; esac
        echo " Direction: 1) IN    2) OUT"
        read -rp " Choice: " dc
        case "$dc" in 1) CSFC_DIR="IN" ;; 2) CSFC_DIR="OUT" ;; *) csf_err_c "Invalid."; continue ;; esac
        local key2; key2="$(csf_conf_key "$CSFC_PROTO" "$CSFC_DIR")"
        csf_get_port_list "$key2"
        if [ ${#CSFC_PORT_LIST[@]} -eq 0 ]; then
          csf_warn_c "No ports in ${key2}."; continue
        fi
        echo
        echo " ${key2} ports:"
        local i=1
        for p in "${CSFC_PORT_LIST[@]}"; do
          p="$(echo "$p" | tr -d ' ')"
          [ -n "$p" ] && { printf "   %3d) %s\n" "$i" "$p"; i=$((i+1)); }
        done
        echo
        read -rp " Number(s) to remove â€” comma separated (e.g. 2,5,8): " picks
        [ -n "$picks" ] || { csf_err_c "Input required."; continue; }
        # CSFC_PORT_LIST is normalized, so the displayed number always maps to
        # the same array element. Collect unique valid indices first.
        local to_remove=()
        IFS=',' read -ra pick_arr <<< "$picks"
        for pick in "${pick_arr[@]}"; do
          pick="$(echo "$pick" | tr -d ' ')"
          if ! [[ "$pick" =~ ^[0-9]+$ ]] || [ "$pick" -lt 1 ] || [ "$pick" -gt "${#CSFC_PORT_LIST[@]}" ]; then
            csf_warn_c "Invalid number: $pick â€” skipped."
            continue
          fi
          local tp="${CSFC_PORT_LIST[$((pick-1))]}"
          local duplicate=false existing
          for existing in "${to_remove[@]}"; do
            [ "$existing" = "$tp" ] && duplicate=true
          done
          [ "$duplicate" = false ] && to_remove+=("$tp")
        done
        [ ${#to_remove[@]} -gt 0 ] || {
          csf_warn_c "No valid ports selected."
          continue
        }

        local conf_backup removed=0
        conf_backup="$(mktemp /tmp/gecko-csf-conf.XXXXXX)" || {
          csf_err_c "Could not create a CSF configuration backup."
          continue
        }
        cp -a /etc/csf/csf.conf "$conf_backup" || {
          rm -f "$conf_backup"
          csf_err_c "Could not back up csf.conf."
          continue
        }
        for tp in "${to_remove[@]}"; do
          if csf_remove_port_from_conf "$key2" "$tp"; then
            csf_ok_c "Removed $tp from ${key2}."
            removed=$((removed+1))
          else
            csf_warn_c "Port $tp was not removed from ${key2}."
          fi
        done
        if [ "$removed" -gt 0 ] && csf -r >/dev/null 2>&1; then
          rm -f "$conf_backup"
          csf_ok_c "Applied $removed removal(s) and reloaded CSF."
        else
          cp -a "$conf_backup" /etc/csf/csf.conf
          rm -f "$conf_backup"
          csf -r >/dev/null 2>&1 || true
          csf_err_c "CSF reload failed; previous configuration restored."
        fi
        ;;
      0) return ;;
      *) csf_err_c "Invalid choice."; sleep 1 ;;
    esac
  done
}

# ---- 5) Block IP ----

csf_block_ip_c() {
  clear
  echo "======================================================="
  echo " CSF Firewall â€” Block IP (add to deny list)"
  echo "======================================================="
  csf_require_install || return 1
  read -rp "IP to block: " ip
  [ -n "$ip" ] || { csf_err_c "IP required."; return 1; }
  csf -d "$ip" && csf_ok_c "IP $ip blocked (added to csf.deny)."
}

# ---- 6) Unblock IP ----

csf_unblock_ip_c() {
  clear
  echo "======================================================="
  echo " CSF Firewall â€” Unblock IP (remove from deny list)"
  echo "======================================================="
  csf_require_install || return 1
  echo "Current deny list:"
  grep -v "^#" /etc/csf/csf.deny 2>/dev/null | grep -v "^$" | head -20 | sed 's/^/  /' || echo "  (empty)"
  echo
  read -rp "IP to unblock: " ip
  [ -n "$ip" ] || { csf_err_c "IP required."; return 1; }
  csf -dr "$ip" && csf_ok_c "IP $ip unblocked."
}

# ---- 7) Allow IP ----

csf_allow_ip_c() {
  clear
  echo "======================================================="
  echo " CSF Firewall â€” Allow IP (whitelist)"
  echo "======================================================="
  csf_require_install || return 1
  read -rp "IP to allow (or comma-separated list): " ips
  [ -n "$ips" ] || { csf_err_c "IP required."; return 1; }
  IFS=',' read -ra ip_arr <<< "$ips"
  for ip in "${ip_arr[@]}"; do
    ip="$(echo "$ip" | tr -d ' ')"
    [ -z "$ip" ] && continue
    csf -a "$ip" && csf_ok_c "IP $ip allowed (added to csf.allow)."
  done
}

# ---- 8) Remove IP from whitelist ----

csf_remove_allow_ip_c() {
  clear
  echo "======================================================="
  echo " CSF Firewall â€” Remove IP from Whitelist"
  echo "======================================================="
  csf_require_install || return 1
  echo "Current allow list:"
  grep -v "^#" /etc/csf/csf.allow 2>/dev/null | grep -v "^$" | head -20 | sed 's/^/  /' || echo "  (empty)"
  echo
  read -rp "IP to remove from whitelist: " ip
  [ -n "$ip" ] || { csf_err_c "IP required."; return 1; }
  csf -ar "$ip" && csf_ok_c "IP $ip removed from whitelist."
}

# ---- 9) Show rules ----

csf_show_rules_c() {
  clear
  echo "======================================================="
  echo " CSF Firewall â€” Current Rules"
  echo "======================================================="
  csf_require_install || return 1
  csf -l 2>/dev/null | head -80
}

# ---- 10) Show LFD logs ----

csf_show_logs_c() {
  clear
  echo "======================================================="
  echo " CSF Firewall â€” LFD Logs (last 40 lines)"
  echo "======================================================="
  csf_require_install || return 1
  local logfile=""
  for f in /var/log/lfd.log /var/log/syslog /var/log/messages; do
    [ -f "$f" ] && { logfile="$f"; break; }
  done
  if [ -z "$logfile" ]; then
    csf_warn_c "No log file found. Trying journalctl..."
    journalctl -u lfd -n 40 --no-pager
  else
    tail -n 40 "$logfile"
  fi
}

# ---- 11) PING block ----

csf_ping_block_c() {
  clear
  echo "======================================================="
  echo " CSF Firewall â€” PING Block (ICMP_IN)"
  echo "======================================================="
  csf_require_install || return 1
  local current current_rate
  current="$(grep "^ICMP_IN = " /etc/csf/csf.conf | head -1 | grep -oP '"[01]"' | tr -d '"')"
  current_rate="$(grep "^ICMP_IN_RATE = " /etc/csf/csf.conf | head -1 | grep -oP '"\K[^"]+')"
  echo "Current ICMP_IN      = \"${current}\""
  echo "Current ICMP_IN_RATE = \"${current_rate:-?}\""
  echo
  echo " 1) Block PING   (ICMP_IN = 0)"
  echo " 2) Allow PING   (ICMP_IN = 1)"
  echo " 0) Back"
  read -rp "Choose: " pc
  case "$pc" in
    1)
      sed -i 's/^ICMP_IN = ".*"/ICMP_IN = "0"/' /etc/csf/csf.conf
      csf_ok_c "PING blocked (ICMP_IN = 0)."
      read -rp "Reload CSF now? [Y/n]: " rr
      case "$rr" in n|N) ;; *) csf -r && csf_ok_c "Rules reloaded." ;; esac
      ;;
    2)
      csf_set_conf_value_c "ICMP_IN" "1"
      csf_set_conf_value_c "ICMP_IN_RATE" "0"
      csf_set_conf_value_c "ICMP_OUT" "1"
      csf_set_conf_value_c "ICMP_OUT_RATE" "0"
      csf_ok_c "PING allowed without ICMP rate limiting."
      read -rp "Reload CSF now? [Y/n]: " rr
      case "$rr" in n|N) ;; *) csf -r && csf_ok_c "Rules reloaded." ;; esac
      ;;
    0) return ;;
    *) csf_err_c "Invalid choice." ;;
  esac
}

# ---- 12) Uninstall ----

csf_uninstall_c() {
  clear
  echo "======================================================="
  echo " CSF Firewall â€” Uninstall"
  echo "======================================================="
  csf_require_install || return 1
  read -rp "Uninstall CSF completely? [y/N]: " c
  case "$c" in y|Y|yes|YES|Yes) ;; *) echo "Cancelled."; return 0 ;; esac
  if [ -f /etc/csf/uninstall.sh ]; then
    sh /etc/csf/uninstall.sh
  elif [ -f /usr/src/csf/uninstall.sh ]; then
    sh /usr/src/csf/uninstall.sh
  else
    csf_warn_c "Uninstall script not found. Removing manually..."
    systemctl stop csf lfd 2>/dev/null || true
    systemctl disable csf lfd 2>/dev/null || true
    rm -rf /etc/csf /usr/local/csf
    rm -f /usr/sbin/csf /usr/sbin/lfd
    systemctl daemon-reload
  fi
  csf_ok_c "CSF uninstalled."
}

# ---- Main menu ----

csf_lfd_ssh_mgmt_c() {
  csf_require_install || return 1

  while true; do
    clear
    echo "======================================================="
    echo " CSF â€” LFD SSH Brute-Force Settings"
    echo "======================================================="

    # Read current values
    local cur_count cur_interval cur_perm cur_temp cur_temp_dur
    cur_count="$(grep    "^LF_SSHD ="       /etc/csf/csf.conf | head -1 | grep -oP '"\K[^"]+')"
    cur_interval="$(grep "^LF_TRIGGER_PERM" /etc/csf/csf.conf | head -1 | grep -oP '"\K[^"]+'  || echo "?")"
    cur_perm="$(grep     "^LF_SSHD_PERM ="  /etc/csf/csf.conf | head -1 | grep -oP '"\K[^"]+')"
    cur_temp="$(grep     "^LF_SSHD_TEMP ="  /etc/csf/csf.conf | head -1 | grep -oP '"\K[^"]+')"
    cur_temp_dur="$(grep "^LF_TEMP_BLOCK ="  /etc/csf/csf.conf | head -1 | grep -oP '"\K[^"]+')"

    # Block mode: PERM=1 means permanent, TEMP=1 means temporary
    local block_mode="unknown"
    [ "$cur_perm" = "1" ] && block_mode="Permanent"
    [ "$cur_temp" = "1" ] && block_mode="Temporary (${cur_temp_dur}s)"
    [ "$cur_perm" = "1" ] && [ "$cur_temp" = "1" ] && block_mode="Both (Perm+Temp)"
    [ "$cur_perm" = "0" ] && [ "$cur_temp" = "0" ] && block_mode="Disabled"

    echo " Current settings:"
    echo "   Failed attempts before block : ${cur_count}"
    echo "   Block mode                   : ${block_mode}"
    [ "$cur_temp" = "1" ] &&     echo "   Temporary block duration     : ${cur_temp_dur} seconds ($(( ${cur_temp_dur:-0} / 60 )) min)"
    echo "======================================================="
    echo " 1) Change failed attempt limit  (LF_SSHD)"
    echo " 2) Set block mode               (Permanent / Temporary / Both)"
    echo " 3) Change temporary block duration (LF_TEMP_BLOCK)"
    echo " 4) Disable SSH brute-force protection"
    echo " 0) Back"
    echo "======================================================="
    read -rp " Choose: " lfd_choice

    case "$lfd_choice" in
      1)
        echo
        echo " Current: LF_SSHD = "${cur_count}""
        echo " (0 = disabled, recommended: 5-10)"
        read -rp " New value: " new_val
        if ! [[ "$new_val" =~ ^[0-9]+$ ]]; then
          csf_err_c "Must be a number."; sleep 1; continue
        fi
        sed -i "s/^LF_SSHD = \".*\"/LF_SSHD = \"${new_val}\"/" /etc/csf/csf.conf
        csf_ok_c "LF_SSHD set to ${new_val}."
        read -rp " Restart LFD now? [Y/n]: " rr
        case "$rr" in n|N) ;; *) systemctl restart lfd && csf_ok_c "LFD restarted." ;; esac
        ;;
      2)
        echo
        echo " Block mode:"
        echo "   1) Permanent  â€” blocked IP never auto-unblocked"
        echo "   2) Temporary  â€” blocked IP unblocked after LF_TEMP_BLOCK seconds"
        echo "   3) Both       â€” block permanently AND add temporary rule"
        read -rp " Choose: " bm
        case "$bm" in
          1)
            sed -i "s/^LF_SSHD_PERM = \".*\"/LF_SSHD_PERM = \"1\"/" /etc/csf/csf.conf
            sed -i "s/^LF_SSHD_TEMP = \".*\"/LF_SSHD_TEMP = \"0\"/" /etc/csf/csf.conf
            csf_ok_c "Block mode: Permanent."
            ;;
          2)
            sed -i "s/^LF_SSHD_PERM = \".*\"/LF_SSHD_PERM = \"0\"/" /etc/csf/csf.conf
            sed -i "s/^LF_SSHD_TEMP = \".*\"/LF_SSHD_TEMP = \"1\"/" /etc/csf/csf.conf
            csf_ok_c "Block mode: Temporary."
            ;;
          3)
            sed -i "s/^LF_SSHD_PERM = \".*\"/LF_SSHD_PERM = \"1\"/" /etc/csf/csf.conf
            sed -i "s/^LF_SSHD_TEMP = \".*\"/LF_SSHD_TEMP = \"1\"/" /etc/csf/csf.conf
            csf_ok_c "Block mode: Permanent + Temporary."
            ;;
          *) csf_err_c "Invalid."; sleep 1; continue ;;
        esac
        read -rp " Restart LFD now? [Y/n]: " rr
        case "$rr" in n|N) ;; *) systemctl restart lfd && csf_ok_c "LFD restarted." ;; esac
        ;;
      3)
        echo
        echo " Current: LF_TEMP_BLOCK = "${cur_temp_dur}" seconds"
        echo " Examples: 3600 = 1hr  |  86400 = 24hr  |  604800 = 7 days"
        read -rp " New duration (seconds): " new_dur
        if ! [[ "$new_dur" =~ ^[0-9]+$ ]]; then
          csf_err_c "Must be a number in seconds."; sleep 1; continue
        fi
        local hrs=$(( new_dur / 3600 ))
        local mins=$(( (new_dur % 3600) / 60 ))
        sed -i "s/^LF_TEMP_BLOCK = \".*\"/LF_TEMP_BLOCK = \"${new_dur}\"/" /etc/csf/csf.conf
        csf_ok_c "LF_TEMP_BLOCK set to ${new_dur}s (${hrs}h ${mins}m)."
        read -rp " Restart LFD now? [Y/n]: " rr
        case "$rr" in n|N) ;; *) systemctl restart lfd && csf_ok_c "LFD restarted." ;; esac
        ;;
      4)
        echo
        csf_warn_c "This will disable SSH brute-force protection (LF_SSHD = 0)."
        read -rp " Are you sure? [y/N]: " confirm
        case "$confirm" in
          y|Y|yes|YES)
            sed -i "s/^LF_SSHD = \".*\"/LF_SSHD = \"0\"/" /etc/csf/csf.conf
            csf_ok_c "SSH brute-force protection disabled."
            read -rp " Restart LFD now? [Y/n]: " rr
            case "$rr" in n|N) ;; *) systemctl restart lfd && csf_ok_c "LFD restarted." ;; esac
            ;;
          *) echo " Cancelled." ;;
        esac
        ;;
      0) return ;;
      *) csf_err_c "Invalid choice."; sleep 1 ;;
    esac
  done
}

csf_menu() {
  while true; do
    clear
    echo "======================================================="
    echo " CSF Firewall Menu"
    echo "======================================================="
    if csf_is_installed; then
      local csf_state lfd_state testing
      csf_state="$(systemctl is-active csf 2>/dev/null)"
      lfd_state="$(systemctl is-active lfd 2>/dev/null)"
      testing="$(grep "^TESTING = " /etc/csf/csf.conf 2>/dev/null | grep -oP '"[01]"' | tr -d '"')"
      echo " csf: [$csf_state]  lfd: [$lfd_state]  TESTING: [${testing:-?}]"
    else
      echo " CSF: [NOT INSTALLED]"
    fi
    echo "======================================================="
    echo " 1)  Install CSF"
    echo " 2)  Start / Stop / Reload"
    echo " 3)  Port Management (TCP/UDP Â· IN/OUT)"
    echo " 4)  Block IP   (add to deny list)"
    echo " 5)  Unblock IP (remove from deny list)"
    echo " 6)  Allow IP   (whitelist)"
    echo " 7)  Remove IP from whitelist"
    echo " 8)  Show firewall rules"
    echo " 9)  Show LFD logs"
    echo " 10) PING block (ICMP_IN)"
    echo " 11) LFD â€” SSH Brute-Force Settings"
    echo " 12) Uninstall CSF"
    echo " 0)  Back"
    echo "======================================================="
    read -rp "Choose: " CSF_CHOICE
    case "$CSF_CHOICE" in
      1)  csf_install_c;         read -rp "Press Enter to continue..." ;;
      2)  csf_control_c;         read -rp "Press Enter to continue..." ;;
      3)  csf_port_mgmt_c;       read -rp "Press Enter to continue..." ;;
      4)  csf_block_ip_c;        read -rp "Press Enter to continue..." ;;
      5)  csf_unblock_ip_c;      read -rp "Press Enter to continue..." ;;
      6)  csf_allow_ip_c;        read -rp "Press Enter to continue..." ;;
      7)  csf_remove_allow_ip_c; read -rp "Press Enter to continue..." ;;
      8)  csf_show_rules_c;      read -rp "Press Enter to continue..." ;;
      9)  csf_show_logs_c;       read -rp "Press Enter to continue..." ;;
      10) csf_ping_block_c;      read -rp "Press Enter to continue..." ;;
      11) csf_lfd_ssh_mgmt_c;    read -rp "Press Enter to continue..." ;;
      12) csf_uninstall_c;       read -rp "Press Enter to continue..." ;;
      0)  return ;;
      *)  echo "Invalid choice."; sleep 1 ;;
    esac
  done
}


# =======================================================
# GOST Multi-Tunnel Manager
# Multiple named tunnels, each to a different destination.
# Forwarding: this-server:PORT -> destination:PORT (same port)
# Each tunnel = its own systemd service: gostm_<name>.service
# Supports TCP / UDP / gRPC, IPv4 and IPv6 destinations.
# =======================================================

GOST_BIN_M="/usr/local/bin/gost"
GOST_SVC_PREFIX_M="gostm_"
GOST_SVC_DIR_M="/etc/systemd/system"

gost_ok_m()   { echo -e "\e[32m[OK]\e[0m $1"; }
gost_err_m()  { echo -e "\e[31m[ERR]\e[0m $1"; }
gost_info_m() { echo -e "\e[34m[*]\e[0m $1"; }
gost_warn_m() { echo -e "\e[33m[!]\e[0m $1"; }

gost_valid_name_m() {
  [[ "$1" =~ ^[A-Za-z0-9_-]+$ ]]
}

gost_ensure_bin_m() {
  if [ -x "$GOST_BIN_M" ]; then return 0; fi
  gost_warn_m "gost binary not found at $GOST_BIN_M"
  read -rp "Install GOST v3 now? [y/N]: " c
  case "$c" in y|Y|yes|YES|Yes) ;; *) gost_err_m "Cannot continue without gost."; return 1 ;; esac
  command -v wget >/dev/null 2>&1 || { apt-get update -y && apt-get install -y wget tar curl; }
  gost_info_m "Downloading GOST v3..."
  local url="https://github.com/go-gost/gost/releases/download/v3.0.0/gost_3.0.0_linux_amd64.tar.gz"
  wget -qO /tmp/gost.tar.gz "$url" || { gost_err_m "Download failed."; return 1; }
  [ -s /tmp/gost.tar.gz ] || { gost_err_m "Downloaded file is empty."; return 1; }
  tar -xzf /tmp/gost.tar.gz -C /usr/local/bin/ gost 2>/dev/null || \
    tar -xzf /tmp/gost.tar.gz -C /usr/local/bin/
  chmod +x "$GOST_BIN_M"
  rm -f /tmp/gost.tar.gz
  [ -x "$GOST_BIN_M" ] && gost_ok_m "GOST installed." || { gost_err_m "Install failed."; return 1; }
}

gost_create_m() {
  clear
  echo "======================================================="
  echo " GOST Multi-Tunnel â€” Create New"
  echo "======================================================="
  echo " Forwards this-server:PORT -> destination:PORT (same port)"
  echo "======================================================="
  gost_ensure_bin_m || return 1

  read -rp "Tunnel name (letters/numbers/-/_): " name
  if ! gost_valid_name_m "$name"; then
    gost_err_m "Invalid name. Use only letters, numbers, - and _"; return 1
  fi
  local svc="${GOST_SVC_DIR_M}/${GOST_SVC_PREFIX_M}${name}.service"
  if [ -f "$svc" ]; then
    gost_err_m "A tunnel named '$name' already exists. Delete it first or pick another name."
    return 1
  fi

  read -rp "Destination IP (IPv4 or IPv6): " dest
  [ -n "$dest" ] || { gost_err_m "Destination required."; return 1; }

  echo "Ports: comma-separated (e.g. 8880,2052,443)"
  read -rp "Ports: " ports
  [ -n "$ports" ] || { gost_err_m "At least one port required."; return 1; }

  echo "Protocol:  1) TCP   2) UDP   3) gRPC"
  read -rp "Choice: " p
  case "$p" in
    1) proto="tcp" ;;
    2) proto="udp" ;;
    3) proto="grpc" ;;
    *) gost_err_m "Invalid protocol."; return 1 ;;
  esac

  local dest_fmt="$dest"
  [[ "$dest" == *:* ]] && dest_fmt="[$dest]"

  local exec_line="ExecStart=${GOST_BIN_M}"
  local good=0
  IFS=',' read -ra parr <<< "$ports"
  for raw in "${parr[@]}"; do
    local port; port="$(echo "$raw" | tr -d ' ')"
    [ -z "$port" ] && continue
    if ! [[ "$port" =~ ^[0-9]+$ ]] || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
      gost_err_m "Invalid port: $port"; return 1
    fi
    exec_line+=" -L=${proto}://:${port}/${dest_fmt}:${port}"
    good=1
  done
  [ "$good" -eq 1 ] || { gost_err_m "No valid ports."; return 1; }

  cat > "$svc" <<EOF
[Unit]
Description=GOST Multi-Tunnel ($name -> $dest)
After=network.target
Wants=network.target

[Service]
Type=simple
Environment="GOST_LOGGER_LEVEL=fatal"
$exec_line
Restart=always
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable "${GOST_SVC_PREFIX_M}${name}" >/dev/null 2>&1
  systemctl restart "${GOST_SVC_PREFIX_M}${name}"
  sleep 2

  echo
  if systemctl is-active --quiet "${GOST_SVC_PREFIX_M}${name}"; then
    gost_ok_m "Tunnel '$name' is RUNNING."
    echo " Forwards:"
    for raw in "${parr[@]}"; do
      local port; port="$(echo "$raw" | tr -d ' ')"
      [ -n "$port" ] && echo "   this-server:$port -> $dest:$port ($proto)"
    done
  else
    gost_err_m "Tunnel failed to start. Recent logs:"
    journalctl -u "${GOST_SVC_PREFIX_M}${name}" -n 15 --no-pager
  fi

  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    echo
    gost_warn_m "ufw is active. Allow your ports, e.g.:"
    for raw in "${parr[@]}"; do
      local port; port="$(echo "$raw" | tr -d ' ')"
      [ -n "$port" ] && echo "   ufw allow $port"
    done
  fi
}

gost_list_m() {
  clear
  echo "======================================================="
  echo " GOST Multi-Tunnel â€” List"
  echo "======================================================="
  shopt -s nullglob
  local files=("${GOST_SVC_DIR_M}/${GOST_SVC_PREFIX_M}"*.service)
  shopt -u nullglob
  if [ ${#files[@]} -eq 0 ]; then
    gost_warn_m "No GOST tunnels created yet."
    return 0
  fi
  for f in "${files[@]}"; do
    local base name state dest
    base="$(basename "$f")"
    name="${base#$GOST_SVC_PREFIX_M}"; name="${name%.service}"
    state="$(systemctl is-active "$base" 2>/dev/null)"
    dest="$(grep -oP 'Description=GOST Multi-Tunnel \(\K[^)]+' "$f")"
    echo -e "\e[96m$name\e[0m  [$state]"
    echo "   $dest"
    grep -oP -- '-L=\K[^ ]+' "$f" | sed 's/^/     /'
    echo
  done
}

gost_delete_m() {
  clear
  echo "======================================================="
  echo " GOST Multi-Tunnel â€” Delete"
  echo "======================================================="
  shopt -s nullglob
  local files=("${GOST_SVC_DIR_M}/${GOST_SVC_PREFIX_M}"*.service)
  shopt -u nullglob
  if [ ${#files[@]} -eq 0 ]; then
    gost_warn_m "No tunnels to delete."; return 0
  fi
  echo "Existing tunnels:"
  for f in "${files[@]}"; do
    local base name; base="$(basename "$f")"
    name="${base#$GOST_SVC_PREFIX_M}"; name="${name%.service}"
    echo "  - $name"
  done
  echo
  read -rp "Name to delete: " name
  gost_valid_name_m "$name" || { gost_err_m "Invalid name."; return 1; }
  local svc="${GOST_SVC_DIR_M}/${GOST_SVC_PREFIX_M}${name}.service"
  [ -f "$svc" ] || { gost_err_m "No tunnel named '$name'."; return 1; }
  read -rp "Confirm delete '$name'? [y/N]: " c
  case "$c" in y|Y|yes|YES|Yes) ;; *) echo "Cancelled."; return 0 ;; esac
  systemctl disable --now "${GOST_SVC_PREFIX_M}${name}" >/dev/null 2>&1
  rm -f "$svc"
  systemctl daemon-reload
  gost_ok_m "Tunnel '$name' deleted."
}

gost_status_m() {
  clear
  echo "======================================================="
  echo " GOST Multi-Tunnel â€” Status / Logs"
  echo "======================================================="
  shopt -s nullglob
  local files=("${GOST_SVC_DIR_M}/${GOST_SVC_PREFIX_M}"*.service)
  shopt -u nullglob
  if [ ${#files[@]} -eq 0 ]; then
    gost_warn_m "No GOST tunnels found."; return 0
  fi
  local names=()
  local i=1
  echo "Choose a tunnel:"
  for f in "${files[@]}"; do
    local base name state
    base="$(basename "$f")"
    name="${base#$GOST_SVC_PREFIX_M}"; name="${name%.service}"
    state="$(systemctl is-active "$base" 2>/dev/null)"
    names+=("$name")
    echo "  $i) $name  [$state]"
    i=$((i+1))
  done
  echo
  read -rp "Number: " pick
  if ! [[ "$pick" =~ ^[0-9]+$ ]] || [ "$pick" -lt 1 ] || [ "$pick" -gt "${#names[@]}" ]; then
    gost_err_m "Invalid choice."; return 1
  fi
  local selected="${names[$((pick-1))]}"
  local unit="${GOST_SVC_PREFIX_M}${selected}"
  echo
  systemctl status "$unit" --no-pager | head -15
  echo
  echo "Last 20 log lines:"
  journalctl -u "$unit" -n 20 --no-pager
}

gost_restart_all_m() {
  clear
  echo "======================================================="
  echo " GOST Multi-Tunnel â€” Restart ALL"
  echo "======================================================="
  shopt -s nullglob
  local files=("${GOST_SVC_DIR_M}/${GOST_SVC_PREFIX_M}"*.service)
  shopt -u nullglob
  [ ${#files[@]} -eq 0 ] && { gost_warn_m "No GOST tunnels."; return 0; }
  systemctl daemon-reload
  for f in "${files[@]}"; do
    local base; base="$(basename "$f")"
    systemctl restart "$base"
    gost_ok_m "Restarted $base"
  done
}

gost_uninstall_all_m() {
  clear
  echo "======================================================="
  echo " GOST Multi-Tunnel â€” Uninstall ALL"
  echo "======================================================="
  shopt -s nullglob
  local files=("${GOST_SVC_DIR_M}/${GOST_SVC_PREFIX_M}"*.service)
  shopt -u nullglob
  [ ${#files[@]} -eq 0 ] && { gost_warn_m "No GOST tunnels to remove."; return 0; }
  read -rp "Remove ALL GOST tunnels (gostm_*)? [y/N]: " c
  case "$c" in y|Y|yes|YES|Yes) ;; *) echo "Cancelled."; return 0 ;; esac
  for f in "${files[@]}"; do
    local base; base="$(basename "$f")"
    systemctl disable --now "$base" >/dev/null 2>&1
    rm -f "$f"
  done
  systemctl daemon-reload
  gost_ok_m "All GOST tunnels removed."
  read -rp "Also remove gost binary ($GOST_BIN_M)? [y/N]: " rb
  case "$rb" in y|Y|yes|YES|Yes) rm -f "$GOST_BIN_M"; gost_ok_m "gost binary removed." ;; esac
}

gost_auto_clear_cache_m() {
  clear
  echo "======================================================="
  echo " GOST â€” Auto Clear Cache"
  echo "======================================================="
  echo " 1) Enable Auto Clear Cache"
  echo " 2) Disable Auto Clear Cache"
  echo " 0) Back"
  echo "======================================================="
  read -rp "Choose: " acc_choice
  case "$acc_choice" in
    1)
      read -rp "Interval in days (e.g. 1=daily, 7=weekly): " interval_days
      if ! [[ "$interval_days" =~ ^[0-9]+$ ]] || [ "$interval_days" -lt 1 ]; then
        gost_err_m "Invalid interval."; return 1
      fi
      local cron_interval="0 0 */${interval_days} * *"
      (crontab -l 2>/dev/null | grep -v "drop_caches"; \
       echo "${cron_interval} sync; echo 1 > /proc/sys/vm/drop_caches && sync; echo 2 > /proc/sys/vm/drop_caches && sync; echo 3 > /proc/sys/vm/drop_caches") \
        | crontab -
      gost_ok_m "Auto Clear Cache enabled (every ${interval_days} day(s))."
      ;;
    2)
      crontab -l 2>/dev/null | grep -v "drop_caches" | crontab -
      gost_ok_m "Auto Clear Cache disabled."
      ;;
    0) return ;;
    *) gost_err_m "Invalid choice." ;;
  esac
}

gost_multi_menu() {
  while true; do
    clear
    echo "======================================================="
    echo " GOST Multi-Tunnel Menu"
    echo "======================================================="
    echo " Forward this-server:PORT -> destination:PORT (same port)"
    echo " Each tunnel is its own systemd service (gostm_<name>)"
    echo " Supports TCP / UDP / gRPC Â· IPv4 and IPv6"
    echo "======================================================="
    echo " 1) Create tunnel"
    echo " 2) List tunnels"
    echo " 3) Delete tunnel"
    echo " 4) Status / logs of a tunnel"
    echo " 5) Restart ALL tunnels"
    echo " 6) Uninstall ALL tunnels"
    echo " 7) Auto Clear Cache"
    echo " 0) Back"
    echo "======================================================="
    read -rp "Choose: " GOST_M_CHOICE
    case "$GOST_M_CHOICE" in
      1) gost_create_m;            read -rp "Press Enter to return to menu..." ;;
      2) gost_list_m;              read -rp "Press Enter to return to menu..." ;;
      3) gost_delete_m;            read -rp "Press Enter to return to menu..." ;;
      4) gost_status_m;            read -rp "Press Enter to return to menu..." ;;
      5) gost_restart_all_m;       read -rp "Press Enter to return to menu..." ;;
      6) gost_uninstall_all_m;     read -rp "Press Enter to return to menu..." ;;
      7) gost_auto_clear_cache_m;  read -rp "Press Enter to return to menu..." ;;
      0) return ;;
      *) echo "Invalid choice."; sleep 1 ;;
    esac
  done
}


# =======================================================
# GECKO Relay Tunnel
# Hysteria2 + Gecko obfs tunnel between two servers.
# Kharej (exit) = server side.  Iran (entry) = client side.
# Each tunnel lives in: /etc/hysteria2-gtunnels/<name>/
# Service per instance: hysteria2-gtunnel@<name>.service
# =======================================================

GTUN_DIR="/etc/hysteria2-gtunnels"
GTUN_SVC_TEMPLATE="/etc/systemd/system/hysteria2-gtunnel@.service"
GTUN_BIN="/usr/local/bin/hysteria"
GTUN_TLS_DIR="/etc/hysteria2-gtunnels/tls"
GECKO_MIN_PKT=512
GECKO_MAX_PKT=1200

# ---- helpers ----

gtun_slug() {
  echo "$1" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_-]/-/g' | sed 's/--*/-/g' | sed 's/^-//;s/-$//'
}

gtun_idir() { printf '%s/%s' "$GTUN_DIR" "$1"; }

gtun_meta_set() { mkdir -p "$(gtun_idir "$1")"; echo "$3" > "$(gtun_idir "$1")/$2.meta"; }
gtun_meta_get() { local f="$(gtun_idir "$1")/$2.meta"; [ -f "$f" ] && cat "$f" || echo ""; }

gtun_instances() {
  [ -d "$GTUN_DIR" ] || return 0
  find "$GTUN_DIR" -maxdepth 1 -mindepth 1 -type d -printf '%f\n' 2>/dev/null \
    | grep -v '^tls$' | sort
}

gtun_svc() { printf 'hysteria2-gtunnel@%s.service' "$1"; }

gtun_svc_state() {
  systemctl is-active "$(gtun_svc "$1")" 2>/dev/null || echo "inactive"
}

gtun_yaml_quote() {
  python3 -c 'import sys,json; print(json.dumps(sys.argv[1]))' "$1"
}

gtun_urlencode() {
  python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

gtun_parse_link() {
  python3 - "$1" <<'PY_GTUN'
import json, re, sys, urllib.parse
try:
    u = urllib.parse.urlsplit(sys.argv[1].strip())
    if u.scheme not in ('hy2', 'hysteria2') or not u.hostname or not u.username:
        raise ValueError('Use a complete hy2:// or hysteria2:// link.')
    q = urllib.parse.parse_qs(u.query, keep_blank_values=True)
    def param(k, default=''):
        values = q.get(k, [default])
        if len(values) != 1: raise ValueError('Duplicate link parameter: '+k)
        return values[0]
    if param('obfs') != 'gecko':
        raise ValueError('This menu requires a Gecko link; Salamander links are not Gecko tunnels.')
    authority = u.netloc.rsplit('@', 1)[-1]
    port = authority.split(']',1)[1].lstrip(':') if authority.startswith('[') else (authority.rsplit(':',1)[1] if ':' in authority else '')
    port = param('mport') or port or '443'
    if not re.fullmatch(r'[0-9]{1,5}(-[0-9]{1,5})?', port): raise ValueError('Invalid port/range.')
    bounds = list(map(int, port.split('-')))
    if not all(1 <= n <= 65535 for n in bounds) or bounds[0] > bounds[-1]: raise ValueError('Invalid port/range.')
    pin = param('pinSHA256').replace(':','').lower()
    if pin and not re.fullmatch(r'[0-9a-f]{64}',pin): raise ValueError('Invalid pinSHA256.')
    obfs = param('obfs-password')
    if not obfs: raise ValueError('Missing Gecko password.')
    print(json.dumps(dict(server_ip=u.hostname,port='-'.join(map(str,bounds)),auth=urllib.parse.unquote(u.netloc.rsplit('@',1)[0]),obfs=obfs,sni=param('sni',u.hostname),pin=pin)))
except (ValueError, TypeError) as e:
    print(str(e), file=sys.stderr); sys.exit(1)
PY_GTUN
}

gtun_ensure_binary() {
  local dependency
  for dependency in python3 jq openssl curl; do
    command -v "$dependency" >/dev/null 2>&1 || {
      apt-get update -y && apt-get install -y "$dependency" || return 1
    }
  done
  if [ -x "$GTUN_BIN" ]; then return 0; fi
  echo "Hysteria binary not found at $GTUN_BIN. Installing..."
  local arch
  case "$(uname -m)" in
    x86_64|amd64)   arch="amd64" ;;
    aarch64|arm64)  arch="arm64" ;;
    armv7l|armv7)   arch="armv7" ;;
    i386|i686)      arch="386"   ;;
    *) echo "Unsupported architecture."; return 1 ;;
  esac
  command -v curl >/dev/null 2>&1 || { apt-get update -y && apt-get install -y curl; }
  local url="https://github.com/apernet/hysteria/releases/download/app%2Fv2.9.2/hysteria-linux-${arch}"
  local tmp; tmp="$(mktemp /tmp/hysteria-gtun.XXXXXX)"
  if ! curl -fL --retry 3 --retry-delay 2 -o "$tmp" "$url"; then
    rm -f "$tmp"; echo "Download failed."; return 1
  fi
  install -m 0755 "$tmp" "$GTUN_BIN.new"
  mv -f "$GTUN_BIN.new" "$GTUN_BIN"
  rm -f "$tmp"
  echo "Hysteria installed."
}

gtun_gen_tls() {
  local sni="$1"
  mkdir -p "$GTUN_TLS_DIR"
  if [ -f "$GTUN_TLS_DIR/cert.crt" ] && [ -f "$GTUN_TLS_DIR/cert.key" ]; then return 0; fi
  command -v openssl >/dev/null 2>&1 || { apt-get update -y && apt-get install -y openssl; }
  openssl req -x509 -nodes -newkey ec:<(openssl ecparam -name prime256v1) \
    -keyout "$GTUN_TLS_DIR/cert.key" \
    -out    "$GTUN_TLS_DIR/cert.crt" \
    -subj   "/CN=${sni:-www.google.com}" \
    -days 3650 >/dev/null 2>&1
  chmod 600 "$GTUN_TLS_DIR/cert.key"
}

gtun_install_template() {
  [ -f "$GTUN_SVC_TEMPLATE" ] && return 0
  cat > "$GTUN_SVC_TEMPLATE" <<EOF
[Unit]
Description=GECKO Relay Tunnel (%i)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
Environment=HYSTERIA_LOG_LEVEL=error
ExecStart=/bin/bash /etc/hysteria2-gtunnels/%i/run.sh
Restart=always
RestartSec=5
LimitNOFILE=1048576
LogRateLimitIntervalSec=30s
LogRateLimitBurst=100

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
}

gtun_write_run_script() {
  local name="$1" role="$2" dir
  dir="$(gtun_idir "$name")"
  cat > "$dir/run.sh" <<EOF
#!/bin/bash
exec $GTUN_BIN $([ "$role" = "exit" ] && echo "server" || echo "client") -c "$dir/config.yaml"
EOF
  chmod +x "$dir/run.sh"
}

gtun_start() {
  local name="$1"
  systemctl daemon-reload
  systemctl enable "$(gtun_svc "$name")" >/dev/null 2>&1
  systemctl restart "$(gtun_svc "$name")"
  sleep 2
  if systemctl is-active --quiet "$(gtun_svc "$name")"; then
    echo "Service '$name' is running. End-to-end forwarding has not been verified."
    return 0
  else
    echo "Tunnel '$name' failed to start. Recent log:"
    journalctl -u "$(gtun_svc "$name")" -n 15 --no-pager
    return 1
  fi
}

# ---- Kharej (exit/server) ----

gtun_write_exit_config() {
  local name="$1" dir; dir="$(gtun_idir "$name")"
  local port auth obfs sni up down
  port="$(gtun_meta_get "$name" PORT)"
  auth="$(gtun_meta_get "$name" AUTH)"
  obfs="$(gtun_meta_get "$name" OBFS)"
  sni="$(gtun_meta_get "$name"  SNI)";  sni="${sni:-www.google.com}"
  up="$(gtun_meta_get "$name"   UP)";   up="${up:-100}"
  down="$(gtun_meta_get "$name" DOWN)"; down="${down:-100}"

  local AUTH_Y OBFS_Y
  AUTH_Y="$(gtun_yaml_quote "$auth")"
  OBFS_Y="$(gtun_yaml_quote "$obfs")"

  cat > "$dir/config.yaml" <<EOF
listen: :${port}

tls:
  cert: ${GTUN_TLS_DIR}/cert.crt
  key:  ${GTUN_TLS_DIR}/cert.key
  sniGuard: disable

auth:
  type: password
  password: ${AUTH_Y}

obfs:
  type: gecko
  gecko:
    password: ${OBFS_Y}
    minPacketSize: ${GECKO_MIN_PKT}
    maxPacketSize: ${GECKO_MAX_PKT}

bandwidth:
  up:   ${up} mbps
  down: ${down} mbps

quic:
  initStreamReceiveWindow: 8388608
  maxStreamReceiveWindow: 8388608
  initConnReceiveWindow: 20971520
  maxConnReceiveWindow: 20971520
  maxIdleTimeout: 60s
  keepAlivePeriod: 10s
  maxIncomingStreams: 1024
  disablePathMTUDiscovery: false
EOF
}

gtun_write_entry_config() {
  local name="$1" dir; dir="$(gtun_idir "$name")"
  local server_ip port ports auth obfs up down hop_interval sni pin authority
  server_ip="$(gtun_meta_get "$name" REMOTE_IP)"
  port="$(gtun_meta_get "$name"      PORT)"
  ports="$(gtun_meta_get "$name"     PORTS)"
  auth="$(gtun_meta_get "$name"      AUTH)"
  obfs="$(gtun_meta_get "$name"      OBFS)"
  up="$(gtun_meta_get "$name"        UP)";  up="${up:-100}"
  down="$(gtun_meta_get "$name"      DOWN)"; down="${down:-100}"
  hop_interval="$(gtun_meta_get "$name" HOP_INTERVAL)"; hop_interval="${hop_interval:-30s}"

  sni="$(gtun_meta_get "$name" SNI)"; sni="${sni:-www.google.com}"
  pin="$(gtun_meta_get "$name" PIN_SHA256)"
  authority="$server_ip"
  [[ "$authority" == *:* ]] && authority="[$authority]"

  local AUTH_Y OBFS_Y
  AUTH_Y="$(gtun_yaml_quote "$auth")"
  OBFS_Y="$(gtun_yaml_quote "$obfs")"

  {
    echo "server: $(gtun_yaml_quote "${authority}:${port}")"
    echo ""
    echo "auth: ${AUTH_Y}"
    echo ""
    echo "tls:"
    echo "  sni: $(gtun_yaml_quote "$sni")"
    echo "  insecure: true"
    [[ -n "$pin" ]] && echo "  pinSHA256: $(gtun_yaml_quote "$pin")"
    echo ""
    echo "obfs:"
    echo "  type: gecko"
    echo "  gecko:"
    echo "    password: ${OBFS_Y}"
    echo "    minPacketSize: ${GECKO_MIN_PKT}"
    echo "    maxPacketSize: ${GECKO_MAX_PKT}"
    echo ""
    echo "bandwidth:"
    echo "  up:   ${up} mbps"
    echo "  down: ${down} mbps"
    echo ""
    echo "fastOpen: false"
    echo ""
    echo "quic:"
    echo "  initStreamReceiveWindow: 8388608"
    echo "  maxStreamReceiveWindow: 8388608"
    echo "  initConnReceiveWindow: 20971520"
    echo "  maxConnReceiveWindow: 20971520"
    echo "  maxIdleTimeout: 60s"
    echo "  keepAlivePeriod: 10s"
    echo "  maxIncomingStreams: 1024"
    echo "  disablePathMTUDiscovery: false"
    if [[ "$port" == *-* ]]; then
      echo ""
      echo "transport:"
      echo "  type: udp"
      echo "  udp:"
      echo "    hopInterval: ${hop_interval}"
    fi
    echo ""
    echo "tcpForwarding:"
    local p
    IFS=',' read -ra parr <<< "$ports"
    for p in "${parr[@]}"; do
      p="$(echo "$p" | tr -d ' ')"
      [ -n "$p" ] || continue
      echo "  - listen: :${p}"
      echo "    remote: 127.0.0.1:${p}"
    done
    echo ""
    echo "udpForwarding:"
    for p in "${parr[@]}"; do
      p="$(echo "$p" | tr -d ' ')"
      [ -n "$p" ] || continue
      echo "  - listen: :${p}"
      echo "    remote: 127.0.0.1:${p}"
      echo "    timeout: 60s"
    done
  } > "$dir/config.yaml"
}

gtun_make_link() {
  local name="$1"
  local server_ip port auth obfs sni remark
  server_ip="$(gtun_meta_get "$name" SERVER_IP)"
  port="$(gtun_meta_get "$name"      PORT)"
  auth="$(gtun_meta_get "$name"      AUTH)"
  obfs="$(gtun_meta_get "$name"      OBFS)"
  sni="$(gtun_meta_get "$name"       SNI)";    sni="${sni:-www.google.com}"
  remark="$(gtun_meta_get "$name"    REMARK)"; remark="${remark:-GECKO-RELAY-$name}"

  local EA EO ES ER pin
  pin="$(hysteria2_certificate_pin "$GTUN_TLS_DIR/cert.crt")" || return 1
  [[ "$server_ip" == *:* && "$server_ip" != \[*\] ]] && server_ip="[$server_ip]"
  EA="$(gtun_urlencode "$auth")"
  EO="$(gtun_urlencode "$obfs")"
  ES="$(gtun_urlencode "$sni")"
  ER="$(gtun_urlencode "$remark")"

  # Port hopping: use mport= for ranges
  local port_param
  if [[ "$port" == *-* ]]; then
    port_param="mport=${port}"
    port="${port%%-*}"  # main port for the URI host
  else
    port_param=""
  fi

  local link="hy2://${EA}@${server_ip}:${port}?sni=${ES}&insecure=1&allowInsecure=1&pinSHA256=${pin}&obfs=gecko&obfs-password=${EO}"
  [ -n "$port_param" ] && link="${link}&${port_param}"
  link="${link}#${ER}"
  echo "$link"
}

# ---- Setup: Kharej ----

gtun_setup_kharej() {
  clear
  echo "======================================================="
  echo " GECKO Relay Tunnel â€” Kharej (Exit) Setup"
  echo "======================================================="
  echo "This server will be the EXIT node."
  echo "Run setup on Iran (entry) after this completes."
  echo "======================================================="
  [ "$(id -u)" -eq 0 ] || { echo "Please run as root."; return 1; }

  gtun_ensure_binary   || return 1
  gtun_install_template

  local raw name
  read -rp "Tunnel name [gtun1]: " raw
  raw="${raw:-gtun1}"
  name="$(gtun_slug "$raw")"
  if [ -z "$name" ]; then echo "Invalid name."; return 1; fi
  if [ -d "$(gtun_idir "$name")" ]; then
    echo "Tunnel '$name' already exists. Delete it first."
    return 1
  fi
  mkdir -p "$(gtun_idir "$name")"
  gtun_meta_set "$name" ROLE "exit"

  local DEFAULT_AUTH DEFAULT_OBFS
  DEFAULT_AUTH="$(openssl rand -hex 16 2>/dev/null || cat /proc/sys/kernel/random/uuid | tr -d '-')"
  DEFAULT_OBFS="$(openssl rand -base64 18 2>/dev/null | tr -d '=+/' || cat /proc/sys/kernel/random/uuid)"

  local AUTH OBFS SNI REMARK PORT UP DOWN
  read -rp "Auth password [$DEFAULT_AUTH]: " AUTH;   AUTH="${AUTH:-$DEFAULT_AUTH}"
  read -rp "Gecko obfs password [$DEFAULT_OBFS]: " OBFS; OBFS="${OBFS:-$DEFAULT_OBFS}"
  read -rp "SNI / certificate CN [www.google.com]: " SNI; SNI="${SNI:-www.google.com}"
  read -rp "Link port (or range e.g. 8000-9000 for hopping) [443]: " PORT; PORT="${PORT:-443}"
  if ! validate_port_or_range_hy2_global "$PORT" 2>/dev/null; then
    if [[ ! "$PORT" =~ ^[0-9]+-[0-9]+$ ]] && ! [[ "$PORT" =~ ^[0-9]+$ && "$PORT" -ge 1 && "$PORT" -le 65535 ]]; then
      echo "Invalid port or range."; rm -rf "$(gtun_idir "$name")"; return 1
    fi
  fi
  read -rp "Remark [GECKO-RELAY-${name}]: " REMARK; REMARK="${REMARK:-GECKO-RELAY-${name}}"
  read -rp "Upload mbps [100]: " UP;   UP="${UP:-100}"
  read -rp "Download mbps [100]: " DOWN; DOWN="${DOWN:-100}"

  gtun_meta_set "$name" AUTH    "$AUTH"
  gtun_meta_set "$name" OBFS    "$OBFS"
  gtun_meta_set "$name" SNI     "$SNI"
  gtun_meta_set "$name" PORT    "$PORT"
  gtun_meta_set "$name" REMARK  "$REMARK"
  gtun_meta_set "$name" UP      "$UP"
  gtun_meta_set "$name" DOWN    "$DOWN"

  gtun_gen_tls "$SNI"
  gtun_write_exit_config "$name"
  gtun_write_run_script  "$name" "exit"

  # Firewall
  local main_port="${PORT%%-*}"
  command -v ufw >/dev/null 2>&1 && ufw allow "${main_port}/udp" >/dev/null 2>&1 || true
  if [[ "$PORT" == *-* ]]; then
    local p2="${PORT##*-}"
    command -v ufw >/dev/null 2>&1 && ufw allow "${main_port}:${p2}/udp" >/dev/null 2>&1 || true
  fi

  gtun_start "$name" || return 1

  # Save public IP for link generation
  local SERVER_IP
  SERVER_IP="$(curl -4fsSL --max-time 6 https://api.ipify.org 2>/dev/null \
             || curl -4fsSL --max-time 6 https://ifconfig.me 2>/dev/null \
             || hostname -I | awk '{print $1}')"
  gtun_meta_set "$name" SERVER_IP "$SERVER_IP"

  local link; link="$(gtun_make_link "$name")" || return 1
  echo "$link" > "$(gtun_idir "$name")/link.txt"

  echo
  echo "======================================================="
  echo " GECKO Relay Tunnel '$name' service started on Kharej."
  echo "======================================================="
  echo " Link port : $PORT"
  echo " Auth      : $AUTH"
  echo " Obfs      : $OBFS"
  echo "-------------------------------------------------------"
  echo " Share link (add to Iran entry):"
  echo ""
  echo " $link"
  echo ""
  echo " Link saved: $(gtun_idir "$name")/link.txt"
  echo "======================================================="
  echo
  echo "Next: run this script on the IRAN server, choose"
  echo "'GECKO Relay Tunnel Menu' -> 'Iran: Connect from link',"
  echo "and paste the link above."
}

# ---- Setup: Iran (entry from link) ----

gtun_setup_iran() {
  clear
  echo "======================================================="
  echo " GECKO Relay Tunnel â€” Iran (Entry) Setup"
  echo "======================================================="
  echo "This server will be the ENTRY node."
  echo "You need the hy2://... link from the Kharej setup."
  echo "======================================================="
  [ "$(id -u)" -eq 0 ] || { echo "Please run as root."; return 1; }

  gtun_ensure_binary   || return 1
  gtun_install_template

  local raw name
  read -rp "Tunnel name [gtun1]: " raw
  raw="${raw:-gtun1}"
  name="$(gtun_slug "$raw")"
  if [ -z "$name" ]; then echo "Invalid name."; return 1; fi
  if [ -d "$(gtun_idir "$name")" ]; then
    echo "Tunnel '$name' already exists. Delete it first."
    return 1
  fi
  mkdir -p "$(gtun_idir "$name")"
  gtun_meta_set "$name" ROLE "entry"

  local link
  read -rp "Paste hy2://... link from Kharej: " link
  local parsed server_ip auth obfs sni effective_port pin
  parsed="$(gtun_parse_link "$link")" || { echo "Invalid relay link."; rm -rf "$(gtun_idir "$name")"; return 1; }
  server_ip="$(jq -r '.server_ip' <<<"$parsed")"
  auth="$(jq -r '.auth' <<<"$parsed")"
  obfs="$(jq -r '.obfs' <<<"$parsed")"
  sni="$(jq -r '.sni' <<<"$parsed")"
  pin="$(jq -r '.pin' <<<"$parsed")"
  effective_port="$(jq -r '.port' <<<"$parsed")"

  local ports UP DOWN
  echo "Ports to forward from this server (comma-separated, e.g. 443,8080,2087):"
  read -rp "Ports: " ports
  [ -n "$ports" ] || { echo "At least one port required."; rm -rf "$(gtun_idir "$name")"; return 1; }
  read -rp "Upload mbps [100]: "   UP;   UP="${UP:-100}"
  read -rp "Download mbps [100]: " DOWN; DOWN="${DOWN:-100}"
  if [[ "$effective_port" == *-* ]]; then
    local hi; read -rp "Port hop interval [30s]: " hi
    gtun_meta_set "$name" HOP_INTERVAL "${hi:-30s}"
  fi

  gtun_meta_set "$name" REMOTE_IP "$server_ip"
  gtun_meta_set "$name" PORT      "$effective_port"
  gtun_meta_set "$name" AUTH      "$auth"
  gtun_meta_set "$name" OBFS      "$obfs"
  gtun_meta_set "$name" SNI       "$sni"
  gtun_meta_set "$name" PIN_SHA256 "$pin"
  gtun_meta_set "$name" PORTS     "$ports"
  gtun_meta_set "$name" UP        "$UP"
  gtun_meta_set "$name" DOWN      "$DOWN"

  gtun_write_entry_config "$name"
  gtun_write_run_script   "$name" "entry"

  # Open user ports in firewall
  local p
  IFS=',' read -ra parr <<< "$ports"
  for p in "${parr[@]}"; do
    p="$(echo "$p" | tr -d ' ')"
    [ -n "$p" ] || continue
    command -v ufw >/dev/null 2>&1 && ufw allow "${p}/udp" >/dev/null 2>&1 || true
    command -v ufw >/dev/null 2>&1 && ufw allow "${p}/tcp" >/dev/null 2>&1 || true
  done

  gtun_start "$name" || return 1

  echo
  echo "======================================================="
  echo " GECKO Relay Tunnel '$name' service started on Iran."
  echo "======================================================="
  echo " Exit (Kharej)  : ${server_ip}:${effective_port}"
  echo " Forwarded ports: ${ports}"
  echo "======================================================="
  echo "Point your clients at THIS server's IP on those ports."
}

# ---- List / Status / Delete / Restart ----

gtun_list() {
  clear
  echo "======================================================="
  echo " GECKO Relay Tunnels"
  echo "======================================================="
  local any=0
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    any=1
    local role state remote ports
    role="$(gtun_meta_get "$name" ROLE)"
    state="$(gtun_svc_state "$name")"
    remote="$(gtun_meta_get "$name" REMOTE_IP)"
    ports="$(gtun_meta_get "$name" PORTS)"
    local port; port="$(gtun_meta_get "$name" PORT)"
    if [ "$role" = "exit" ]; then
      echo "  * $name  [exit]  listen :${port}  [$state]"
    else
      echo "  * $name  [entry] -> ${remote}:${port}  ports:${ports}  [$state]"
    fi
  done < <(gtun_instances)
  [ "$any" -eq 0 ] && echo "  No GECKO relay tunnels configured."
  echo "======================================================="
}

gtun_pick() {
  local names=() name i=1
  while IFS= read -r name; do [ -n "$name" ] && names+=("$name"); done < <(gtun_instances)
  if [ "${#names[@]}" -eq 0 ]; then echo "No tunnels found."; return 1; fi
  echo "Choose a tunnel:"
  for name in "${names[@]}"; do
    local role state
    role="$(gtun_meta_get "$name" ROLE)"
    state="$(gtun_svc_state "$name")"
    echo "  $i) $name  [$role] [$state]"
    i=$((i+1))
  done
  local pick
  read -rp "Number: " pick
  if ! [[ "$pick" =~ ^[0-9]+$ ]] || [ "$pick" -lt 1 ] || [ "$pick" -gt "${#names[@]}" ]; then
    echo "Invalid choice."; return 1
  fi
  GTUN_PICKED="${names[$((pick-1))]}"
}

gtun_show_status() {
  clear
  echo "======================================================="
  echo " GECKO Relay Tunnel â€” Status"
  echo "======================================================="
  gtun_pick || return 1
  local name="$GTUN_PICKED"
  echo
  systemctl status "$(gtun_svc "$name")" --no-pager | head -18
  echo
  echo "--- Last 20 log lines ---"
  journalctl -u "$(gtun_svc "$name")" -n 20 --no-pager
  echo
  # Show link if exit
  if [ "$(gtun_meta_get "$name" ROLE)" = "exit" ]; then
    local lf="$(gtun_idir "$name")/link.txt"
    if [ -f "$lf" ]; then
      echo "--- Share link ---"
      cat "$lf"
      echo
    fi
  fi
}

gtun_restart_one() {
  clear
  echo "======================================================="
  echo " GECKO Relay Tunnel â€” Restart"
  echo "======================================================="
  gtun_pick || return 1
  local role
  role="$(gtun_meta_get "$GTUN_PICKED" ROLE)"
  case "$role" in
    exit) gtun_write_exit_config "$GTUN_PICKED" || return 1 ;;
    entry) gtun_write_entry_config "$GTUN_PICKED" || return 1 ;;
    *) echo "Unknown tunnel role."; return 1 ;;
  esac
  gtun_write_run_script "$GTUN_PICKED" "$role" || return 1
  gtun_start "$GTUN_PICKED"
}

gtun_restart_all() {
  clear
  echo "======================================================="
  echo " GECKO Relay Tunnel â€” Restart ALL"
  echo "======================================================="
  local name any=0
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    any=1
    systemctl restart "$(gtun_svc "$name")" 2>/dev/null && echo "Restarted: $name" || echo "Failed: $name"
  done < <(gtun_instances)
  [ "$any" -eq 0 ] && echo "No tunnels to restart."
}

gtun_show_link() {
  clear
  echo "======================================================="
  echo " GECKO Relay Tunnel â€” Show Link"
  echo "======================================================="
  gtun_pick || return 1
  local name="$GTUN_PICKED"
  if [ "$(gtun_meta_get "$name" ROLE)" != "exit" ]; then
    echo "Link is only available on EXIT (Kharej) tunnels."; return 1
  fi
  # Regenerate fresh (IP might have changed)
  local SERVER_IP
  SERVER_IP="$(curl -4fsSL --max-time 6 https://api.ipify.org 2>/dev/null \
             || curl -4fsSL --max-time 6 https://ifconfig.me 2>/dev/null \
             || hostname -I | awk '{print $1}')"
  gtun_meta_set "$name" SERVER_IP "$SERVER_IP"
  local link; link="$(gtun_make_link "$name")" || return 1
  echo "$link" > "$(gtun_idir "$name")/link.txt"
  echo
  echo "$link"
  echo
  echo "(Saved to: $(gtun_idir "$name")/link.txt)"
}

gtun_delete_one() {
  clear
  echo "======================================================="
  echo " GECKO Relay Tunnel â€” Delete"
  echo "======================================================="
  gtun_pick || return 1
  local name="$GTUN_PICKED"
  read -rp "Delete tunnel '$name'? [y/N]: " c
  case "$c" in y|Y|yes|YES|Yes) ;; *) echo "Cancelled."; return 0 ;; esac
  systemctl disable --now "$(gtun_svc "$name")" >/dev/null 2>&1 || true
  rm -rf "$(gtun_idir "$name")"
  systemctl daemon-reload
  echo "Tunnel '$name' deleted."
}

gtun_uninstall_all() {
  clear
  echo "======================================================="
  echo " GECKO Relay Tunnel â€” Uninstall ALL"
  echo "======================================================="
  local names=() name
  while IFS= read -r name; do [ -n "$name" ] && names+=("$name"); done < <(gtun_instances)
  if [ "${#names[@]}" -eq 0 ]; then echo "No tunnels to remove."; return 0; fi
  read -rp "Remove ALL GECKO relay tunnels? [y/N]: " c
  case "$c" in y|Y|yes|YES|Yes) ;; *) echo "Cancelled."; return 0 ;; esac
  for name in "${names[@]}"; do
    systemctl disable --now "$(gtun_svc "$name")" >/dev/null 2>&1 || true
    rm -rf "$(gtun_idir "$name")"
    echo "Removed: $name"
  done
  rm -f "$GTUN_SVC_TEMPLATE"
  rm -rf "$GTUN_TLS_DIR"
  systemctl daemon-reload
  echo "All GECKO relay tunnels removed."
}

# ---- Main menu for this section ----

gecko_relay_tunnel_menu() {
  while true; do
    clear
    echo "======================================================="
    echo " GECKO Relay Tunnel Menu"
    echo "======================================================="
    echo " Hysteria2 + Gecko obfs tunnel: Iran <-> Kharej"
    echo " Iran entry forwards user ports to the Kharej exit."
    echo "======================================================="
    echo " 1) Kharej: Install new exit tunnel + get link"
    echo " 2) Iran:   Connect from Kharej link"
    echo " 3) List tunnels"
    echo " 4) Status / logs"
    echo " 5) Show / regenerate Kharej link"
    echo " 6) Restart one tunnel"
    echo " 7) Restart ALL tunnels"
    echo " 8) Delete a tunnel"
    echo " 9) Uninstall ALL tunnels"
    echo " 0) Back"
    echo "======================================================="
    read -rp "Choose: " GTUN_CHOICE
    case "$GTUN_CHOICE" in
      1) gtun_setup_kharej;    read -rp "Press Enter to continue..." ;;
      2) gtun_setup_iran;      read -rp "Press Enter to continue..." ;;
      3) gtun_list;            read -rp "Press Enter to continue..." ;;
      4) gtun_show_status;     read -rp "Press Enter to continue..." ;;
      5) gtun_show_link;       read -rp "Press Enter to continue..." ;;
      6) gtun_restart_one;     read -rp "Press Enter to continue..." ;;
      7) gtun_restart_all;     read -rp "Press Enter to continue..." ;;
      8) gtun_delete_one;      read -rp "Press Enter to continue..." ;;
      9) gtun_uninstall_all;   read -rp "Press Enter to continue..." ;;
      0) return ;;
      *) echo "Invalid choice."; sleep 1 ;;
    esac
  done
}

# =======================================================
# Find the best tunnel: TunTunnel benchmark with SSH coordination
# =======================================================

gecko_find_best_tunnel() {
  gecko_ensure_system_tools curl python3 ssh || return 1
  python3 -u -c "$(cat <<'PY_GECKO_TUNNEL_BENCH'
import base64
import getpass
import hashlib
import ipaddress
import os
from pathlib import Path
import re
import secrets
import shlex
import signal
import subprocess
import sys
import tempfile
import threading
import time
import zlib


# Pin the same benchmark on both hosts. Load upstream's benchmark at runtime.
SOURCE_COMMIT = "1136c2b1bef5033b0a3dbdb4cc451f14eb627cb0"
SOURCE_SHA256 = "a3b6ffcde06c2ee9bfcd64c10be2767645c3aed8922330e38696dc83c2b750d1"
SOURCE_URL = f"https://raw.githubusercontent.com/mahdiweb3/tuntunnel/{SOURCE_COMMIT}/tunnel-extra.sh"
REMOTE_SETUP = r'''
set -eu
set --
command -v python3 >/dev/null 2>&1 || set -- "$@" python3
command -v curl >/dev/null 2>&1 || set -- "$@" curl
[ "$#" -gt 0 ] || exit 0
if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update && apt-get install -y "$@"
elif command -v dnf >/dev/null 2>&1; then dnf install -y "$@"
elif command -v yum >/dev/null 2>&1; then yum install -y "$@"
elif command -v apk >/dev/null 2>&1; then apk add --no-cache "$@"
elif command -v zypper >/dev/null 2>&1; then zypper --non-interactive install "$@"
else
    printf 'Cannot install foreign benchmark prerequisites: %s\n' "$*" >&2
    exit 1
fi
'''


# Let each agent remove only its own benchmark interfaces even on SSH EOF.
AGENT_LIFETIME = '''
benchmark_interfaces = set()
original_dispatch = dispatch

def close_interfaces():
    for name in list(benchmark_interfaces):
        try:
            run(["ip", "link", "del", "dev", name], timeout=5)
        except (OSError, RuntimeError):
            pass

def end_agent(signum, _):
    raise SystemExit(128 + signum)

atexit.register(close_interfaces)
for sig in (signal.SIGHUP, signal.SIGTERM):
    signal.signal(sig, end_agent)

def dispatch(op, k):
    argv = k.get("argv", []) if op == "run" else []
    if argv[:4] == ["ip", "link", "add", "name"]:
        create = argv[4]
    elif argv[:3] == ["ip", "tunnel", "add"]:
        create = argv[3]
    else:
        create = None
    remove = argv[4] if argv[:4] == ["ip", "link", "del", "dev"] else None
    if remove and remove.startswith("gkbt") and remove not in benchmark_interfaces:
        return dict(code=0, stdout="", stderr="")
    if (argv[:3] == ["ip", "addr", "add"] or argv[:3] == ["ip", "link", "set"]):
        name = argv[-1] if argv[1] == "addr" else argv[3]
        if name.startswith("gkbt") and name not in benchmark_interfaces:
            return dict(code=1, stdout="", stderr="Benchmark interface was not created")
    result = original_dispatch(op, k)
    if create and create.startswith("gkbt") and result["code"] == 0:
        benchmark_interfaces.add(create)
    if remove and result["code"] == 0:
        benchmark_interfaces.discard(remove)
    return result

'''


def load_benchmark(remote):
    download = ["curl", "-fsSL", "--connect-timeout", "10", "--max-time", "40", SOURCE_URL]
    for command in (download, remote(download)):
        try:
            result = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, timeout=50)
        except subprocess.TimeoutExpired:
            continue
        if result.returncode == 0 and hashlib.sha256(result.stdout).hexdigest() == SOURCE_SHA256:
            return decode_benchmark(result.stdout)
    raise RuntimeError("Could not download and verify the pinned TunTunnel benchmark on either server")


def decode_benchmark(source):
    match = re.search(rb"^BENCH_ZLIB_B64 = '([A-Za-z0-9+/=]+)'$", source, re.M)
    if match is None:
        raise RuntimeError("The pinned TunTunnel script has no benchmark payload")
    payload = zlib.decompress(base64.b64decode(match[1], validate=True)).decode()
    # Keep upstream transports and scoring. Give the two native profiles
    # independent interfaces/subnets and meter parallel profiles independently.
    replacements = {
        'ifname_a = f"tb-ipip-a"': 'ifname_a = "gkbta" + token[:9]',
        'ifname_b = f"tb-ipip-b" if a is b else f"tb-ipip-a"':
            'ifname_b = "gkbtb" + token[:9]\n            native_a, native_b = gecko_native_pair(a, b)',
        "'10.222.99.1/30'": 'native_a + "/30"',
        "'10.222.99.2/30'": 'native_b + "/30"',
        "'10.222.99.2'": "native_b",
        "node.call('resources_start', names=names)": "node.call('resources_start', names=names, id=p['id'])",
        "node.call('resources_end') for node": "node.call('resources_end', id=p['id']) for node",
        "Foreign Server (Local)": "Foreign Server (SSH)",
        "Iran (paired agent)": "Iran (local)",
    }
    for old, new in replacements.items():
        if old not in payload:
            raise RuntimeError("The benchmark adapter does not match the pinned source")
        payload = payload.replace(old, new)

    namespace = {"__name__": "gecko_tuntunnel_benchmark", "gecko_native_pair": native_pair}
    exec(compile(payload, "tuntunnel-benchmark", "exec"), namespace)
    # Keep downloaded cores in the agent's work directory, including as root.
    agent = namespace["AGENT"].replace('pathlib.Path("/usr/local/bin" if os.geteuid() == 0 else root)', "root")
    before, marker, after = agent.partition("for line in sys.stdin:")
    if not marker:
        raise RuntimeError("The benchmark agent does not match the pinned source")
    namespace["AGENT"] = before + AGENT_LIFETIME + marker + after
    return namespace


allocated_subnets = set()
subnet_lock = threading.Lock()


def native_pair(a, b):
    used = []
    for node in (a, b):
        used.extend(
            ipaddress.IPv4Network(r["dst"], strict=False)
            for r in node.inv["routes"]["-4"] if r.get("dst", "default") != "default"
        )
    # Draw /30 networks from the IPv4 benchmarking range.
    start = int(ipaddress.IPv4Address("198.18.0.0"))
    with subnet_lock:
        for _ in range(128):
            subnet = ipaddress.IPv4Network((start + 4 * secrets.randbelow(32768), 30))
            if subnet not in allocated_subnets and not any(subnet.overlaps(network) for network in used):
                allocated_subnets.add(subnet)
                return tuple(map(str, subnet.hosts()))
    raise RuntimeError("No unused IPv4 /30 is available for the native IPIP benchmark")


def coordinated_benchmark(namespace, remote, privilege, sudo_password):
    class BenchNode(namespace["Node"]):
        def __init__(self, target, command, overrides, password=None):
            self.target = target
            self.overrides = overrides
            self.lock = threading.Lock()
            self.proc = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                         text=True, bufsize=1, start_new_session=True)
            try:
                if password is not None:
                    self.proc.stdin.write(password + "\n")
                    self.proc.stdin.flush()
                self.root = self.call("root")
            except BaseException:
                self.close()
                raise

        def close(self):
            try:
                try:
                    self.proc.stdin.close()
                except OSError:
                    pass
                try:
                    self.proc.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    self.proc.terminate()
                    try:
                        self.proc.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        self.proc.kill()
                        self.proc.wait()
            finally:
                self.proc.stdout.close()

    agent = ["-u", "-c", namespace["AGENT"]]
    namespace["PairedNode"] = lambda _host, _port, _key, overrides: BenchNode(
        "Iran (local)", [sys.executable, *agent], overrides
    )
    namespace["Node"] = lambda _target, overrides: BenchNode(
        "Abroad (SSH)", remote([*privilege, "python3", *agent]), overrides, sudo_password
    )
    path = namespace["check_path"]

    def check_distinct_path(a, b, ar, br):
        if ar["ip"] == br["ip"]:
            raise ValueError("Select different Iran and Abroad addresses")
        return path(a, b, ar, br)

    namespace["check_path"] = check_distinct_path
    report = Path.cwd() / f"tunnel-bench-results-{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(4)}.json"
    sys.argv = ["gecko-find-best-tunnel", "--role", "abroad", "--iran-host", "local",
                "--pair-key", "managed-by-ssh", "--output", str(report)]
    return namespace["main"]()


def main():
    print("\nFind the best tunnel  |  Run from the Iran server")
    address = input("Foreign server IP (Enter to go back): ").strip()
    if not address:
        return 0
    host = str(ipaddress.ip_address(address))
    port = int(input("Foreign SSH port [22]: ").strip() or "22")
    if not 1 <= port <= 65535:
        raise ValueError("SSH port must be between 1 and 65535")
    user = input("Foreign SSH username [root]: ").strip() or "root"
    if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", user):
        raise ValueError("Invalid SSH username")

    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="gkbt-", dir="/tmp") as work:
        control = str(Path(work) / "ssh")
        ssh = ["ssh", "-F", "/dev/null", "-T", "-S", control, "-p", str(port), "-l", user,
               "-o", "StrictHostKeyChecking=ask", "-o", "ConnectTimeout=12",
               "-o", "ConnectionAttempts=1", "-o", "NumberOfPasswordPrompts=1",
               "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=3"]

        def remote(argv):
            # Refuse a new TCP connection if the authenticated master is gone.
            return [*ssh, "-o", "BatchMode=yes", "-o", "ProxyCommand=false", "--", host, shlex.join(argv)]

        def stop_ssh():
            if Path(control).exists():
                try:
                    subprocess.run([*ssh, "-O", "exit", "--", host], stdin=subprocess.DEVNULL,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)
                except (OSError, subprocess.TimeoutExpired):
                    pass

        print("Connecting by SSH. Enter the foreign password if prompted.")
        try:
            subprocess.run([*ssh, "-M", "-f", "-N", "-o", "ControlPersist=120", "--", host], check=True)
            privilege, sudo_password = [], None
            uid = subprocess.check_output(remote(["id", "-u"]), stdin=subprocess.DEVNULL,
                                          text=True, timeout=20).strip()
            if uid != "0":
                privilege = ["sudo", "-n", "--"]
                probe = subprocess.run(remote([*privilege, "id", "-u"]), stdin=subprocess.DEVNULL,
                                       capture_output=True, text=True, timeout=20)
                if probe.returncode or probe.stdout.strip() != "0":
                    sudo_password = getpass.getpass("Foreign sudo password: ")
                    privilege = ["sudo", "-S", "-k", "-p", "", "--"]

            print("Preparing the foreign benchmark host...")
            setup_input = ({"stdin": subprocess.DEVNULL} if sudo_password is None
                           else {"input": sudo_password + "\n"})
            subprocess.run(remote([*privilege, "sh", "-c", REMOTE_SETUP]),
                           **setup_input, text=True, timeout=600, check=True)
            namespace = load_benchmark(remote)
            return coordinated_benchmark(namespace, remote, privilege, sudo_password)
        finally:
            stop_ssh()


def interrupt(_signum, _frame):
    raise KeyboardInterrupt


signal.signal(signal.SIGHUP, interrupt)
signal.signal(signal.SIGTERM, interrupt)
try:
    sys.exit(main())
except (EOFError, KeyboardInterrupt):
    print("\nTunnel benchmark cancelled.", file=sys.stderr)
    sys.exit(130)
except subprocess.CalledProcessError as exc:
    print(f"SSH or foreign setup failed (exit {exc.returncode}). Check SSH access, sudo and package output.",
          file=sys.stderr)
    sys.exit(1)
except subprocess.TimeoutExpired:
    print("Timed out while preparing the tunnel benchmark.", file=sys.stderr)
    sys.exit(1)
except (OSError, RuntimeError, ValueError) as exc:
    print(f"Tunnel benchmark failed: {exc}", file=sys.stderr)
    sys.exit(1)
PY_GECKO_TUNNEL_BENCH
)"
}


# =======================================================
# Unified GECKO WARP selective outbound
# One state and route list for Hysteria2, Reality (Xray or
# sing-box) and XHTTP. Managed only from main menu option 6.
# =======================================================

GECKO_WARP_DEFAULT_PORT="40000"
GECKO_WARP_DIR="/etc/gecko-warp"
GECKO_WARP_ENABLED_FILE="$GECKO_WARP_DIR/enabled"
GECKO_WARP_PORT_FILE="$GECKO_WARP_DIR/proxy-port"
GECKO_WARP_ROUTES_FILE="$GECKO_WARP_DIR/routes.txt"
GECKO_WARP_MODE_FILE="$GECKO_WARP_DIR/mode"
GECKO_EGRESS_PROVIDER_FILE="$GECKO_WARP_DIR/provider"
GECKO_SOCKS_CONFIG="$GECKO_WARP_DIR/socks.json"

gecko_egress_provider() {
  if [[ -f "$GECKO_EGRESS_PROVIDER_FILE" ]] && [[ "$(cat "$GECKO_EGRESS_PROVIDER_FILE")" == socks ]]; then
    echo socks
  else
    echo warp
  fi
}

gecko_egress_proxy_json() {
  if [[ "$(gecko_egress_provider)" == socks ]]; then
    gecko_socks_validate_file "$GECKO_SOCKS_CONFIG" || return 1
    cat "$GECKO_SOCKS_CONFIG"
  else
    jq -n --argjson port "$(gecko_warp_proxy_port)" '{server:"127.0.0.1",port:$port,username:"",password:""}'
  fi
}

gecko_warp_mode() {
  if [[ -f "$GECKO_WARP_MODE_FILE" ]] && [[ "$(cat "$GECKO_WARP_MODE_FILE")" == all ]]; then
    echo all
  else
    echo selective
  fi
}

gecko_warp_is_enabled() {
  [[ -f "$GECKO_WARP_ENABLED_FILE" ]] &&
    [[ -f "$GECKO_WARP_PORT_FILE" ]] &&
    grep -Eq '^[0-9]{1,5}$' "$GECKO_WARP_PORT_FILE"
}

gecko_warp_proxy_port() {
  if gecko_warp_is_enabled; then
    tr -d '[:space:]' <"$GECKO_WARP_PORT_FILE"
  else
    printf '%s\n' "$GECKO_WARP_DEFAULT_PORT"
  fi
}

gecko_warp_prepare_storage() {
  mkdir -p "$GECKO_WARP_DIR"
  if [[ ! -f "$GECKO_WARP_ROUTES_FILE" && -f /etc/hysteria2/warp-routes.txt ]]; then
    cp -a /etc/hysteria2/warp-routes.txt "$GECKO_WARP_ROUTES_FILE"
  fi
}

gecko_warp_detect_proxy_port() {
  for P in 40000 40001 1080 8086 8080; do
    if ss -lntup 2>/dev/null | grep -Eq "127\.0\.0\.1:$P|\[::1\]:$P|0\.0\.0\.0:$P|:$P"; then
      echo "$P"
      return 0
    fi
  done
  echo "$GECKO_WARP_DEFAULT_PORT"
}

install_cloudflare_warp_proxy_fscarmen_gecko() {
  clear
  echo "======================================================="
  echo " Install Cloudflare WARP Proxy - Kharej only"
  echo "======================================================="
  echo "This runs fscarmen/warp installer. In its menu choose:"
  echo "  Install CloudFlare Client and set mode to Proxy"
  echo "  MASQUE (default)"
  echo "  Use free account (default)"
  echo "======================================================="
  [ "$(id -u)" -eq 0 ] || { echo "Please run as root."; return 1; }
  echo
  read -rp "Run fscarmen WARP installer now? [Y/n]: " RUN_WARP_INSTALL
  RUN_WARP_INSTALL="${RUN_WARP_INSTALL:-Y}"
  case "$RUN_WARP_INSTALL" in
    y|Y|yes|YES|Yes)
      bash <(curl -fsSL https://gitlab.com/fscarmen/warp/-/raw/main/menu.sh)
      ;;
    *) echo "Cancelled."; return 0 ;;
  esac
  echo
  echo "After installation, test local proxy with menu option: Test WARP proxy."
}

remove_gecko_warp_block_from_config() {
  local cfg="$1" tmp
  [[ -f "$cfg" ]] || return 0
  tmp="$(mktemp /tmp/gecko-warp-yaml.XXXXXX)" || return 1
  awk '
    /^# BEGIN GECKO WARP (PROXY OUTBOUND|SNI SNIFF)$/ {skip=1; next}
    /^# END GECKO WARP (PROXY OUTBOUND|SNI SNIFF)$/ {skip=0; next}
    !skip {print}
  ' "$cfg" >"$tmp" || { rm -f "$tmp"; return 1; }
  sed -i '${/^$/d;}' "$tmp"
  printf '\n' >>"$tmp"
  install -m 0600 "$tmp" "$cfg"
  rm -f "$tmp"
}

write_default_gecko_warp_routes() {
  local route tmp
  local -a required_routes=(
    'suffix:google.com'
    'suffix:googleapis.com'
    'suffix:gstatic.com'
    'suffix:google-analytics.com'
    'suffix:googleusercontent.com'
    'suffix:generativelanguage.googleapis.com'
    'suffix:ai.google.dev'
    'suffix:bard.google.com'
    'suffix:gemini.google.com'
    'suffix:makersuite.google.com'
    'suffix:aistudio.google.com'
    'suffix:openai.com'
    'suffix:chatgpt.com'
    'suffix:apple.com'
    'suffix:icloud.com'
    'suffix:showip.net'
    'suffix:cdn-apple.com'
    'suffix:labs.google'
    'suffix:antigravity.google'
    'suffix:flow.google'
    'suffix:flow-content.google'
    'suffix:www.googletagmanager.com'
    'suffix:flow.google.com'
    'suffix:accounts.google.com'
    'suffix:aisandbox-pa.googleapis.com'
    'suffix:www.gstatic.com'
    'suffix:fonts.googleapis.com'
    'suffix:fonts.gstatic.com'
    'suffix:lh3.googleusercontent.com'
    'suffix:auditrecording-pa.googleapis.com'
    'suffix:csp.withgoogle.com'
    'suffix:ogads-pa.clients6.google.com'
    'suffix:ogs.google.com'
    'suffix:support.google.com'
    'suffix:netflix.com'
    'suffix:googlevideo.com'
    'suffix:ggpht.com'
    'suffix:withgoogle.com'
  )

  gecko_warp_prepare_storage
  if [[ ! -f "$GECKO_WARP_ROUTES_FILE" ]]; then
    cat >"$GECKO_WARP_ROUTES_FILE" <<'EOF'
suffix:google.com
suffix:googleapis.com
suffix:gstatic.com
suffix:google-analytics.com
suffix:googleusercontent.com
suffix:generativelanguage.googleapis.com
suffix:ai.google.dev
suffix:bard.google.com
suffix:gemini.google.com
suffix:makersuite.google.com
suffix:aistudio.google.com
suffix:openai.com
suffix:chatgpt.com
suffix:apple.com
suffix:icloud.com
suffix:showip.net
suffix:cdn-apple.com
suffix:labs.google
suffix:antigravity.google
suffix:flow.google
suffix:flow-content.google
suffix:www.googletagmanager.com
suffix:flow.google.com
suffix:accounts.google.com
suffix:aisandbox-pa.googleapis.com
suffix:www.gstatic.com
suffix:fonts.googleapis.com
suffix:fonts.gstatic.com
suffix:lh3.googleusercontent.com
suffix:auditrecording-pa.googleapis.com
suffix:csp.withgoogle.com
suffix:ogads-pa.clients6.google.com
suffix:ogs.google.com
suffix:support.google.com
suffix:netflix.com
suffix:googlevideo.com
suffix:ggpht.com
suffix:withgoogle.com
EOF
  fi

  # Upgrade older route files, remove obsolete equivalents and append only
  # genuinely missing entries. Keep one copy of every non-empty rule.
  sed -i '/^keyword:showip$/d;/^geosite:youtube$/d;/^\*\.showip\.net$/d;/^showip\.net$/d;/^suffix:mail\.google\.com$/d;/^suffix:www\.google\.com$/d' \
    "$GECKO_WARP_ROUTES_FILE" 2>/dev/null || true
  for route in "${required_routes[@]}"; do
    grep -qxF "$route" "$GECKO_WARP_ROUTES_FILE" 2>/dev/null ||
      printf '%s\n' "$route" >>"$GECKO_WARP_ROUTES_FILE"
  done
  tmp="$(mktemp /tmp/gecko-warp-routes.XXXXXX)" || return 1
  awk 'NF && !seen[$0]++' "$GECKO_WARP_ROUTES_FILE" >"$tmp" || {
    rm -f "$tmp"
    return 1
  }
  install -m 0600 "$tmp" "$GECKO_WARP_ROUTES_FILE"
  rm -f "$tmp"
}

gecko_warp_domain_sets_json() {
  write_default_gecko_warp_routes
  jq -Rn '
    def trim: gsub("^[[:space:]]+|[[:space:]]+$"; "");
    [inputs
      | split("#")[0] | trim | select(length > 0)
      | if startswith("suffix:") then {kind:"suffix", value:(.[7:] | trim)}
        elif startswith("*.") then {kind:"suffix", value:.[2:]}
        elif startswith("full:") then {kind:"exact", value:(.[5:] | trim)}
        elif startswith("domain:") then {kind:"suffix", value:(.[7:] | trim)}
        else {kind:"exact", value:.}
        end
      | select(.value | test("^[A-Za-z0-9.-]+$"))
    ]
    | {
        exact: ([.[] | select(.kind == "exact") | .value] | unique),
        suffix: ([.[] | select(.kind == "suffix") | .value] | unique)
      }
  ' <"$GECKO_WARP_ROUTES_FILE"
}

# Apply or remove the central selective WARP policy from a sing-box JSON file.
gecko_warp_apply_singbox_json() {
  local config_file="$1" tmp port domains proxy
  [[ -s "$config_file" ]] || return 1
  tmp="$(mktemp /tmp/gecko-warp-singbox.XXXXXX)" || return 1

  if gecko_warp_is_enabled; then
    port="$(gecko_warp_proxy_port)"
    proxy="$(gecko_egress_proxy_json)" || { rm -f "$tmp"; return 1; }
    if [[ "$(gecko_warp_mode)" == all ]]; then
      domains='{"exact":[],"suffix":[]}'
    else
      domains="$(gecko_warp_domain_sets_json)" || { rm -f "$tmp"; return 1; }
    fi
    jq --arg mode "$(gecko_warp_mode)" --argjson proxy "$proxy" --argjson domains "$domains" '
      def clear_proxy_dns:
        if .dns then
          .dns.servers = ((.dns.servers // []) | map(select(.tag != "gecko-egress-local")))
          | if .dns == {servers:[]} then del(.dns) else . end
        else . end;
      clear_proxy_dns |
      .outbounds = ((.outbounds // []) | map(select(.tag != "warp")))
      | .outbounds += [({type:"socks", tag:"warp", server:$proxy.server, server_port:$proxy.port, version:"5"}
        + if ($proxy.server | test("^[0-9]+[.][0-9]+[.][0-9]+[.][0-9]+$") or contains(":")) then {} else {domain_resolver:"gecko-egress-local"} end
        + if $proxy.username != "" then {username:$proxy.username,password:$proxy.password} else {} end)]
      | if any(.outbounds[]; .tag=="warp" and .domain_resolver=="gecko-egress-local") then
          .dns.servers = ((.dns.servers // []) + [{type:"local",tag:"gecko-egress-local"}])
        else . end
      | .route.rules = ((.route.rules // []) | map(select(.outbound != "warp")))
      | if $mode == "all" then
          .route.rules = ([{action:"route", outbound:"warp"}] + .route.rules)
        elif (($domains.exact | length) + ($domains.suffix | length)) > 0 then
          .route.rules += [
            ({action:"route", outbound:"warp"}
             + if ($domains.exact | length) > 0 then {domain:$domains.exact} else {} end
             + if ($domains.suffix | length) > 0 then {domain_suffix:$domains.suffix} else {} end)
          ]
        else . end
    ' "$config_file" >"$tmp"
  else
    jq '
      def clear_proxy_dns:
        if .dns then
          .dns.servers = ((.dns.servers // []) | map(select(.tag != "gecko-egress-local")))
          | if .dns == {servers:[]} then del(.dns) else . end
        else . end;
      clear_proxy_dns |
      .outbounds = ((.outbounds // []) | map(select(.tag != "warp")))
      | .route.rules = ((.route.rules // []) | map(select(.outbound != "warp")))
    ' "$config_file" >"$tmp"
  fi
  local status=$?
  if ((status == 0)); then
    install -m 0600 "$tmp" "$config_file"
  fi
  rm -f "$tmp"
  return "$status"
}

# Apply or remove the same policy from an Xray Reality JSON file.
gecko_warp_apply_xray_json() {
  local config_file="$1" tmp port domains proxy
  [[ -s "$config_file" ]] || return 1
  tmp="$(mktemp /tmp/gecko-warp-xray.XXXXXX)" || return 1

  if gecko_warp_is_enabled; then
    port="$(gecko_warp_proxy_port)"
    proxy="$(gecko_egress_proxy_json)" || { rm -f "$tmp"; return 1; }
    if [[ "$(gecko_warp_mode)" == all ]]; then
      domains='{"exact":[],"suffix":[]}'
    else
      domains="$(gecko_warp_domain_sets_json)" || { rm -f "$tmp"; return 1; }
    fi
    jq --arg mode "$(gecko_warp_mode)" --argjson proxy "$proxy" --argjson domains "$domains" '
      # Hand the sniffed domain, not the client supplied IP, to the WARP proxy.
      # With routeOnly the socks5 outbound dials a raw IP, WARP cannot resolve
      # the name itself, and services like Google AI Studio answer differently
      # than they do for Hysteria2, which always forwards the domain.
      .inbounds = ((.inbounds // []) | map(if .sniffing then .sniffing.routeOnly = false else . end))
      | .outbounds = ((.outbounds // []) | map(select(.tag != "warp")))
      | .outbounds += [{protocol:"socks", tag:"warp", settings:({address:$proxy.server, port:$proxy.port}
        + if $proxy.username != "" then {user:$proxy.username,pass:$proxy.password} else {} end)}]
      | .routing.rules = ((.routing.rules // []) | map(select(.outboundTag != "warp")))
      | (($domains.exact | map("full:" + .)) + ($domains.suffix | map("domain:" + .))) as $xdomains
      | if $mode == "all" then
          .routing.rules = ([{type:"field", network:"tcp,udp", outboundTag:"warp"}] + .routing.rules)
        elif ($xdomains | length) > 0 then
          .routing.rules += [{type:"field", domain:$xdomains, outboundTag:"warp"}]
        else . end
    ' "$config_file" >"$tmp"
  else
    jq '
      .inbounds = ((.inbounds // []) | map(if .sniffing then .sniffing.routeOnly = true else . end))
      | .outbounds = ((.outbounds // []) | map(select(.tag != "warp")))
      | .routing.rules = ((.routing.rules // []) | map(select(.outboundTag != "warp")))
    ' "$config_file" >"$tmp"
  fi
  local status=$?
  if ((status == 0)); then
    install -m 0600 "$tmp" "$config_file"
  fi
  rm -f "$tmp"
  return "$status"
}

build_gecko_warp_acl_rules() {
  if [[ "$(gecko_warp_mode)" == all ]]; then
    echo "    - warp(all)"
    return 0
  fi
  write_default_gecko_warp_routes || return 1
  while IFS= read -r RULE; do
    RULE="$(echo "$RULE" | sed 's/#.*$//' | xargs)"
    [ -z "$RULE" ] && continue
    # Hysteria2 ACL understands domains, wildcards, suffix:, geoip: and
    # geosite:. Translate what it does not know and drop the rest so one
    # unsupported line cannot stop the whole service.
    case "$RULE" in
      domain:*) RULE="suffix:${RULE#domain:}" ;;
      keyword:*)
        echo "    # skipped unsupported rule: $RULE"
        continue
        ;;
    esac
    echo "    - warp($RULE)"
  done < "$GECKO_WARP_ROUTES_FILE"
  echo "    - direct(all)"
}

show_default_gecko_warp_routes() {
  write_default_gecko_warp_routes || return 1
  cat "$GECKO_WARP_ROUTES_FILE"
}

gecko_warp_patch_hysteria() {
  local config="${1:-/etc/hysteria2/server.yaml}" port proxy endpoint
  [[ -f "$config" ]] || return 0
  remove_gecko_warp_block_from_config "$config" || return 1
  gecko_warp_is_enabled || return 0

  if grep -Eq '^[[:space:]]*(outbounds|acl|sniff):[[:space:]]*$' "$config"; then
    echo "Hysteria2 already has a custom top-level outbounds/acl/sniff section; unified WARP cannot merge it safely."
    return 1
  fi
  proxy="$(gecko_egress_proxy_json)" || return 1
  endpoint="$(jq -r '.server | if contains(":") then "["+.+"]" else . end' <<<"$proxy"):$(jq -r .port <<<"$proxy")"
  {
    echo "# BEGIN GECKO WARP SNI SNIFF"
    echo "sniff:"
    echo "  enable: true"
    echo "  timeout: 2s"
    echo "  rewriteDomain: true"
    echo "  tcpPorts: 80,443"
    echo "  udpPorts: 443"
    echo "# END GECKO WARP SNI SNIFF"
    echo
    echo "# BEGIN GECKO WARP PROXY OUTBOUND"
    echo "outbounds:"
    echo "  - name: direct"
    echo "    type: direct"
    echo "  - name: warp"
    echo "    type: socks5"
    echo "    socks5:"
    printf '      addr: %s\n' "$(jq -Rn --arg v "$endpoint" '$v')"
    if [[ "$(jq -r .username <<<"$proxy")" != "" ]]; then
      printf '      username: %s\n' "$(jq -c .username <<<"$proxy")"
      printf '      password: %s\n' "$(jq -c .password <<<"$proxy")"
    fi
    echo "acl:"
    echo "  inline:"
    build_gecko_warp_acl_rules
    echo "# END GECKO WARP PROXY OUTBOUND"
  } >>"$config" && chmod 0600 "$config"
}

gecko_warp_refresh_reality() {
  local stage_dir
  reality_have_instances || return 0
  stage_dir="$(reality_stage_instances)" || return 1
  if ! reality_commit_stage "$stage_dir"; then
    rm -rf "$stage_dir"
    return 1
  fi
  rm -rf "$stage_dir"
}

gecko_warp_refresh_xhttp() {
  local candidate check_log core
  [[ -f "$XHTTP_DIR/config.json" ]] || return 0
  [[ -x "/usr/bin/$XHTTP_SERVICE" ]] || { echo "XHTTP core is missing."; return 1; }
  core="$(xhttp_detect_core 2>/dev/null)" || core="sing-box"
  candidate="$(mktemp --suffix=.json /tmp/xhttp-warp.XXXXXX)" || return 1
  cp -a "$XHTTP_DIR/config.json" "$candidate" || { rm -f "$candidate"; return 1; }
  if [[ "$core" == "xray" ]]; then
    gecko_warp_apply_xray_json "$candidate" || { rm -f "$candidate"; return 1; }
  else
    gecko_warp_apply_singbox_json "$candidate" || { rm -f "$candidate"; return 1; }
  fi
  check_log="$(mktemp /tmp/xhttp-warp-check.XXXXXX)" || { rm -f "$candidate"; return 1; }
  if ! xhttp_check_config "$candidate" >"$check_log" 2>&1; then
    echo "XHTTP rejected the unified WARP configuration:"
    sed $'s/\033\[[0-9;]*m//g' "$check_log"
    rm -f "$candidate" "$check_log"
    return 1
  fi
  rm -f "$check_log"
  if ! xhttp_commit_user_config "$candidate"; then
    rm -f "$candidate"
    return 1
  fi
  rm -f "$candidate"
}

gecko_warp_refresh_all() {
  local failed="false"
  if [[ -f /etc/hysteria2/server.yaml ]]; then
    echo "Applying to Hysteria2..."
    if ! gecko_warp_patch_hysteria || ! systemctl restart hysteria2-gecko.service; then
      echo "Hysteria2 update failed."
      failed="true"
    fi
  fi
  if reality_have_instances; then
    echo "Applying to Reality ($(reality_detect_core 2>/dev/null || echo unknown))..."
    gecko_warp_refresh_reality || { echo "Reality update failed."; failed="true"; }
  fi
  echo "Applying to all XHTTP configs..."
  xhttp_for_each_instance gecko_warp_refresh_xhttp || { echo "XHTTP update failed."; failed="true"; }
  echo "Applying to all AnyTLS configs..."
  anytls_warp_refresh_all || { echo "AnyTLS update failed."; failed="true"; }
  vmess_tcp_refresh_egress || { echo "VMess TCP update failed."; failed="true"; }
  gecko_egress_refresh_mieru || { echo "Mieru update failed."; failed="true"; }
  [[ "$failed" == "false" ]]
}

xhttp_backup_warp_config() {
  local dest="$1/xhttp-configs/${XHTTP_INSTANCE_ID:-default}"
  mkdir -p "$dest" || return 1
  cp -a "$XHTTP_DIR/config.json" "$dest/config.json" || return 1
  systemctl is-active --quiet "$XHTTP_SERVICE" && touch "$dest/was-active"
  return 0
}

xhttp_warp_status_line() {
  printf 'XHTTP %-16s (%s): ' "${XHTTP_INSTANCE_ID:-default}" "$(xhttp_detect_core 2>/dev/null || echo unknown)"
  if jq -e 'any(.outbounds[]?; (.tag // "") == "warp")' "$XHTTP_DIR/config.json" >/dev/null; then
    echo 'warp: enabled'
  else
    echo 'warp: disabled'
  fi
}

xhttp_restore_warp_config() {
  local src="$1/xhttp-configs/${XHTTP_INSTANCE_ID:-default}"
  [[ -f "$src/config.json" ]] || return 0
  cp -a "$src/config.json" "$XHTTP_DIR/config.json" || return 1
  if [[ -f "$src/was-active" ]]; then
    systemctl restart "$XHTTP_SERVICE"
  else
    systemctl stop "$XHTTP_SERVICE"
  fi
}

gecko_warp_backup_all() {
  local backup_dir="$1"
  mkdir -p "$backup_dir"
  [[ -d "$GECKO_WARP_DIR" ]] && cp -a "$GECKO_WARP_DIR" "$backup_dir/gecko-warp"
  [[ -f /etc/hysteria2/server.yaml ]] && cp -a /etc/hysteria2/server.yaml "$backup_dir/hysteria.yaml"
  [[ -f "$REALITY_DIR/config.json" ]] && cp -a "$REALITY_DIR/config.json" "$backup_dir/reality.json"
  [[ ! -f "$MIERU_CONFIG" ]] || cp -a "$MIERU_CONFIG" "$backup_dir/mieru.json" || return 1
  xhttp_for_each_instance xhttp_backup_warp_config "$backup_dir" || return 1
  [[ ! -d "$ANYTLS_INSTANCES_DIR" ]] || cp -a "$ANYTLS_INSTANCES_DIR" "$backup_dir/anytls-instances" || return 1
  if [[ -f "$VMESS_TCP_DIR/meta.json" ]]; then
    cp -a "$VMESS_TCP_DIR" "$backup_dir/vmess-tcp" || return 1
    if systemctl is-active --quiet "$VMESS_TCP_SERVICE"; then touch "$backup_dir/vmess-tcp-active" || return 1; fi
  fi
  return 0
}

gecko_warp_restore_all() {
  local backup_dir="$1"
  rm -rf "$GECKO_WARP_DIR"
  [[ -d "$backup_dir/gecko-warp" ]] && cp -a "$backup_dir/gecko-warp" "$GECKO_WARP_DIR"
  [[ -f "$backup_dir/hysteria.yaml" ]] && cp -a "$backup_dir/hysteria.yaml" /etc/hysteria2/server.yaml
  [[ -f "$backup_dir/reality.json" ]] && cp -a "$backup_dir/reality.json" "$REALITY_DIR/config.json"
  xhttp_for_each_instance xhttp_restore_warp_config "$backup_dir"
  if [[ -d "$backup_dir/vmess-tcp" ]]; then
    rm -rf "$VMESS_TCP_DIR"
    cp -a "$backup_dir/vmess-tcp" "$VMESS_TCP_DIR" || return 1
    if [[ -f "$backup_dir/vmess-tcp-active" ]]; then
      systemctl restart "$VMESS_TCP_SERVICE" || return 1
    else
      systemctl stop "$VMESS_TCP_SERVICE" || return 1
    fi
  fi
  if [[ -f "$backup_dir/mieru.json" ]]; then
    cp -a "$backup_dir/mieru.json" "$MIERU_CONFIG"
    systemctl try-restart "$MIERU_SERVICE" >/dev/null 2>&1 || true
  fi
  if [[ -d "$backup_dir/anytls-instances" ]]; then
    mkdir -p "$ANYTLS_INSTANCES_DIR"
    cp -a "$backup_dir/anytls-instances/." "$ANYTLS_INSTANCES_DIR/"
    local anytls_restore_id
    while read -r anytls_restore_id; do
      systemctl try-restart "$(anytls_unit "$anytls_restore_id")" >/dev/null 2>&1 || true
    done < <(anytls_ids)
  fi
  systemctl restart hysteria2-gecko.service >/dev/null 2>&1 || true
  systemctl restart "$REALITY_SERVICE" >/dev/null 2>&1 || true
}

enable_gecko_real_outbound_via_warp() {
  local detected_port proxy_port backup_dir mode="${1:-selective}"
  [[ "$mode" == selective || "$mode" == all ]] || return 1
  clear
  echo "======================================================="
  echo " Enable unified WARP outbound: $mode"
  echo "======================================================="
  echo "Applies to client traffic in Hysteria2, Reality, XHTTP, AnyTLS and VMess TCP."
  echo "Host system routing (including SSH) is not changed."
  [ "$(id -u)" -eq 0 ] || { echo "Please run as root."; return 1; }
  if [[ "$mode" == all ]]; then
    echo "All client TCP/UDP traffic will use WARP; no DIRECT fallback."
    echo "UDP requires UDP support in the local WARP SOCKS5 proxy."
  else
    echo "Listed sites use WARP; other traffic uses DIRECT."
    show_default_gecko_warp_routes || return 1
  fi
  echo

  detected_port="$(gecko_warp_detect_proxy_port)"
  read -rp "Local WARP SOCKS5 proxy port [$detected_port]: " proxy_port
  proxy_port="${proxy_port:-$detected_port}"
  if ! [[ "$proxy_port" =~ ^[0-9]+$ ]] || ((proxy_port < 1 || proxy_port > 65535)); then
    echo "Invalid proxy port."; return 1
  fi
  WARP_PROXY_ADDR="127.0.0.1:$proxy_port"

  echo
  echo "Testing SOCKS5 proxy at $WARP_PROXY_ADDR ..."
  if command -v curl >/dev/null 2>&1; then
    # Let the SOCKS server resolve the hostname.  Resolving it locally can
    # select an IPv6 address which a WARP proxy running in IPv4 mode cannot use.
    if curl --socks5-hostname "$WARP_PROXY_ADDR" --max-time 12 -fsSL https://www.cloudflare.com/cdn-cgi/trace >/tmp/gecko-warp-trace.txt 2>/tmp/gecko-warp-curl.err; then
      echo "Proxy test OK:"
      grep -E '^(ip|colo|warp)=' /tmp/gecko-warp-trace.txt || true
    else
      echo "WARNING: SOCKS5 proxy test failed."
      echo "You can still enable it, but selected service traffic may fail until WARP Proxy is working."
      [ -s /tmp/gecko-warp-curl.err ] && cat /tmp/gecko-warp-curl.err
      read -rp "Continue anyway? [y/N]: " CONT_WARP
      case "$CONT_WARP" in y|Y|yes|YES|Yes) ;; *) echo "Cancelled."; return 1 ;; esac
    fi
  fi

  backup_dir="$(mktemp -d /tmp/gecko-warp-backup.XXXXXX)" || return 1
  gecko_warp_backup_all "$backup_dir" || { rm -rf "$backup_dir"; return 1; }
  gecko_warp_prepare_storage
  printf '%s\n' warp >"$GECKO_EGRESS_PROVIDER_FILE"
  printf '%s\n' "$mode" >"$GECKO_WARP_MODE_FILE"
  printf '%s\n' "$proxy_port" >"$GECKO_WARP_PORT_FILE"
  touch "$GECKO_WARP_ENABLED_FILE"
  rm -f "$REALITY_DIR/warp-enabled"
  if ! gecko_warp_refresh_all; then
    echo "Unified WARP update failed; restoring every previous configuration."
    gecko_warp_restore_all "$backup_dir"
    rm -rf "$backup_dir"
    return 1
  fi
  rm -rf "$backup_dir"
  echo "Unified WARP enabled successfully: $mode."
  echo "Routes: $GECKO_WARP_ROUTES_FILE"
}

disable_gecko_real_outbound_via_warp() {
  local backup_dir
  clear
  echo "======================================================="
  echo " Disable shared proxy outbound"
  echo "======================================================="
  [ "$(id -u)" -eq 0 ] || { echo "Please run as root."; return 1; }
  backup_dir="$(mktemp -d /tmp/gecko-warp-backup.XXXXXX)" || return 1
  gecko_warp_backup_all "$backup_dir" || { rm -rf "$backup_dir"; return 1; }
  rm -f "$GECKO_WARP_ENABLED_FILE" "$REALITY_DIR/warp-enabled"
  if ! gecko_warp_refresh_all; then
    echo "Could not disable WARP cleanly; restoring every previous configuration."
    gecko_warp_restore_all "$backup_dir"
    rm -rf "$backup_dir"
    return 1
  fi
  rm -rf "$backup_dir"
  echo "Shared proxy outbound disabled (DIRECT). Saved proxy settings and WARP routes were kept."
}

show_gecko_warp_status() {
  clear
  echo "======================================================="
  echo " GECKO WARP Proxy Status"
  echo "======================================================="
  if gecko_warp_is_enabled; then
    echo "Unified state: ENABLED ($(gecko_egress_provider))"
    gecko_egress_proxy_json | jq -r '"SOCKS5 endpoint: \(.server):\(.port)"'
    echo "Routing mode: $(gecko_warp_mode)"
  else
    echo "Unified state: DISABLED"
  fi
  echo
  printf 'Hysteria2: '
  if [[ -f /etc/hysteria2/server.yaml ]]; then
    grep -q 'BEGIN GECKO WARP PROXY OUTBOUND' /etc/hysteria2/server.yaml && echo 'installed - warp: enabled' || echo 'installed - warp: disabled'
  else echo 'not installed'; fi
  printf 'Reality:   '
  if [[ -f "$REALITY_DIR/config.json" ]]; then
    jq -e 'any(.outbounds[]?; (.tag // "") == "warp")' "$REALITY_DIR/config.json" >/dev/null && echo 'installed - warp: enabled' || echo 'installed - warp: disabled'
  else echo 'not installed'; fi
  if [[ -n "$(xhttp_instance_ids)" ]]; then
    xhttp_for_each_instance xhttp_warp_status_line
  else
    echo 'XHTTP: not installed'
  fi
  printf 'VMess TCP: '
  if [[ -f "$VMESS_TCP_DIR/config.json" ]]; then
    jq -e 'any(.outbounds[]?; (.tag // "") == "warp")' "$VMESS_TCP_DIR/config.json" >/dev/null && echo 'warp: enabled' || echo 'warp: disabled'
  else echo 'not installed'; fi
  if [[ -n "$(anytls_ids)" ]]; then
    local anytls_id
    while read -r anytls_id; do
      printf 'AnyTLS %-16s: ' "$anytls_id"
      if jq -e 'any(.outbounds[]?; (.tag // "") == "warp")' "$(anytls_dir "$anytls_id")/config.json" >/dev/null; then
        echo 'warp: enabled'
      else
        echo 'warp: disabled'
      fi
    done < <(anytls_ids)
  else
    echo 'AnyTLS: not installed'
  fi
  echo
  echo "[Selective WARP routes]"
  show_default_gecko_warp_routes || echo "Could not update/read routes: $GECKO_WARP_ROUTES_FILE"
  echo "To apply this list to running services, use WARP menu option 2."
  echo
  echo "[Listening proxy candidates]"
  ss -lntup 2>/dev/null | grep -E ':(40000|40001|1080|8086|8080)\b' || echo "No common local proxy port found."
  echo
  echo "[Cloudflare/WARP related services]"
  systemctl --no-pager --type=service --state=running 2>/dev/null | grep -Ei 'warp|cloudflare|wgcf' || true
  echo
}

test_gecko_warp_proxy() {
  clear
  echo "======================================================="
  echo " Test WARP Local Proxy"
  echo "======================================================="
  DETECTED_PORT="$(gecko_warp_detect_proxy_port)"
  read -rp "Local WARP SOCKS5 proxy port [$DETECTED_PORT]: " WARP_PROXY_PORT
  WARP_PROXY_PORT="${WARP_PROXY_PORT:-$DETECTED_PORT}"
  if ! [[ "$WARP_PROXY_PORT" =~ ^[0-9]+$ ]] || [ "$WARP_PROXY_PORT" -lt 1 ] || [ "$WARP_PROXY_PORT" -gt 65535 ]; then
    echo "Invalid proxy port."
    return 1
  fi
  WARP_PROXY_ADDR="127.0.0.1:$WARP_PROXY_PORT"
  echo
  echo "Direct server trace:"
  curl --max-time 12 -fsSL https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | grep -E '^(ip|colo|warp)=' || echo "Direct trace failed."
  echo
  echo "Via WARP SOCKS5 $WARP_PROXY_ADDR:"
  if ! ss -lntp 2>/dev/null | grep -Eq "(127\\.0\\.0\\.1|\\[::1\\]|0\\.0\\.0\\.0):$WARP_PROXY_PORT\\b"; then
    echo "Nothing is listening on $WARP_PROXY_ADDR."
    echo "Install/start fscarmen in WARP Client Proxy mode, then use its actual SOCKS5 port."
    return 1
  fi

  # socks5-hostname makes the WARP proxy resolve www.cloudflare.com itself.
  # This avoids a false failure when the server's local DNS returns IPv6.
  if curl --socks5-hostname "$WARP_PROXY_ADDR" --max-time 15 -fsS https://www.cloudflare.com/cdn-cgi/trace \
    >/tmp/gecko-warp-trace.txt 2>/tmp/gecko-warp-curl.err; then
    grep -E '^(ip|colo|warp)=' /tmp/gecko-warp-trace.txt || cat /tmp/gecko-warp-trace.txt
  else
    echo "WARP SOCKS5 trace failed. curl reported:"
    cat /tmp/gecko-warp-curl.err
    echo
    echo "Check that fscarmen was installed in WARP Client Proxy mode and that this is its SOCKS5 port."
    return 1
  fi
}

edit_gecko_warp_routes() {
  local backup_dir
  clear
  echo "======================================================="
  echo " Edit SELECTIVE WARP route list"
  echo "======================================================="
  [ "$(id -u)" -eq 0 ] || { echo "Please run as root."; return 1; }
  write_default_gecko_warp_routes
  if gecko_warp_is_enabled; then
    backup_dir="$(mktemp -d /tmp/gecko-warp-backup.XXXXXX)" || return 1
    gecko_warp_backup_all "$backup_dir" || { rm -rf "$backup_dir"; return 1; }
  fi
  echo "Routes file: $GECKO_WARP_ROUTES_FILE"
  echo
  echo "Current routes:"
  echo "-------------------------------------------------------"
  cat "$GECKO_WARP_ROUTES_FILE"
  echo "-------------------------------------------------------"
  echo
  read -rp "Open editor now? [Y/n]: " EDIT_ROUTES
  EDIT_ROUTES="${EDIT_ROUTES:-Y}"
  case "$EDIT_ROUTES" in
    y|Y|yes|YES|Yes)
      "${EDITOR:-nano}" "$GECKO_WARP_ROUTES_FILE"
      ;;
    *) [[ -n "$backup_dir" ]] && rm -rf "$backup_dir"; return 0 ;;
  esac
  echo
  if gecko_warp_is_enabled; then
    echo "Reapplying the shared route list to all installed services..."
    if ! gecko_warp_refresh_all; then
      echo "One or more services rejected the updated route list; restoring all previous configurations."
      gecko_warp_restore_all "$backup_dir"
      rm -rf "$backup_dir"
      return 1
    fi
    rm -rf "$backup_dir"
  else
    echo "The list will be applied to all installed services when unified WARP is enabled."
  fi
}

# Custom SOCKS5 provider for the shared GECKO service egress policy.
# The existing managed tag/markers remain compatible with WARP cleanup.
gecko_socks_validate_file() {
  python3 - "$1" <<'PY_SOCKS_VALIDATE'
import ipaddress, json, re, sys
try:
    with open(sys.argv[1]) as f:
        x = json.load(f)
    host = x['server']
    if not isinstance(host, str) or not host or len(host) > 253:
        raise ValueError('Invalid SOCKS host')
    try:
        ipaddress.ip_address(host)
    except ValueError:
        if not re.fullmatch(r'(?=.{1,253}$)[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?', host):
            raise ValueError('Use an IP or hostname without scheme, credentials or port')
        if any(not label or len(label) > 63 or label.startswith('-') or label.endswith('-') for label in host.split('.')):
            raise ValueError('Invalid hostname')
    if type(x['port']) is not int or not 1 <= x['port'] <= 65535:
        raise ValueError('Invalid SOCKS port')
    for key in ('username', 'password'):
        value = x[key]
        if not isinstance(value, str) or len(value.encode('utf-8')) > 255 or any(ord(c) < 32 or ord(c) == 127 for c in value):
            raise ValueError('SOCKS credentials must be at most 255 bytes without control characters')
    if bool(x['username']) != bool(x['password']):
        raise ValueError('Provide both username and password, or neither')
except (OSError, ValueError, KeyError, TypeError):
    print('Invalid SOCKS configuration: check host, port and credentials.', file=sys.stderr)
    sys.exit(1)
PY_SOCKS_VALIDATE
}

gecko_socks_test_file() {
  gecko_socks_validate_file "$1" || return 1
  # Keep credentials out of process arguments and avoid URL/userinfo escaping.
  python3 - "$1" <<'PY_SOCKS_TEST'
import json, socket, ssl, struct, sys
with open(sys.argv[1]) as f:
    x = json.load(f)
def receive(sock, size):
    data = b''
    while len(data) < size:
        part = sock.recv(size - len(data))
        if not part:
            raise OSError('SOCKS connection closed unexpectedly')
        data += part
    return data
try:
    with socket.create_connection((x['server'], x['port']), timeout=10) as sock:
        method = 2 if x['username'] else 0
        sock.sendall(bytes([5, 1, method]))
        if receive(sock, 2) != bytes([5, method]):
            raise OSError('SOCKS5 authentication method rejected')
        if method == 2:
            user, password = x['username'].encode(), x['password'].encode()
            sock.sendall(bytes([1, len(user)]) + user + bytes([len(password)]) + password)
            if receive(sock, 2) != b'\x01\x00':
                raise OSError('SOCKS5 username/password rejected')
        target = b'www.cloudflare.com'
        sock.sendall(b'\x05\x01\x00\x03' + bytes([len(target)]) + target + struct.pack('!H', 443))
        version, reply, reserved, kind = receive(sock, 4)
        if version != 5 or reply != 0:
            raise OSError(f'SOCKS5 CONNECT failed (code {reply})')
        if kind == 1:
            receive(sock, 4)
        elif kind == 4:
            receive(sock, 16)
        elif kind == 3:
            receive(sock, receive(sock, 1)[0])
        else:
            raise OSError('Invalid SOCKS5 reply address')
        receive(sock, 2)
        with ssl.create_default_context().wrap_socket(sock, server_hostname=target.decode()) as tls:
            tls.sendall(b'GET /cdn-cgi/trace HTTP/1.0\r\nHost: www.cloudflare.com\r\nConnection: close\r\n\r\n')
            response = b''
            while len(response) < 65536:
                part = tls.recv(4096)
                if not part:
                    break
                response += part
            headers, body = response.split(b'\r\n\r\n', 1)
            if headers.split(b'\r\n', 1)[0].split()[1] != b'200':
                raise OSError('HTTPS trace returned a non-200 response')
            trace = body.decode('utf-8', errors='replace').splitlines()
            if not any(line.startswith('ip=') for line in trace):
                raise OSError('HTTPS trace contained no exit IP')
            print('SOCKS5 TCP/HTTPS test passed:')
            for line in trace:
                if line.startswith(('ip=', 'colo=', 'warp=')):
                    print(line)
            print('UDP is not tested; it requires upstream SOCKS5 UDP ASSOCIATE support.')
except (OSError, ValueError, IndexError) as e:
    print(f'SOCKS5 test failed: {e}', file=sys.stderr)
    sys.exit(1)
PY_SOCKS_TEST
}

gecko_socks_enable() (
  umask 077
  local candidate="$1" backup
  [[ "$(id -u)" == 0 ]] || { echo "Run as root."; return 1; }
  gecko_socks_test_file "$candidate" || { echo "Not enabled. Previous routing was kept."; return 1; }
  backup="$(mktemp -d /tmp/gecko-socks-backup.XXXXXX)" || return 1
  trap 'rm -rf "$backup"' EXIT
  gecko_warp_backup_all "$backup" || return 1
  if ! {
    gecko_warp_prepare_storage && chmod 0700 "$GECKO_WARP_DIR" &&
    { [[ "$candidate" == "$GECKO_SOCKS_CONFIG" ]] || install -m 0600 "$candidate" "$GECKO_SOCKS_CONFIG"; } &&
    chmod 0600 "$GECKO_SOCKS_CONFIG" &&
    printf '%s\n' socks >"$GECKO_EGRESS_PROVIDER_FILE" &&
    printf '%s\n' all >"$GECKO_WARP_MODE_FILE" &&
    jq -r .port "$GECKO_SOCKS_CONFIG" >"$GECKO_WARP_PORT_FILE" &&
    touch "$GECKO_WARP_ENABLED_FILE" &&
    rm -f "$REALITY_DIR/warp-enabled" &&
    gecko_warp_refresh_all
  }; then
    echo "SOCKS activation failed; restoring the previous provider and service configs."
    gecko_warp_restore_all "$backup"
    return 1
  fi
  echo "Custom SOCKS5 enabled for all client traffic in Hysteria2, Reality, XHTTP, AnyTLS and Mieru."
  echo "No DIRECT fallback. Host system/SSH routing is unchanged."
)

gecko_socks_configure() (
  umask 077
  local host="" port=1080 username="" password="" old_user="" old_pass="" candidate
  if [[ -f "$GECKO_SOCKS_CONFIG" ]]; then
    host="$(jq -r .server "$GECKO_SOCKS_CONFIG")"; port="$(jq -r .port "$GECKO_SOCKS_CONFIG")"
    old_user="$(jq -r .username "$GECKO_SOCKS_CONFIG")"; old_pass="$(jq -r .password "$GECKO_SOCKS_CONFIG")"
  fi
  read -rp "SOCKS5 server IP/hostname [$host]: " username || return 1
  host="${username:-$host}"; host="${host#[}"; host="${host%]}"
  read -rp "SOCKS5 port [$port]: " username || return 1
  port="${username:-$port}"
  [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((10#$port>0 && 10#$port<65536)) || { echo "Invalid port."; return 1; }
  port=$((10#$port))
  read -rp "Username (blank = no authentication): " username || return 1
  if [[ -n "$username" ]]; then
    read -rsp "Password (blank = keep saved password for same username): " password || return 1; echo
    [[ -n "$password" || "$username" != "$old_user" ]] || password="$old_pass"
  fi
  candidate="$(mktemp /tmp/gecko-socks-settings.XXXXXX)" || return 1
  trap 'rm -f "$candidate"' EXIT
  jq -n --arg host "$host" --argjson port "$port" --arg user "$username" --arg pass "$password" \
    '{server:$host,port:$port,username:$user,password:$pass}' >"$candidate" || return 1
  gecko_socks_validate_file "$candidate" || return 1
  gecko_socks_enable "$candidate"
)

gecko_socks_status() {
  if gecko_warp_is_enabled; then
    echo "Active shared provider: $(gecko_egress_provider); mode: $(gecko_warp_mode)"
  else
    echo "Shared outbound is disabled (DIRECT)."
  fi
  [[ -f "$GECKO_SOCKS_CONFIG" ]] || { echo "No custom SOCKS5 saved."; return 0; }
  jq -r '"Saved SOCKS5: \(.server):\(.port)\nAuthentication: \(if .username=="" then "none" else "configured (hidden)" end)"' "$GECKO_SOCKS_CONFIG"
}

gecko_socks_disable() {
  if ! gecko_warp_is_enabled || [[ "$(gecko_egress_provider)" != socks ]]; then
    echo "Custom SOCKS5 is not active."
    return 0
  fi
  disable_gecko_real_outbound_via_warp
}

gecko_egress_refresh_mieru() (
  [[ -s "$MIERU_CONFIG" ]] || return 0
  local candidate
  candidate="$(mktemp /tmp/gecko-egress-mieru.XXXXXX)" || return 1
  trap 'rm -f "$candidate"' EXIT
  cp -a "$MIERU_CONFIG" "$candidate" && gecko_warp_apply_singbox_json "$candidate" &&
    "$MIERU_BINARY" check -c "$candidate" && install -m 0600 "$candidate" "$MIERU_CONFIG" &&
    systemctl try-restart "$MIERU_SERVICE"
)

gecko_socks_menu() {
  local tool choice
  [[ "$(id -u)" == 0 ]] || { echo "Run as root."; return 1; }
  for tool in jq python3; do command -v "$tool" >/dev/null || { echo "Missing required tool: $tool"; return 1; }; done
  while true; do
    clear
    echo "Custom SOCKS5 Outbound - all client traffic"
    gecko_socks_status
    echo "1) Configure / edit and enable SOCKS5"
    echo "2) Enable saved SOCKS5"
    echo "3) Test saved SOCKS5 and show exit IP"
    echo "4) Show status"
    echo "5) Disable custom SOCKS5 (DIRECT)"
    echo "0) Back"
    echo "Use menu 6 to switch back to WARP; only one shared provider is active."
    read -rp "Choose: " choice
    case "$choice" in
      1) gecko_socks_configure ;;
      2) gecko_socks_enable "$GECKO_SOCKS_CONFIG" ;;
      3) gecko_socks_test_file "$GECKO_SOCKS_CONFIG" ;;
      4) gecko_socks_status ;;
      5) gecko_socks_disable ;;
      0) return ;;
      *) echo "Invalid choice." ;;
    esac
    read -rp "Press Enter to return to menu..."
  done
}


gecko_warp_proxy_menu() {
  while true; do
    clear
    echo "======================================================="
    echo " Unified GECKO WARP Proxy Outbound Menu"
    echo "======================================================="
    echo "Purpose: Client -> Gecko Server -> WARP Proxy -> Internet"
  echo "One route list: Hysteria2 + Reality + XHTTP + AnyTLS."
    echo
    echo " 1) Install Cloudflare WARP Proxy using fscarmen script"
    echo " 2) Enable unified SELECTIVE WARP for all installed services"
    echo " 3) Edit selective WARP route list"
    echo " 4) Disable unified WARP for all installed services"
    echo " 5) Show unified WARP/service status"
    echo " 6) Test local WARP SOCKS5 proxy"
    echo " 7) Enable ALL client traffic through WARP for all installed services"
    echo " Current provider: $(gecko_warp_is_enabled && gecko_egress_provider || echo disabled)"
    echo " Current routing: $(gecko_warp_is_enabled && gecko_warp_mode || echo disabled)"
    echo " 0) Back"
    echo "======================================================="
    read -rp "Choose: " WARP_CHOICE
    case "$WARP_CHOICE" in
      1) install_cloudflare_warp_proxy_fscarmen_gecko; read -rp "Press Enter to return to WARP menu..." ;;
      2) enable_gecko_real_outbound_via_warp; read -rp "Press Enter to return to WARP menu..." ;;
      3) edit_gecko_warp_routes; read -rp "Press Enter to return to WARP menu..." ;;
      4) disable_gecko_real_outbound_via_warp; read -rp "Press Enter to return to WARP menu..." ;;
      5) show_gecko_warp_status; read -rp "Press Enter to return to WARP menu..." ;;
      6) test_gecko_warp_proxy; read -rp "Press Enter to return to WARP menu..." ;;
      7) enable_gecko_real_outbound_via_warp all; read -rp "Press Enter to return to WARP menu..." ;;
      0) return ;;
      *) echo "Invalid choice."; sleep 1 ;;
    esac
  done
}



# =======================================================
# Hysteria2 Gecko Port Hop - Kharej only
# =======================================================
urlencode_hy2_porthop() {
  python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

extract_hy2_server_config_values_porthop() {
  python3 <<'PY'
import os, re, sys, subprocess

files = [
    "/etc/hysteria2-gecko-main/server.yaml",
    "/etc/hysteria2/server.yaml",
    "/etc/hysteria2-gecko-tunnel-server/server.yaml",
]
cfg = next((p for p in files if os.path.exists(p)), "")
if not cfg:
    raise SystemExit(1)

text = open(cfg, encoding="utf-8", errors="ignore").read()

def sh(s):
    return "'" + str(s).replace("'", "'\"'\"'") + "'"

def clean(v):
    v = (v or "").strip()
    if "#" in v:
        v = v.split("#", 1)[0].strip()
    if len(v) >= 2 and ((v[0] == v[-1] == '"') or (v[0] == v[-1] == "'")):
        v = v[1:-1]
    return v.strip()

def top_value(key):
    m = re.search(r'(?m)^\s*' + re.escape(key) + r'\s*:\s*(.+?)\s*$', text)
    return clean(m.group(1)) if m else ""

listen = top_value("listen")
port = ""
m = re.search(r':\s*(\d+)', listen)
if m:
    port = m.group(1)

# Auth password: prefer password inside auth block; fallback to first password in file
auth = ""
m = re.search(r'(?ms)^\s*auth\s*:\s*\n(?P<body>.*?)(?=^\S|\Z)', text)
if m:
    mm = re.search(r'(?m)^\s+password\s*:\s*(.+?)\s*$', m.group("body"))
    if mm:
        auth = clean(mm.group(1))

all_passwords = [clean(x) for x in re.findall(r'(?m)^\s*password\s*:\s*(.+?)\s*$', text)]
if not auth and all_passwords:
    auth = all_passwords[0]

# Gecko obfs password:
# 1) Prefer password in obfs/gecko area before quic/masquerade/etc.
obfs = ""
m = re.search(r'(?ms)^\s*obfs\s*:\s*\n(?P<body>.*?)(?=^(?:quic|bandwidth|ignoreClientBandwidth|disableUDP|masquerade|tls|auth|listen)\s*:|\Z)', text)
if m:
    body = m.group("body")
    # password may be under gecko/password or directly under obfs in some builds
    mm = re.search(r'(?m)^\s*password\s*:\s*(.+?)\s*$', body)
    if mm:
        obfs = clean(mm.group(1))

# 2) If there are two password keys, usually auth is first and obfs is second
if not obfs and len(all_passwords) >= 2:
    obfs = all_passwords[1]

# 3) Some files may include obfs-password in comments/link text
if not obfs:
    mm = re.search(r'obfs-password=([^&#\s]+)', text)
    if mm:
        import urllib.parse
        obfs = urllib.parse.unquote(mm.group(1))

# SNI:
sni = ""
m = re.search(r'(?ms)^\s*tls\s*:\s*\n(?P<body>.*?)(?=^(?:auth|obfs|quic|bandwidth|masquerade|listen)\s*:|\Z)', text)
if m:
    mm = re.search(r'(?m)^\s*sni\s*:\s*(.+?)\s*$', m.group("body"))
    if mm:
        sni = clean(mm.group(1))

# If sni not explicitly in yaml, try reading CN from cert file
if not sni:
    for cert in ["/etc/hysteria2-gecko-main/server.crt", "/etc/hysteria2/server.crt", "/etc/hysteria2-gecko-tunnel-server/server.crt"]:
        if os.path.exists(cert):
            try:
                out = subprocess.check_output(["openssl", "x509", "-noout", "-subject", "-in", cert], text=True, stderr=subprocess.DEVNULL)
                mm = re.search(r'CN\s*=\s*([^,\n/]+)', out)
                if mm:
                    sni = clean(mm.group(1))
                    break
            except Exception:
                pass

print("PH_CONFIG_FILE=" + sh(cfg))
print("PH_MAIN_PORT=" + sh(port))
print("PH_AUTH=" + sh(auth))
print("PH_OBFS_PASS=" + sh(obfs))
print("PH_SNI=" + sh(sni))
PY
}

extract_hy2_link_values_porthop() {
  python3 <<'PY'
import os, re, urllib.parse, sys

files = [
    "/etc/hysteria2-gecko-main/direct-client-link.txt",
    "/etc/hysteria2/client-link.txt",
    "/etc/hysteria2-gecko-main/server-info.txt",
    "/etc/hysteria2-gecko-main/relay-info.txt",
    "/etc/hysteria2-gecko-tunnel-server/tunnel-server-info.txt",
    "/etc/hysteria2-gecko-tunnel-server/tunnel-link.txt",
    "/etc/hysteria2-gecko-porthop/mport-link.txt",
    "/etc/hysteria2-gecko-porthop/info.txt",
]

def sh(s):
    return "'" + str(s).replace("'", "'\"'\"'") + "'"

def clean(s):
    s = (s or "").strip()
    if len(s) >= 2 and ((s[0] == s[-1] == '"') or (s[0] == s[-1] == "'")):
        s = s[1:-1]
    return s.strip()

combined = ""
for p in files:
    if os.path.exists(p):
        combined += "\n" + open(p, encoding="utf-8", errors="ignore").read()

link = ""
m = re.search(r'hy2://[^\s]+', combined)
if m:
    link = m.group(0).strip()

if link:
    try:
        rest = link[len("hy2://"):]
        before, after = rest.split("?", 1)
        auth, hostport = before.split("@", 1)
        auth = urllib.parse.unquote(auth)
        if "#" in after:
            query, remark = after.split("#", 1)
            remark = urllib.parse.unquote(remark)
        else:
            query, remark = after, ""
        qs = urllib.parse.parse_qs(query)
        server, port = hostport.rsplit(":", 1)
        # if port is a range in a previous mport link, main port is still before ? not mport; keep as-is if numeric only
        print("PH_SERVER=" + sh(server))
        print("PH_MAIN_PORT=" + sh(port))
        print("PH_AUTH=" + sh(auth))
        print("PH_SNI=" + sh(qs.get("sni", [""])[0]))
        print("PH_OBFS_PASS=" + sh(qs.get("obfs-password", [""])[0]))
        print("PH_REMARK=" + sh(remark or "HY2"))
        raise SystemExit(0)
    except Exception:
        pass

# Fallback: parse server-info style labels
labels = {
    "PH_SERVER": [r'Kharej Server IP:\s*(\S+)', r'Outside Server IP:\s*(\S+)', r'Server IP:\s*(\S+)'],
    "PH_MAIN_PORT": [r'Hysteria UDP Port:\s*(\d+)', r'Main Hysteria Port:\s*(\d+)'],
    "PH_AUTH": [r'Auth Password:\s*(\S+)'],
    "PH_OBFS_PASS": [r'Gecko Obfs Password:\s*(\S+)', r'Obfs Password:\s*(\S+)', r'Gecko Password:\s*(\S+)'],
    "PH_SNI": [r'SNI:\s*(\S+)'],
    "PH_REMARK": [r'Remark:\s*(.+)'],
}
found = {}
for k, pats in labels.items():
    for pat in pats:
        mm = re.search(pat, combined)
        if mm:
            found[k] = clean(mm.group(1))
            break

if not found:
    raise SystemExit(1)

for k in ["PH_SERVER", "PH_MAIN_PORT", "PH_AUTH", "PH_SNI", "PH_OBFS_PASS", "PH_REMARK"]:
    print(k + "=" + sh(found.get(k, "")))
PY
}

detect_hy2_gecko_values_porthop() {
  PH_CONFIG_FILE=""; PH_SERVER=""; PH_MAIN_PORT=""; PH_AUTH=""; PH_OBFS_PASS=""; PH_SNI=""; PH_REMARK="HY2"
  if extract_hy2_server_config_values_porthop >/tmp/hy2_porthop_cfg.env 2>/dev/null; then . /tmp/hy2_porthop_cfg.env; fi
  if extract_hy2_link_values_porthop >/tmp/hy2_porthop_link.env 2>/dev/null; then . /tmp/hy2_porthop_link.env; fi
  [ -n "$PH_SERVER" ] || PH_SERVER="$(curl -4fsSL --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I | awk '{print $1}')"
  [ -n "$PH_SNI" ] || PH_SNI="www.google.com"
  [ -n "$PH_REMARK" ] || PH_REMARK="HY2"
  export PH_CONFIG_FILE PH_SERVER PH_MAIN_PORT PH_AUTH PH_OBFS_PASS PH_SNI PH_REMARK
}

validate_port_hop_values() {
  [ -n "$PH_MAIN_PORT" ] && [[ "$PH_MAIN_PORT" =~ ^[0-9]+$ ]] || { echo "Could not detect Main Hysteria Port."; return 1; }
  [ -n "$PH_AUTH" ] || { echo "Could not detect Auth password."; return 1; }
  [ -n "$PH_OBFS_PASS" ] || { echo "Could not detect Gecko obfs password."; return 1; }
  [ -n "$PH_SNI" ] || { echo "Could not detect SNI."; return 1; }
}

make_gecko_mport_link_porthop() {
  EN_AUTH="$(urlencode_hy2_porthop "$PH_AUTH")"; EN_SNI="$(urlencode_hy2_porthop "$PH_SNI")"; EN_OBFS="$(urlencode_hy2_porthop "$PH_OBFS_PASS")"; EN_REMARK="$(urlencode_hy2_porthop "$PH_REMARK")"
  echo "hy2://$EN_AUTH@$PH_SERVER:$PH_MAIN_PORT?sni=$EN_SNI&insecure=1&allowInsecure=1&obfs=gecko&obfs-password=$EN_OBFS&mport=$PH_HOP_START-$PH_HOP_END#$EN_REMARK"
}

enable_hysteria2_gecko_port_hop() {
  clear
  echo "======================================================="
  echo " Enable Hysteria2 Gecko Port Hop - Kharej only"
  echo "======================================================="
  echo "This is NOT tunnel/relay mode. It redirects UDP hop range to main local Hysteria port."
  echo "======================================================="
  [ "$(id -u)" -eq 0 ] || { echo "Please run as root."; return 1; }
  detect_hy2_gecko_values_porthop
  if ! validate_port_hop_values; then
    echo
    echo "Auto-detection was incomplete. Please enter only missing values."
    [ -n "$PH_MAIN_PORT" ] || read -rp "Main Hysteria Port: " PH_MAIN_PORT
    [ -n "$PH_AUTH" ] || read -rp "Auth password: " PH_AUTH
    [ -n "$PH_OBFS_PASS" ] || read -rp "Gecko obfs password: " PH_OBFS_PASS
    [ -n "$PH_SNI" ] || read -rp "SNI [www.google.com]: " PH_SNI
    PH_SNI="${PH_SNI:-www.google.com}"
    validate_port_hop_values || { echo "Required values are still missing."; return 1; }
  fi
  echo "Detected: Server=$PH_SERVER MainPort=$PH_MAIN_PORT Obfs=gecko SNI=$PH_SNI Remark=$PH_REMARK"
  read -rp "Hop range start [30000]: " PH_HOP_START; PH_HOP_START="${PH_HOP_START:-30000}"
  read -rp "Hop range end [45000]: " PH_HOP_END; PH_HOP_END="${PH_HOP_END:-45000}"
  if ! [[ "$PH_HOP_START" =~ ^[0-9]+$ ]] || ! [[ "$PH_HOP_END" =~ ^[0-9]+$ ]] || [ "$PH_HOP_START" -lt 1 ] || [ "$PH_HOP_END" -gt 65535 ] || [ "$PH_HOP_START" -gt "$PH_HOP_END" ]; then echo "Invalid port range."; return 1; fi
  if [ "$PH_MAIN_PORT" -ge "$PH_HOP_START" ] && [ "$PH_MAIN_PORT" -le "$PH_HOP_END" ]; then echo "Main port must not be inside hop range."; return 1; fi
  command -v nft >/dev/null 2>&1 || { apt update -y && apt install -y nftables curl python3 ca-certificates; }
  mkdir -p /etc/nftables.d /etc/hysteria2-gecko-porthop
  cat > /etc/hysteria2-gecko-porthop/porthop.env <<EOF
PH_MAIN_PORT="$PH_MAIN_PORT"
PH_HOP_START="$PH_HOP_START"
PH_HOP_END="$PH_HOP_END"
PH_SERVER="$PH_SERVER"
PH_SNI="$PH_SNI"
PH_REMARK="$PH_REMARK"
EOF
  cat > /etc/nftables.d/hy2-gecko-porthop.nft <<EOF
table inet hy2_gecko_porthop {
  chain prerouting {
    type nat hook prerouting priority dstnat; policy accept;
    udp dport $PH_HOP_START-$PH_HOP_END redirect to :$PH_MAIN_PORT
  }
}
EOF
  cat > /usr/local/sbin/hy2-gecko-porthop-apply.sh <<'EOF'
#!/usr/bin/env bash
set -e
nft delete table inet hy2_gecko_porthop >/dev/null 2>&1 || true
nft -f /etc/nftables.d/hy2-gecko-porthop.nft
EOF
  chmod +x /usr/local/sbin/hy2-gecko-porthop-apply.sh
  cat > /usr/local/sbin/hy2-gecko-porthop-remove.sh <<'EOF'
#!/usr/bin/env bash
set +e
nft delete table inet hy2_gecko_porthop >/dev/null 2>&1 || true
EOF
  chmod +x /usr/local/sbin/hy2-gecko-porthop-remove.sh
  cat > /etc/systemd/system/hysteria2-gecko-porthop.service <<'EOF'
[Unit]
Description=Hysteria2 Gecko Port Hop NFT Redirect
After=network-online.target nftables.service
Wants=network-online.target nftables.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/hy2-gecko-porthop-apply.sh
ExecStop=/usr/local/sbin/hy2-gecko-porthop-remove.sh

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable --now nftables >/dev/null 2>&1 || true
  if [ -f /etc/nftables.conf ] && ! grep -q 'include "/etc/nftables.d/\*.nft"' /etc/nftables.conf; then cp -a /etc/nftables.conf "/etc/nftables.conf.bak.$(date +%Y%m%d-%H%M%S)" || true; printf '\ninclude "/etc/nftables.d/*.nft"\n' >> /etc/nftables.conf; fi
  systemctl daemon-reload; systemctl enable --now hysteria2-gecko-porthop.service; systemctl restart hysteria2-gecko-porthop.service
  if command -v ufw >/dev/null 2>&1; then ufw allow "$PH_MAIN_PORT/udp" >/dev/null 2>&1 || true; ufw allow "$PH_HOP_START:$PH_HOP_END/udp" >/dev/null 2>&1 || true; fi
  PH_LINK="$(make_gecko_mport_link_porthop)"
  echo "$PH_LINK" > /etc/hysteria2-gecko-porthop/mport-link.txt
  cat > /etc/hysteria2-gecko-porthop/info.txt <<EOF
Main Hysteria Port: $PH_MAIN_PORT
Hop Range: $PH_HOP_START-$PH_HOP_END
Server IP: $PH_SERVER
SNI: $PH_SNI
Remark: $PH_REMARK
Obfs: gecko
NFT Config: /etc/nftables.d/hy2-gecko-porthop.nft

mport Link:
$PH_LINK
EOF
  echo; echo "======================================================="; echo "Gecko Port Hop enabled."; echo "UDP $PH_HOP_START-$PH_HOP_END -> local UDP $PH_MAIN_PORT"; echo; echo "mport Link:"; echo "$PH_LINK"; echo "======================================================="
}

disable_hysteria2_gecko_port_hop() {
  clear; echo "Disabling Hysteria2 Gecko Port Hop..."
  systemctl disable --now hysteria2-gecko-porthop.service >/dev/null 2>&1 || true
  [ -x /usr/local/sbin/hy2-gecko-porthop-remove.sh ] && /usr/local/sbin/hy2-gecko-porthop-remove.sh >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/hysteria2-gecko-porthop.service /usr/local/sbin/hy2-gecko-porthop-apply.sh /usr/local/sbin/hy2-gecko-porthop-remove.sh /etc/nftables.d/hy2-gecko-porthop.nft
  rm -rf /etc/hysteria2-gecko-porthop
  systemctl daemon-reload
  echo "Gecko Port Hop disabled."
}

show_hysteria2_gecko_port_hop() {
  clear; echo "======================================================="; echo " Hysteria2 Gecko Port Hop Status"; echo "======================================================="
  systemctl status hysteria2-gecko-porthop.service --no-pager 2>/dev/null || echo "hysteria2-gecko-porthop.service not installed."
  echo; echo "[NFT rules]"; nft list table inet hy2_gecko_porthop 2>/dev/null || echo "No hy2_gecko_porthop nft table."
  echo; echo "[Saved info]"; [ -f /etc/hysteria2-gecko-porthop/info.txt ] && cat /etc/hysteria2-gecko-porthop/info.txt || echo "No saved info."
}

generate_hysteria2_gecko_mport_link() {
  clear; echo "======================================================="; echo " Generate Hysteria2 Gecko mport Link"; echo "======================================================="
  detect_hy2_gecko_values_porthop
  if ! validate_port_hop_values; then
    echo
    echo "Auto-detection was incomplete. Please enter only missing values."
    [ -n "$PH_MAIN_PORT" ] || read -rp "Main Hysteria Port: " PH_MAIN_PORT
    [ -n "$PH_AUTH" ] || read -rp "Auth password: " PH_AUTH
    [ -n "$PH_OBFS_PASS" ] || read -rp "Gecko obfs password: " PH_OBFS_PASS
    [ -n "$PH_SNI" ] || read -rp "SNI [www.google.com]: " PH_SNI
    PH_SNI="${PH_SNI:-www.google.com}"
    validate_port_hop_values || return 1
  fi
  if [ -f /etc/hysteria2-gecko-porthop/porthop.env ]; then . /etc/hysteria2-gecko-porthop/porthop.env; else read -rp "Hop range start [30000]: " PH_HOP_START; PH_HOP_START="${PH_HOP_START:-30000}"; read -rp "Hop range end [45000]: " PH_HOP_END; PH_HOP_END="${PH_HOP_END:-45000}"; fi
  PH_LINK="$(make_gecko_mport_link_porthop)"
  echo "$PH_LINK"
  mkdir -p /etc/hysteria2-gecko-porthop; echo "$PH_LINK" > /etc/hysteria2-gecko-porthop/mport-link.txt
}

hysteria2_gecko_porthop_menu() {
  while true; do
    clear
    echo "======================================================="
    echo " Hysteria2 Gecko Port Hop Menu - Kharej only"
    echo "======================================================="
    echo " 1) Enable Gecko Port Hop"
    echo " 2) Disable Gecko Port Hop"
    echo " 3) Show Port Hop Rules/Status"
    echo " 4) Generate Gecko mport Link"
    echo " 0) Back"
    echo "======================================================="
    echo "Auto-detects Main Port/Auth/Gecko Password/SNI/Remark. Only asks for Hop Range."
    echo "======================================================="
    read -rp "Choose: " PH_CHOICE
    case "$PH_CHOICE" in
      1) enable_hysteria2_gecko_port_hop; read -rp "Press Enter to return to Port Hop menu..." ;;
      2) disable_hysteria2_gecko_port_hop; read -rp "Press Enter to return to Port Hop menu..." ;;
      3) show_hysteria2_gecko_port_hop; read -rp "Press Enter to return to Port Hop menu..." ;;
      4) generate_hysteria2_gecko_mport_link; read -rp "Press Enter to return to Port Hop menu..." ;;
      0) return ;;
      *) echo "Invalid choice."; sleep 1 ;;
    esac
  done
}


patch_existing_gecko_quic_keepalive() {
  clear
  echo "======================================================="
  echo " Patch Existing GECKO/Hysteria QUIC KeepAlive"
  echo "======================================================="
  echo "This updates existing local config files:"
  echo "  maxIdleTimeout: 60s"
  echo "  keepAlivePeriod: 10s"
  echo "======================================================="
  [ "$(id -u)" -eq 0 ] || { echo "Please run as root."; return 1; }

  python3 <<'PY'
from pathlib import Path
import re, shutil, datetime

paths = [
    Path("/etc/hysteria2/server.yaml"),
    Path("/etc/hysteria2-gecko-main/server.yaml"),
    Path("/etc/hysteria2-gecko-app-relay-client/client.yaml"),
    Path("/etc/hysteria2-gecko-app-relay/outer-server/server.yaml"),
    Path("/etc/hysteria2-gecko-app-relay/real-gecko/server.yaml"),
]
ts = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
changed = []

def ensure_quic(text: str) -> str:
    if re.search(r'(?m)^quic:\s*$', text):
        text = re.sub(r'(?m)^(\s*)maxIdleTimeout:\s*\S+\s*$', r'\1maxIdleTimeout: 60s', text)
        if not re.search(r'(?m)^\s*maxIdleTimeout:\s*', text):
            text = re.sub(r'(?m)^quic:\s*$', 'quic:\n  maxIdleTimeout: 60s', text, count=1)
        if not re.search(r'(?m)^\s*keepAlivePeriod:\s*', text):
            text = re.sub(r'(?m)^(\s*maxIdleTimeout:\s*60s\s*)$', r'\1\n  keepAlivePeriod: 10s', text, count=1)
    else:
        text = text.rstrip() + "\n\nquic:\n  maxIdleTimeout: 60s\n  keepAlivePeriod: 10s\n"
    return text

for p in paths:
    if not p.exists():
        continue
    old = p.read_text(encoding="utf-8", errors="ignore")
    new = ensure_quic(old)
    if new != old:
        backup = p.with_suffix(p.suffix + f".bak-quic-{ts}")
        shutil.copy2(p, backup)
        p.write_text(new, encoding="utf-8")
        changed.append((str(p), str(backup)))

if changed:
    print("Updated config files:")
    for p, b in changed:
        print(f"  {p}")
        print(f"    backup: {b}")
else:
    print("No changes needed or no known GECKO/Hysteria config found.")
PY

  echo
  echo "Restarting known services if present..."
  for SVC in hysteria2-gecko hysteria2 hysteria2-gecko-app-relay-client hysteria2-gecko-app-relay-server hysteria2-gecko-real; do
    if systemctl list-unit-files 2>/dev/null | grep -q "^${SVC}.service"; then
      systemctl restart "$SVC" 2>/dev/null || true
    fi
  done

  echo
  echo "Current service status:"
  systemctl --no-pager --type=service | grep -Ei 'hysteria|gecko' || true
}


# ---- Mieru protocol manager ----
MIERU_DIR="/etc/mieru"
MIERU_CONFIG="$MIERU_DIR/config.json"
MIERU_META="$MIERU_DIR/meta.json"
MIERU_CLIENT_DIR="$MIERU_DIR/clients"
MIERU_BINARY="/usr/bin/MI"
MIERU_SERVICE="MI.service"
MIERU_OFFICIAL_TRAFFIC_PATTERN="GgQIARAK"

mieru_installed() {
  [[ -x "$MIERU_BINARY" && -s "$MIERU_CONFIG" && -f "/etc/systemd/system/$MIERU_SERVICE" ]]
}

# Mieru only needs normal OS tools. Do not call the upstream check_dep here:
# it installs Python modules with pip and fails on PEP 668 protected systems.
mieru_check_dependencies() {
  local command_name missing="false"
  local required_commands=(curl jq tar sha256sum find sort awk grep base64 install systemctl ss)
  for command_name in "${required_commands[@]}"; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
      missing="true"
      break
    fi
  done
  [[ "$missing" == "false" ]] && return 0

  echo "Installing Mieru system dependencies (Python/pip is not used)..."
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y \
      ca-certificates coreutils curl findutils gawk grep iproute2 jq tar
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y ca-certificates coreutils curl findutils gawk grep iproute jq tar
  elif command -v yum >/dev/null 2>&1; then
    yum install -y ca-certificates coreutils curl findutils gawk grep iproute jq tar
  else
    echo "Unsupported package manager. Install curl, jq, tar, coreutils, findutils and iproute2 manually."
    return 1
  fi

  for command_name in "${required_commands[@]}"; do
    command -v "$command_name" >/dev/null 2>&1 || {
      echo "Required command is still missing: $command_name"
      return 1
    }
  done
}

mieru_traffic_pattern_valid() {
  local value="$1"
  [[ -z "$value" ]] && return 0
  [[ "$value" =~ ^[A-Za-z0-9+/]+={0,2}$ ]] || return 1
  printf '%s' "$value" | base64 -d >/dev/null 2>&1
}

mieru_prompt_multiplexing() {
  local current="${1:-MULTIPLEXING_LOW}" choice
  echo "Multiplexing:"
  echo " 1) LOW (recommended)"
  echo " 2) DEFAULT"
  echo " 3) OFF"
  echo " 4) MIDDLE"
  echo " 5) HIGH"
  read -rp "Choose [1-5] (Enter keeps $current): " choice
  case "${choice:-keep}" in
    keep) MIERU_SELECTED_MULTIPLEXING="$current" ;;
    1) MIERU_SELECTED_MULTIPLEXING="MULTIPLEXING_LOW" ;;
    2) MIERU_SELECTED_MULTIPLEXING="MULTIPLEXING_DEFAULT" ;;
    3) MIERU_SELECTED_MULTIPLEXING="MULTIPLEXING_OFF" ;;
    4) MIERU_SELECTED_MULTIPLEXING="MULTIPLEXING_MIDDLE" ;;
    5) MIERU_SELECTED_MULTIPLEXING="MULTIPLEXING_HIGH" ;;
    *) echo "Invalid Multiplexing choice."; return 1 ;;
  esac
}

mieru_prompt_traffic_pattern() {
  local current="${1:-}" choice custom current_label
  if [[ -z "$current" ]]; then
    current_label="core default"
  elif [[ "$current" == "$MIERU_OFFICIAL_TRAFFIC_PATTERN" ]]; then
    current_label="official example"
  else
    current_label="custom"
  fi
  echo "Traffic Pattern (applied to the server and generated clients):"
  echo " 1) Core default / no custom pattern (recommended)"
  echo " 2) Official sing-box-extended example"
  echo " 3) Custom encoded Base64 pattern"
  read -rp "Choose [1-3] (Enter keeps $current_label): " choice
  case "${choice:-keep}" in
    keep) MIERU_SELECTED_TRAFFIC_PATTERN="$current" ;;
    1) MIERU_SELECTED_TRAFFIC_PATTERN="" ;;
    2) MIERU_SELECTED_TRAFFIC_PATTERN="$MIERU_OFFICIAL_TRAFFIC_PATTERN" ;;
    3)
      read -rp "Encoded Traffic Pattern Base64: " custom
      mieru_traffic_pattern_valid "$custom" || { echo "Invalid Base64 Traffic Pattern."; return 1; }
      MIERU_SELECTED_TRAFFIC_PATTERN="$custom"
      ;;
    *) echo "Invalid Traffic Pattern choice."; return 1 ;;
  esac
}

mieru_port_spec_valid() {
  local spec="$1" first last
  if [[ "$spec" =~ ^([0-9]{1,5})$ ]]; then
    ((10#${BASH_REMATCH[1]} >= 1 && 10#${BASH_REMATCH[1]} <= 65535))
  elif [[ "$spec" =~ ^([0-9]{1,5})-([0-9]{1,5})$ ]]; then
    first=$((10#${BASH_REMATCH[1]})); last=$((10#${BASH_REMATCH[2]}))
    ((first >= 1 && last <= 65535 && first < last && last - first <= 1000))
  else
    return 1
  fi
}

mieru_first_port() { printf '%s\n' "${1%%-*}"; }

mieru_port_busy() {
  local spec="$1" transport="$2" first last port ss_flag
  first="${spec%%-*}"; last="${spec#*-}"
  [[ "$last" == "$spec" ]] && last="$first"
  [[ "$transport" == "TCP" ]] && ss_flag="-lnt" || ss_flag="-lnu"
  for ((port=first; port<=last; port++)); do
    if ss -H "$ss_flag" 2>/dev/null | awk '{print $4}' | grep -Eq "(^|:)$port$"; then
      return 0
    fi
  done
  return 1
}

mieru_csf_port() {
  local action="$1" transport="$2" spec="$3" key csf_spec
  [[ -f /etc/csf/csf.conf ]] || return 0
  key="${transport^^}_IN"; csf_spec="${spec/-/:}"
  case "$action" in
    add) csf_port_exists_in_conf "$key" "$csf_spec" || csf_add_port_to_conf "$key" "$csf_spec" ;;
    remove) csf_port_exists_in_conf "$key" "$csf_spec" && csf_remove_port_from_conf "$key" "$csf_spec" || true ;;
  esac
  command -v csf >/dev/null 2>&1 && csf -r >/dev/null 2>&1 || true
}

mieru_write_server_config() {
  local transport="$1" spec="$2" users_json="$3" traffic_pattern="${4:-}" first tmp
  first="$(mieru_first_port "$spec")"; tmp="$(mktemp /tmp/mieru-server.XXXXXX)" || return 1
  if [[ "$spec" == *-* ]]; then
    jq -n --arg transport "$transport" --argjson port "$first" --arg range "$spec" --argjson users "$users_json" --arg pattern "$traffic_pattern" '
      {log:{level:"error"},inbounds:[{type:"mieru",tag:"mieru-in",listen:"::",listen_port:$port,listen_ports:[$range],transport:$transport,users:$users}],outbounds:[{type:"direct",tag:"direct"}],route:{final:"direct"}}
      | if $pattern == "" then . else .inbounds[0].traffic_pattern = $pattern end' >"$tmp"
  else
    jq -n --arg transport "$transport" --argjson port "$first" --argjson users "$users_json" --arg pattern "$traffic_pattern" '
      {log:{level:"error"},inbounds:[{type:"mieru",tag:"mieru-in",listen:"::",listen_port:$port,transport:$transport,users:$users}],outbounds:[{type:"direct",tag:"direct"}],route:{final:"direct"}}
      | if $pattern == "" then . else .inbounds[0].traffic_pattern = $pattern end' >"$tmp"
  fi
  gecko_warp_apply_singbox_json "$tmp" || { rm -f "$tmp"; return 1; }
  "$MIERU_BINARY" check -c "$tmp" >/dev/null 2>&1 || { rm -f "$tmp"; return 1; }
  install -m 0600 "$tmp" "$MIERU_CONFIG"; local status=$?; rm -f "$tmp"; return "$status"
}

mieru_write_meta() {
  local address="$1" transport="$2" spec="$3" multiplexing="${4:-MULTIPLEXING_LOW}"
  local traffic_pattern="${5:-}" remark="${6:-Mieru}" tmp
  tmp="$(mktemp /tmp/mieru-meta.XXXXXX)" || return 1
  jq -n --arg address "$address" --arg transport "$transport" --arg ports "$spec" \
    --arg multiplexing "$multiplexing" --arg traffic_pattern "$traffic_pattern" --arg remark "$remark" \
    '{address:$address,transport:$transport,ports:$ports,multiplexing:$multiplexing,traffic_pattern:$traffic_pattern,remark:$remark}' >"$tmp" &&
    install -m 0600 "$tmp" "$MIERU_META"
  local status=$?; rm -f "$tmp"; return "$status"
}

mieru_make_client() {
  local username="$1" password="$2" address transport spec first file multiplexing traffic_pattern
  address="$(jq -r '.address' "$MIERU_META")"; transport="$(jq -r '.transport' "$MIERU_META")"
  spec="$(jq -r '.ports' "$MIERU_META")"; first="$(mieru_first_port "$spec")"
  multiplexing="$(jq -r '.multiplexing // "MULTIPLEXING_LOW"' "$MIERU_META")"
  traffic_pattern="$(jq -r '.traffic_pattern // ""' "$MIERU_META")"
  file="$MIERU_CLIENT_DIR/${username}.json"
  if [[ "$spec" == *-* ]]; then
    jq -n --arg address "$address" --arg transport "$transport" --argjson port "$first" --arg range "$spec" --arg user "$username" --arg pass "$password" --arg multiplexing "$multiplexing" --arg pattern "$traffic_pattern" '
      {log:{level:"error"},dns:{servers:[{type:"local",tag:"default"}]},inbounds:[{type:"mixed",tag:"mixed-in",listen:"127.0.0.1",listen_port:7897}],outbounds:[{type:"direct",tag:"direct"},{type:"mieru",tag:"mieru-out",server:$address,server_port:$port,server_ports:[$range],transport:$transport,username:$user,password:$pass,multiplexing:$multiplexing}],route:{final:"mieru-out",default_domain_resolver:"default",auto_detect_interface:true}}
      | if $pattern == "" then . else .outbounds[1].traffic_pattern = $pattern end' >"$file"
  else
    jq -n --arg address "$address" --arg transport "$transport" --argjson port "$first" --arg user "$username" --arg pass "$password" --arg multiplexing "$multiplexing" --arg pattern "$traffic_pattern" '
      {log:{level:"error"},dns:{servers:[{type:"local",tag:"default"}]},inbounds:[{type:"mixed",tag:"mixed-in",listen:"127.0.0.1",listen_port:7897}],outbounds:[{type:"direct",tag:"direct"},{type:"mieru",tag:"mieru-out",server:$address,server_port:$port,transport:$transport,username:$user,password:$pass,multiplexing:$multiplexing}],route:{final:"mieru-out",default_domain_resolver:"default",auto_detect_interface:true}}
      | if $pattern == "" then . else .outbounds[1].traffic_pattern = $pattern end' >"$file"
  fi
  chmod 600 "$file" && "$MIERU_BINARY" check -c "$file" >/dev/null 2>&1
}

mieru_regenerate_clients() {
  local encoded name pass
  mkdir -p "$MIERU_CLIENT_DIR"; chmod 700 "$MIERU_CLIENT_DIR"; rm -f "$MIERU_CLIENT_DIR"/*.json
  while IFS= read -r encoded; do
    name="$(printf '%s' "$encoded" | base64 -d | jq -r '.name')"
    pass="$(printf '%s' "$encoded" | base64 -d | jq -r '.password')"
    mieru_make_client "$name" "$pass" || return 1
  done < <(jq -r '.inbounds[0].users[] | @base64' "$MIERU_CONFIG")
}

mieru_print_client() {
  local name="$1" file remark
  file="$MIERU_CLIENT_DIR/$name.json"
  [[ -f "$file" ]] || { echo "Client configuration was not found: $file"; return 1; }
  remark="$(jq -r '.remark // "Mieru"' "$MIERU_META")"
  echo
  echo "======================================================="
  echo " Mieru client configuration"
  echo "======================================================="
  echo "Remark: $remark"
  echo "Saved:  $file"
  echo "--- client.json ---"
  jq . "$file"
  echo "--- Base64 ---"
  base64 -w0 "$file"; echo
  echo "Linux: MI run -c $name.json"
}

mieru_install_service() {
  local tmp
  tmp="$(mktemp /tmp/mieru-service.XXXXXX)" || return 1
  cat >"$tmp" <<'EOF_MIERU_SERVICE'
[Unit]
Description=GECKO Mieru Server (sing-box-extended)
Documentation=https://github.com/shtorm-7/sing-box-extended
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/usr/bin/MI run -c /etc/mieru/config.json
Restart=on-failure
RestartSec=3s
LimitNOFILE=1048576
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/etc/mieru
PrivateTmp=true
LogRateLimitIntervalSec=30s
LogRateLimitBurst=100

[Install]
WantedBy=multi-user.target
EOF_MIERU_SERVICE
  install -m 0644 "$tmp" "/etc/systemd/system/$MIERU_SERVICE"; local status=$?; rm -f "$tmp"; return "$status"
}

mieru_install() {
  local address transport spec username password users multiplexing traffic_pattern remark
  [[ "$(id -u)" -eq 0 ]] || { echo "Please run as root."; return 1; }
  mieru_installed && { echo "Mieru is already installed. Use the management options to change it."; return 1; }
  mieru_check_dependencies || return 1
  read -rp "Server IP or domain: " address
  [[ "$address" =~ ^[A-Za-z0-9._:-]+$ ]] || { echo "Invalid server address."; return 1; }
  read -rp "Transport [TCP/UDP] (default TCP): " transport; transport="${transport:-TCP}"; transport="${transport^^}"
  [[ "$transport" == TCP || "$transport" == UDP ]] || { echo "Transport must be TCP or UDP."; return 1; }
  read -rp "Port or range (example 27017 or 27017-27019): " spec
  mieru_port_spec_valid "$spec" || { echo "Invalid port/range (maximum range size: 1001 ports)."; return 1; }
  if mieru_port_busy "$spec" "$transport"; then echo "At least one selected port is already in use."; return 1; fi
  read -rp "First username: " username
  [[ "$username" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || { echo "Invalid username."; return 1; }
  read -rsp "Password (minimum 8 characters): " password; echo
  ((${#password} >= 8)) || { echo "Password is too short."; return 1; }
  mieru_prompt_multiplexing "MULTIPLEXING_LOW" || return 1
  multiplexing="$MIERU_SELECTED_MULTIPLEXING"
  mieru_prompt_traffic_pattern "" || return 1
  traffic_pattern="$MIERU_SELECTED_TRAFFIC_PATTERN"
  read -rp "Remark (default Mieru-$username): " remark; remark="${remark:-Mieru-$username}"
  ((${#remark} <= 100)) || { echo "Remark is too long (maximum 100 characters)."; return 1; }

  install_core MI || return 1
  install -d -m 0700 "$MIERU_DIR" "$MIERU_CLIENT_DIR" || return 1
  users="$(jq -n --arg n "$username" --arg p "$password" '[{name:$n,password:$p}]')"
  mieru_write_server_config "$transport" "$spec" "$users" "$traffic_pattern" || { echo "Mieru configuration validation failed."; return 1; }
  mieru_write_meta "$address" "$transport" "$spec" "$multiplexing" "$traffic_pattern" "$remark" || return 1
  mieru_regenerate_clients || return 1
  mieru_install_service || return 1
  systemctl daemon-reload && systemctl enable --now "$MIERU_SERVICE" || { echo "Mieru failed to start."; return 1; }
  sleep 1
  systemctl is-active --quiet "$MIERU_SERVICE" || { journalctl -u "$MIERU_SERVICE" -n 20 --no-pager; return 1; }
  mieru_csf_port add "$transport" "$spec"
  echo "Mieru installed successfully."
  echo "Service: active"
  echo "Listening: $transport $spec"
  mieru_print_client "$username"
}

mieru_apply_users() {
  local users="$1" backup traffic_pattern
  backup="$(mktemp /tmp/mieru-config-backup.XXXXXX)" || return 1; cp -a "$MIERU_CONFIG" "$backup" || return 1
  traffic_pattern="$(jq -r '.traffic_pattern // ""' "$MIERU_META")"
  if ! mieru_write_server_config "$(jq -r '.transport' "$MIERU_META")" "$(jq -r '.ports' "$MIERU_META")" "$users" "$traffic_pattern" ||
     ! systemctl restart "$MIERU_SERVICE" || ! systemctl is-active --quiet "$MIERU_SERVICE"; then
    cp -a "$backup" "$MIERU_CONFIG"; systemctl restart "$MIERU_SERVICE" >/dev/null 2>&1 || true; rm -f "$backup"; return 1
  fi
  rm -f "$backup"; mieru_regenerate_clients
}

mieru_add_user() {
  local name pass users
  mieru_installed || { echo "Mieru is not installed."; return 1; }
  read -rp "New username: " name; [[ "$name" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || { echo "Invalid username."; return 1; }
  jq -e --arg n "$name" '.inbounds[0].users[] | select(.name==$n)' "$MIERU_CONFIG" >/dev/null && { echo "User already exists."; return 1; }
  read -rsp "Password (minimum 8 characters): " pass; echo; ((${#pass} >= 8)) || { echo "Password is too short."; return 1; }
  users="$(jq --arg n "$name" --arg p "$pass" '.inbounds[0].users + [{name:$n,password:$p}]' "$MIERU_CONFIG")"
  mieru_apply_users "$users" && echo "User added. Client: $MIERU_CLIENT_DIR/$name.json"
}

mieru_remove_user() {
  local name count users
  mieru_installed || { echo "Mieru is not installed."; return 1; }
  jq -r '.inbounds[0].users[].name' "$MIERU_CONFIG"; read -rp "Username to remove: " name
  count="$(jq '.inbounds[0].users | length' "$MIERU_CONFIG")"; ((count > 1)) || { echo "The last user cannot be removed; add another user first."; return 1; }
  jq -e --arg n "$name" '.inbounds[0].users[] | select(.name==$n)' "$MIERU_CONFIG" >/dev/null || { echo "User not found."; return 1; }
  users="$(jq --arg n "$name" '[.inbounds[0].users[] | select(.name!=$n)]' "$MIERU_CONFIG")"
  mieru_apply_users "$users" && echo "User removed."
}

mieru_show_clients() {
  local name
  mieru_installed || { echo "Mieru is not installed."; return 1; }
  mieru_regenerate_clients || return 1
  jq -r '.inbounds[0].users[].name' "$MIERU_CONFIG"; read -rp "Username: " name
  [[ -f "$MIERU_CLIENT_DIR/$name.json" ]] || { echo "User not found."; return 1; }
  mieru_print_client "$name"
}

mieru_change_connection() {
  local old_transport old_spec transport spec users address new_address backup_config backup_meta
  local old_multiplexing multiplexing old_traffic_pattern traffic_pattern old_remark remark new_remark
  mieru_installed || { echo "Mieru is not installed."; return 1; }
  old_transport="$(jq -r '.transport' "$MIERU_META")"; old_spec="$(jq -r '.ports' "$MIERU_META")"
  old_multiplexing="$(jq -r '.multiplexing // "MULTIPLEXING_LOW"' "$MIERU_META")"
  old_traffic_pattern="$(jq -r '.traffic_pattern // ""' "$MIERU_META")"
  old_remark="$(jq -r '.remark // "Mieru"' "$MIERU_META")"
  read -rp "Transport [TCP/UDP] (current $old_transport): " transport; transport="${transport:-$old_transport}"; transport="${transport^^}"
  [[ "$transport" == TCP || "$transport" == UDP ]] || { echo "Invalid transport."; return 1; }
  read -rp "Port/range (current $old_spec): " spec; spec="${spec:-$old_spec}"; mieru_port_spec_valid "$spec" || { echo "Invalid port/range."; return 1; }
  address="$(jq -r '.address' "$MIERU_META")"; read -rp "Server IP/domain for client configs (current $address): " new_address; address="${new_address:-$address}"
  [[ "$address" =~ ^[A-Za-z0-9._:-]+$ ]] || { echo "Invalid server address."; return 1; }
  mieru_prompt_multiplexing "$old_multiplexing" || return 1
  multiplexing="$MIERU_SELECTED_MULTIPLEXING"
  mieru_prompt_traffic_pattern "$old_traffic_pattern" || return 1
  traffic_pattern="$MIERU_SELECTED_TRAFFIC_PATTERN"
  read -rp "Remark (current $old_remark): " new_remark; remark="${new_remark:-$old_remark}"
  ((${#remark} <= 100)) || { echo "Remark is too long (maximum 100 characters)."; return 1; }
  if [[ "$spec" != "$old_spec" || "$transport" != "$old_transport" ]]; then
    systemctl stop "$MIERU_SERVICE" || return 1
    if mieru_port_busy "$spec" "$transport"; then systemctl start "$MIERU_SERVICE" >/dev/null 2>&1 || true; echo "At least one selected port is already in use."; return 1; fi
  fi
  users="$(jq '.inbounds[0].users' "$MIERU_CONFIG")"
  backup_config="$(mktemp /tmp/mieru-config.XXXXXX)"; backup_meta="$(mktemp /tmp/mieru-meta.XXXXXX)"; cp -a "$MIERU_CONFIG" "$backup_config"; cp -a "$MIERU_META" "$backup_meta"
  if ! mieru_write_server_config "$transport" "$spec" "$users" "$traffic_pattern" ||
     ! mieru_write_meta "$address" "$transport" "$spec" "$multiplexing" "$traffic_pattern" "$remark" ||
     ! mieru_regenerate_clients || ! systemctl restart "$MIERU_SERVICE" ||
     ! systemctl is-active --quiet "$MIERU_SERVICE"; then
    cp -a "$backup_config" "$MIERU_CONFIG"; cp -a "$backup_meta" "$MIERU_META"
    mieru_regenerate_clients >/dev/null 2>&1 || true
    systemctl restart "$MIERU_SERVICE" >/dev/null 2>&1 || true
    rm -f "$backup_config" "$backup_meta"; echo "Change failed; rolled back."; return 1
  fi
  rm -f "$backup_config" "$backup_meta"; mieru_csf_port remove "$old_transport" "$old_spec"; mieru_csf_port add "$transport" "$spec"; echo "Connection and client settings updated."
}

mieru_update_core() {
  local backup
  mieru_installed || { echo "Mieru is not installed."; return 1; }
  backup="$(mktemp /tmp/MI-backup.XXXXXX)" || return 1; cp -a "$MIERU_BINARY" "$backup" || return 1
  install_core MI || { rm -f "$backup"; return 1; }
  if ! "$MIERU_BINARY" check -c "$MIERU_CONFIG" >/dev/null 2>&1 || ! systemctl restart "$MIERU_SERVICE"; then
    install -m 0755 "$backup" "$MIERU_BINARY"; systemctl restart "$MIERU_SERVICE" >/dev/null 2>&1 || true; rm -f "$backup"; echo "Core update failed; rolled back."; return 1
  fi
  rm -f "$backup"; echo "Mieru core is up to date."
}

mieru_status() {
  if mieru_installed; then
    systemctl --no-pager --full status "$MIERU_SERVICE" 2>/dev/null | head -15
    echo "Core: $($MIERU_BINARY version 2>/dev/null | head -1)"; echo "Transport/ports: $(jq -r '.transport+" / "+.ports' "$MIERU_META")"
    echo "Multiplexing: $(jq -r '.multiplexing // "MULTIPLEXING_LOW"' "$MIERU_META")"
    echo "Traffic Pattern: $(jq -r 'if (.traffic_pattern // "") == "" then "core default" else .traffic_pattern end' "$MIERU_META")"
    echo "Remark: $(jq -r '.remark // "Mieru"' "$MIERU_META")"
    echo "Users: $(jq -r '[.inbounds[0].users[].name] | join(", ")' "$MIERU_CONFIG")"; ss -lntup 2>/dev/null | grep -F MI || true
  else echo "Mieru is not installed."; fi
}

mieru_uninstall() {
  local transport spec confirm
  mieru_installed || { echo "Mieru is not installed."; return 0; }
  read -rp "Remove Mieru, its users and client configs? [y/N]: " confirm; [[ "$confirm" =~ ^[Yy]$ ]] || { echo "Cancelled."; return 0; }
  transport="$(jq -r '.transport' "$MIERU_META")"; spec="$(jq -r '.ports' "$MIERU_META")"
  systemctl disable --now "$MIERU_SERVICE" >/dev/null 2>&1 || true; rm -f "/etc/systemd/system/$MIERU_SERVICE" "$MIERU_BINARY"; rm -rf "$MIERU_DIR"; systemctl daemon-reload; mieru_csf_port remove "$transport" "$spec"; echo "Mieru was removed."
}

mieru_menu() {
  while true; do
    clear; echo "======================================================="; echo " Mieru Protocol [Core: sing-box-extended]"; echo "======================================================="
    echo " 1) Install Mieru"; echo " 2) Add user"; echo " 3) Remove user"; echo " 4) Show client configuration"; echo " 5) Change connection / client options"; echo " 6) Update sing-box-extended core"; echo " 7) Status and diagnostics"; echo " 8) Uninstall"; echo " 0) Back"
    read -rp "Choose: " MIERU_CHOICE
    case "$MIERU_CHOICE" in
      1) mieru_install ;; 2) mieru_add_user ;; 3) mieru_remove_user ;; 4) mieru_show_clients ;; 5) mieru_change_connection ;; 6) mieru_update_core ;; 7) mieru_status ;; 8) mieru_uninstall ;; 0) return ;; *) echo "Invalid choice." ;;
    esac
    read -rp "Press Enter to return to menu..."
  done
}

# =======================================================
# AnyTLS multi-config manager (sing-box-extended)
# =======================================================
anytls_dir() { printf '%s/%s' "$ANYTLS_INSTANCES_DIR" "$1"; }
anytls_unit() { printf 'anytls-%s.service' "$1"; }
anytls_valid_id() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$ ]]; }
anytls_valid_name() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$ ]]; }
anytls_valid_duration() { [[ "$1" =~ ^[1-9][0-9]*(ms|s|m|h)$ ]]; }
anytls_valid_password() {
  [[ -n "$1" && ${#1} -le 256 ]] || return 1
  ! LC_ALL=C grep -q '[[:cntrl:]]' <<<"$1"
}
anytls_alpn_json() {
  jq -Rn --arg v "$1" '$v|split(",")|map(gsub("^[[:space:]]+|[[:space:]]+$";""))|map(select(length>0))'
}
anytls_ids() {
  local f
  for f in "$ANYTLS_INSTANCES_DIR"/*/meta.json; do [[ -f "$f" ]] && basename "$(dirname "$f")"; done 2>/dev/null | sort
}
anytls_select() {
  local id meta picked
  local -a rows=()
  while read -r id; do
    [[ -n "$id" ]] || continue
    meta="$(anytls_dir "$id")/meta.json"
    rows+=("$id" "$(jq -r '(.security|ascii_upcase)+" | :"+(.port|tostring)+" | "+.sni' "$meta")")
  done < <(anytls_ids)
  ((${#rows[@]})) || { whiptail --msgbox "No AnyTLS configs exist." 9 48; return 1; }
  picked=$(whiptail --title "AnyTLS configs" --menu "Select a config:" 22 84 12 "${rows[@]}" 2>&1 >/dev/tty) || return 1
  printf '%s' "$picked"
}
anytls_port_busy() {
  local port="$1" excluded="$2" id used excluded_port="" file
  [[ -z "$excluded" ]] || excluded_port="$(jq -r .port "$(anytls_dir "$excluded")/meta.json" 2>/dev/null)"
  while read -r id; do
    [[ "$id" == "$excluded" ]] && continue
    used="$(jq -r .port "$(anytls_dir "$id")/meta.json" 2>/dev/null)"
    [[ "$used" == "$port" ]] && { tui_error "Port $port belongs to AnyTLS '$id'."; return 0; }
  done < <(anytls_ids)
  for file in "$REALITY_INSTANCES_DIR"/*.json "$XHTTP_INSTANCES_DIR"/*/config.json "$XHTTP_LEGACY_DIR/config.json"; do
    [[ -f "$file" ]] || continue
    used="$(jq -r '.port // .inbounds[0].listen_port // .inbounds[0].port // empty' "$file" 2>/dev/null)"
    [[ "$used" != "$port" ]] || { tui_error "TCP port $port is reserved in $file."; return 0; }
  done
  if ss -H -ltn 2>/dev/null | awk '{print $4}' | grep -Eq "(^|:)$port$"; then
    [[ -n "$excluded" && "$port" == "$excluded_port" ]] &&
      systemctl is-active --quiet "$(anytls_unit "$excluded")" && return 1
    tui_error "TCP port $port is already listening."; return 0
  fi
  return 1
}
anytls_padding_json() {
  local mode="$1" value="$2" json line
  [[ "$mode" == default ]] && { printf '[]'; return; }
  json="$(jq -Rn --arg v "$value" '$v|split(";")|map(gsub("^[[:space:]]+|[[:space:]]+$";""))|map(select(length>0))')" || return 1
  [[ "$(jq length <<<"$json")" -gt 0 ]] || return 1
  while read -r line; do
    [[ "$line" =~ ^(stop|[0-9]+)=[0-9]+(-[0-9]+)?(,c|,[0-9]+-[0-9]+)*$ ]] || return 1
  done < <(jq -r '.[]' <<<"$json")
  python3 - "$json" <<'PY_PADDING'
import json, re, sys
try:
    rules = json.loads(sys.argv[1]); seen = set(); stop = None
    for rule in rules:
        key, value = rule.split('=', 1)
        if key in seen: raise ValueError('duplicate padding key')
        seen.add(key)
        if key == 'stop':
            if not value.isdigit() or not 1 <= int(value) <= 65535: raise ValueError('invalid stop')
            stop = int(value); continue
        if not key.isdigit() or not 0 <= int(key) <= 65535: raise ValueError('invalid packet index')
        for size in value.split(','):
            if size == 'c' and key != '0': continue
            if not re.fullmatch(r'[0-9]+-[0-9]+', size): raise ValueError('invalid size range')
            lo, hi = map(int, size.split('-'))
            if not 0 <= lo <= hi <= 65535: raise ValueError('invalid size range')
        if key == '0' and ',' in value: raise ValueError('padding0 cannot split')
    if stop is None or '0' not in seen: raise ValueError('stop and padding0 are required')
except (ValueError, TypeError) as e:
    print(str(e), file=sys.stderr); sys.exit(1)
PY_PADDING
  [[ $? == 0 ]] || return 1
  printf '%s' "$json"
}
anytls_renewal_hook() {
  local id="$1" dir hook sni
  dir="$(anytls_dir "$id")"
  hook="/etc/letsencrypt/renewal-hooks/deploy/gecko-anytls-$id"
  if [[ "$(jq -r '.security+":"+.certificate_mode' "$dir/meta.json")" != tls:letsencrypt ]]; then
    rm -f "$hook"; return 0
  fi
  sni="$(jq -r .sni "$dir/meta.json")"
  install -d -m 0755 /etc/letsencrypt/renewal-hooks/deploy || return 1
  cat >"$hook" <<EOF_ANYTLS_RENEW
#!/bin/sh
[ "\$RENEWED_LINEAGE" = "/etc/letsencrypt/live/$sni" ] || exit 0
$ANYTLS_BINARY check -c $dir/config.json || exit 1
systemctl try-restart $(anytls_unit "$id")
EOF_ANYTLS_RENEW
  chmod 0755 "$hook"
}
anytls_rotate_keys() {
  local id="$1" dir work sid
  dir="$(anytls_dir "$id")"
  [[ "$(jq -r .security "$dir/meta.json")" == reality ]] || { tui_error "This config uses TLS."; return 1; }
  whiptail --yesno "Rotate Reality keys? All clients of this config must import new output." 11 76 || return 1
  anytls_generate_keys || return 1
  sid=$(whiptail --inputbox "New Short ID (2-16 hexadecimal characters, even length):" 10 82 "$ANYTLS_SID" 2>&1 >/dev/tty) || return 1
  [[ "$sid" =~ ^([0-9a-fA-F]{2}){1,8}$ ]] || { tui_error "Invalid Short ID."; return 1; }
  work="$(mktemp /tmp/anytls-rotate.XXXXXX)" || return 1
  jq --arg private "$ANYTLS_PRIVATE" --arg public "$ANYTLS_PUBLIC" --arg sid "$sid" '.reality_private_key=$private|.reality_public_key=$public|.reality_short_id=$sid' "$dir/meta.json" >"$work" && anytls_replace_meta "$id" "$work"
  local rc=$?; rm -f "$work"
  ((rc==0)) || return "$rc"
  anytls_show "$id"
}

anytls_validate_clients() (
  local meta="$1" work="$2" row name password
  while IFS= read -r row; do
    name="$(jq -r .name <<<"$row")"
    password="$(jq -r .password <<<"$row")"
    anytls_valid_name "$name" || return 1
    anytls_client_json "$meta" "$password" >"$work/client-check.json" || return 1
    "$ANYTLS_BINARY" check -c "$work/client-check.json" || return 1
  done < <(jq -c '.users[]' "$meta")
)
anytls_validate_instance() (
  local dir work
  dir="$(anytls_dir "$1")"
  work="$(mktemp -d /tmp/anytls-validate.XXXXXX)" || return 1
  trap 'rm -rf "$work"' EXIT
  "$ANYTLS_BINARY" check -c "$dir/config.json" && anytls_validate_clients "$dir/meta.json" "$work"
)
anytls_prepare_certificate() {
  local dir="$1" mode="$2" sni="$3" cert key public_cert public_key
  if [[ "$mode" == existing ]]; then
    cert="$ANYTLS_IMPORTED_CERT"; key="$ANYTLS_IMPORTED_KEY"
  elif [[ "$mode" == letsencrypt ]]; then
    xhttp_obtain_letsencrypt_certificate "$dir" "$sni" || return 1
    cert="/etc/letsencrypt/live/$sni/fullchain.pem"; key="/etc/letsencrypt/live/$sni/privkey.pem"
  else
    # Keep a valid existing key/certificate when only settings or users change.
    if [[ ! -L "$dir/server.crt" && ! -L "$dir/server.key" && -s "$dir/server.crt" && -s "$dir/server.key" ]] &&
      openssl x509 -in "$dir/server.crt" -noout -checkend 604800 >/dev/null 2>&1 &&
      openssl x509 -in "$dir/server.crt" -noout -checkhost "$sni" >/dev/null 2>&1; then return 0; fi
    [[ ! -L "$dir/server.crt" ]] || rm -f "$dir/server.crt"
    [[ ! -L "$dir/server.key" ]] || rm -f "$dir/server.key"
    xhttp_create_selfsigned_certificate "$dir" "$sni" || return 1
    return 0
  fi
  public_cert="$(openssl x509 -in "$cert" -pubkey -noout)" || return 1
  public_key="$(openssl pkey -in "$key" -pubout)" || return 1
  [[ "$public_cert" == "$public_key" ]] || { tui_error "Certificate and private key do not match."; return 1; }
  openssl x509 -in "$cert" -noout -checkend 0 >/dev/null || return 1
  if [[ "$ANYTLS_INSECURE" != true ]]; then
    openssl x509 -in "$cert" -noout -checkhost "$sni" >/dev/null || { tui_error "Certificate does not match SNI."; return 1; }
  fi
  # Symlinks follow certbot's live files after renewal, including across restarts.
  ln -sfn "$cert" "$dir/server.crt" && ln -sfn "$key" "$dir/server.key"
}
anytls_prerequisites() {
  local tool
  [[ "$(id -u)" == 0 ]] || { tui_error "Run as root."; return 1; }
  for tool in jq openssl curl tar ss whiptail python3; do
    command -v "$tool" >/dev/null || { tui_error "Required program is missing: $tool"; return 1; }
  done
}

anytls_extra_settings() {
  local current="$1" d='{}' target_mode=auto
  [[ ! -f "$current" ]] || d="$(cat "$current")"
  ANYTLS_FP="$(jq -r '.fingerprint // "chrome"' <<<"$d")"
  # Follow SNI changes unless a separate target was explicitly configured.
  ANYTLS_TARGET="$(jq -r --arg s "$ANYTLS_SNI" 'if (.handshake_server // "") == "" or .handshake_server == .sni then $s else .handshake_server end' <<<"$d")"
  ANYTLS_TARGET_PORT="$(jq -r '.handshake_port // 443' <<<"$d")"
  ANYTLS_TIME_DIFF="$(jq -r '.max_time_difference // "0s"' <<<"$d")"
  ANYTLS_IMPORTED_CERT="$(jq -r '.imported_cert // ""' <<<"$d")"
  ANYTLS_IMPORTED_KEY="$(jq -r '.imported_key // ""' <<<"$d")"
  if [[ "$ANYTLS_SECURITY" == reality ]]; then
    ANYTLS_FP=$(whiptail --title "Reality fingerprint" --default-item "$ANYTLS_FP" --menu "Client uTLS fingerprint:" 18 72 5 chrome Chrome firefox Firefox safari Safari edge Edge randomized Randomized 2>&1 >/dev/tty) || return 1
    [[ "$ANYTLS_TARGET" == "$ANYTLS_SNI" && "$ANYTLS_TARGET_PORT" == 443 && "$ANYTLS_TIME_DIFF" == 0s ]] || target_mode=custom
    target_mode=$(whiptail --title "Reality handshake" --default-item "$target_mode" --menu "Target settings:" 16 82 2 auto "Use SNI:443, no clock limit" custom "Separate target, port or clock limit" 2>&1 >/dev/tty) || return 1
    if [[ "$target_mode" == auto ]]; then
      ANYTLS_TARGET="$ANYTLS_SNI"; ANYTLS_TARGET_PORT=443; ANYTLS_TIME_DIFF=0s
    else
    ANYTLS_TARGET=$(whiptail --inputbox "Reality handshake target (domain or IP):" 10 78 "$ANYTLS_TARGET" 2>&1 >/dev/tty) || return 1
    ANYTLS_TARGET="$(reality_normalize_address "$ANYTLS_TARGET")" || return 1
    ANYTLS_TARGET_PORT=$(whiptail --inputbox "Reality handshake target port:" 10 68 "$ANYTLS_TARGET_PORT" 2>&1 >/dev/tty) || return 1
    [[ "$ANYTLS_TARGET_PORT" =~ ^[1-9][0-9]{0,4}$ ]] && ((ANYTLS_TARGET_PORT<65536)) || { tui_error "Invalid target port."; return 1; }
    ANYTLS_TIME_DIFF=$(whiptail --inputbox "Maximum clock difference (0s = disabled):" 10 78 "$ANYTLS_TIME_DIFF" 2>&1 >/dev/tty) || return 1
    [[ "$ANYTLS_TIME_DIFF" == 0s ]] || anytls_valid_duration "$ANYTLS_TIME_DIFF" || return 1
    fi
    ANYTLS_MIN_TLS=1.3; ANYTLS_MAX_TLS=1.3
  elif [[ "$ANYTLS_CERT_MODE" == existing ]]; then
    ANYTLS_IMPORTED_CERT=$(whiptail --inputbox "Existing PEM certificate/fullchain path:" 10 78 "$ANYTLS_IMPORTED_CERT" 2>&1 >/dev/tty) || return 1
    ANYTLS_IMPORTED_KEY=$(whiptail --inputbox "Existing PEM private key path:" 10 78 "$ANYTLS_IMPORTED_KEY" 2>&1 >/dev/tty) || return 1
    [[ "$ANYTLS_IMPORTED_CERT" == /* && -s "$ANYTLS_IMPORTED_CERT" && "$ANYTLS_IMPORTED_KEY" == /* && -s "$ANYTLS_IMPORTED_KEY" ]] || { tui_error "Certificate or key does not exist."; return 1; }
  fi
}
anytls_collect() {
  local current="$1" old="" choice default_id="" default_port=443 default_address="" default_sni=""
  local default_security=tls default_cert=letsencrypt default_insecure=false default_pm=default default_pt=""
  local default_check=30s default_timeout=30s default_min=0 default_cm=""
  local default_alpn="" default_min_tls=1.2 default_max_tls=1.3 default_handshake=15s
  if [[ -f "$current" ]]; then
    old="$(jq -r .id "$current")"; default_id="$old"; default_port="$(jq -r .port "$current")"
    default_address="$(jq -r .address "$current")"; default_sni="$(jq -r .sni "$current")"
    default_security="$(jq -r .security "$current")"; default_cert="$(jq -r '.certificate_mode//"letsencrypt"' "$current")"
    default_insecure="$(jq -r '.insecure//false' "$current")"; default_pm="$(jq -r '.padding_mode//"default"' "$current")"
    default_pt="$(jq -r '.padding_text//""' "$current")"; default_check="$(jq -r '.idle_session_check_interval//"30s"' "$current")"
    default_timeout="$(jq -r '.idle_session_timeout//"30s"' "$current")"; default_min="$(jq -r '.min_idle_session//0' "$current")"
    default_cm="$(jq -r '.client_metadata//""' "$current")"
    default_alpn="$(jq -r '(.alpn//[])|join(",")' "$current")"
    default_min_tls="$(jq -r '.min_tls_version//"1.2"' "$current")"
    default_max_tls="$(jq -r '.max_tls_version//"1.3"' "$current")"
    default_handshake="$(jq -r '.handshake_timeout//"15s"' "$current")"
  fi
  ANYTLS_PORT=$(whiptail --inputbox "Listening TCP port:" 10 60 "$default_port" 2>&1 >/dev/tty) || return 1
  [[ "$ANYTLS_PORT" =~ ^[0-9]{1,5}$ ]] && ((10#$ANYTLS_PORT>0 && 10#$ANYTLS_PORT<65536)) || { tui_error "Invalid port."; return 1; }
  ANYTLS_PORT=$((10#$ANYTLS_PORT))
  anytls_port_busy "$ANYTLS_PORT" "$old" && return 1
  [[ -n "$default_id" ]] || default_id="anytls-$ANYTLS_PORT"
  ANYTLS_ID="$old"
  if [[ -z "$old" ]]; then
    ANYTLS_ID=$(whiptail --inputbox "Unique config name:" 10 65 "$default_id" 2>&1 >/dev/tty) || return 1
  fi
  anytls_valid_id "$ANYTLS_ID" || { tui_error "Invalid config name."; return 1; }
  [[ "$ANYTLS_ID" == "$old" || ! -e "$(anytls_dir "$ANYTLS_ID")" ]] || { tui_error "Config already exists."; return 1; }
  ANYTLS_SECURITY=$(whiptail --title "AnyTLS security" --default-item "$default_security" --menu "Security layer:" 16 82 2 \
    tls "TLS certificate" reality "Reality handshake camouflage" 2>&1 >/dev/tty) || return 1
  ANYTLS_SNI=$(whiptail --inputbox "SNI / handshake domain:" 10 70 "$default_sni" 2>&1 >/dev/tty) || return 1
  xhttp_is_hostname "$ANYTLS_SNI" || { tui_error "Invalid SNI domain."; return 1; }
  if [[ "$ANYTLS_SECURITY" == reality && -z "$default_address" ]]; then
    default_address="${WAN4:-${WAN6:-}}"
  fi
  local address_prompt="Client address (blank = SNI):"
  [[ "$ANYTLS_SECURITY" != reality ]] || address_prompt="This proxy server's public IP/domain (required; NOT the camouflage SNI):"
  ANYTLS_ADDRESS=$(whiptail --inputbox "$address_prompt" 11 88 "$default_address" 2>&1 >/dev/tty) || return 1
  if [[ -z "$ANYTLS_ADDRESS" && "$ANYTLS_SECURITY" == reality ]]; then
    tui_error "Enter this server's public IP or domain, not the Reality target."; return 1
  fi
  [[ -n "$ANYTLS_ADDRESS" ]] || ANYTLS_ADDRESS="$ANYTLS_SNI"
  ANYTLS_ADDRESS="$(xhttp_normalize_address "$ANYTLS_ADDRESS")" || { tui_error "Invalid client address."; return 1; }
  ANYTLS_CERT_MODE=""; ANYTLS_INSECURE=false
  if [[ "$ANYTLS_SECURITY" == tls ]]; then
    ANYTLS_CERT_MODE=$(whiptail --title "Certificate" --default-item "$default_cert" --menu "Certificate type:" 18 84 3 \
      letsencrypt "Trusted Let's Encrypt certificate" selfsigned "Self-signed certificate" existing "Existing PEM certificate and key" 2>&1 >/dev/tty) || return 1
    if [[ "$ANYTLS_CERT_MODE" == selfsigned ]]; then ANYTLS_INSECURE=true
    else
      choice=$(whiptail --title "TLS verification" --default-item "$([[ "$default_insecure" == true ]] && echo insecure || echo verify)" \
        --menu "Client verification:" 16 76 2 verify "Verify certificate" insecure "Allow insecure" 2>&1 >/dev/tty) || return 1
      [[ "$choice" == insecure ]] && ANYTLS_INSECURE=true
    fi
  fi
  ANYTLS_PADDING_MODE=$(whiptail --title "AnyTLS padding" --default-item "$default_pm" --menu "Server padding scheme:" 16 82 2 \
    default "Official default scheme" custom "Custom scheme" 2>&1 >/dev/tty) || return 1
  ANYTLS_PADDING_TEXT=""
  if [[ "$ANYTLS_PADDING_MODE" == custom ]]; then
    ANYTLS_PADDING_TEXT=$(whiptail --inputbox "Rules separated with ';' (stop=8;0=30-30;1=100-400):" 12 88 "$default_pt" 2>&1 >/dev/tty) || return 1
    anytls_padding_json custom "$ANYTLS_PADDING_TEXT" >/dev/null || { tui_error "Invalid padding scheme."; return 1; }
  fi
  ANYTLS_IDLE_CHECK=$(whiptail --inputbox "Client idle-session check interval:" 10 70 "$default_check" 2>&1 >/dev/tty) || return 1
  anytls_valid_duration "$ANYTLS_IDLE_CHECK" || { tui_error "Use a duration such as 30s or 2m."; return 1; }
  ANYTLS_IDLE_TIMEOUT=$(whiptail --inputbox "Client idle-session timeout:" 10 70 "$default_timeout" 2>&1 >/dev/tty) || return 1
  anytls_valid_duration "$ANYTLS_IDLE_TIMEOUT" || { tui_error "Use a duration such as 30s or 2m."; return 1; }
  ANYTLS_MIN_IDLE=$(whiptail --inputbox "Minimum idle sessions (0-64):" 10 70 "$default_min" 2>&1 >/dev/tty) || return 1
  [[ "$ANYTLS_MIN_IDLE" =~ ^[0-9]{1,2}$ ]] && ((10#$ANYTLS_MIN_IDLE<=64)) || { tui_error "Value must be 0-64."; return 1; }
  ANYTLS_MIN_IDLE=$((10#$ANYTLS_MIN_IDLE))
  ANYTLS_CLIENT_METADATA=$(whiptail --inputbox "Client metadata (optional, max 128 characters):" 10 82 "$default_cm" 2>&1 >/dev/tty) || return 1
  [[ ${#ANYTLS_CLIENT_METADATA} -le 128 && "$ANYTLS_CLIENT_METADATA" != *$'\n'* ]] || { tui_error "Invalid client metadata."; return 1; }
  ANYTLS_ALPN_TEXT=$(whiptail --inputbox "ALPN list, comma separated (blank = automatic):" 10 82 "$default_alpn" 2>&1 >/dev/tty) || return 1
  ANYTLS_ALPN="$(anytls_alpn_json "$ANYTLS_ALPN_TEXT")" || return 1
  if [[ "$ANYTLS_SECURITY" == reality ]]; then
    ANYTLS_MIN_TLS=1.3; ANYTLS_MAX_TLS=1.3
  else
  ANYTLS_MIN_TLS=$(whiptail --title "Minimum TLS version" --default-item "$default_min_tls" --menu "Minimum accepted TLS version:" 15 72 2 \
    1.2 "TLS 1.2" 1.3 "TLS 1.3" 2>&1 >/dev/tty) || return 1
  ANYTLS_MAX_TLS=$(whiptail --title "Maximum TLS version" --default-item "$default_max_tls" --menu "Maximum accepted TLS version:" 15 72 2 \
    1.2 "TLS 1.2" 1.3 "TLS 1.3" 2>&1 >/dev/tty) || return 1
  [[ "$ANYTLS_MIN_TLS" != 1.3 || "$ANYTLS_MAX_TLS" == 1.3 ]] || { tui_error "TLS maximum cannot be below the minimum."; return 1; }
  fi
  ANYTLS_HANDSHAKE_TIMEOUT=$(whiptail --inputbox "TLS handshake timeout:" 10 68 "$default_handshake" 2>&1 >/dev/tty) || return 1
  anytls_valid_duration "$ANYTLS_HANDSHAKE_TIMEOUT" || { tui_error "Invalid TLS handshake timeout."; return 1; }
  anytls_extra_settings "$current"
}
anytls_generate_keys() {
  local output
  output="$("$ANYTLS_BINARY" generate reality-keypair 2>&1)" || { tui_error "Reality key generation failed."; return 1; }
  ANYTLS_PRIVATE="$(sed -n 's/^PrivateKey:[[:space:]]*//p' <<<"$output" | head -n1)"
  ANYTLS_PUBLIC="$(sed -n 's/^PublicKey:[[:space:]]*//p' <<<"$output" | head -n1)"
  ANYTLS_SID="$(openssl rand -hex 8)"
  [[ -n "$ANYTLS_PRIVATE" && -n "$ANYTLS_PUBLIC" && "$ANYTLS_SID" =~ ^[0-9a-f]{16}$ ]]
}
anytls_write_meta() {
  local file="$1" users="$2" padding="$3" private="$4" public="$5" sid="$6"
  (umask 077
  jq -n --arg id "$ANYTLS_ID" --argjson port "$ANYTLS_PORT" --arg address "$ANYTLS_ADDRESS" --arg sni "$ANYTLS_SNI" \
    --arg security "$ANYTLS_SECURITY" --arg cert "$ANYTLS_CERT_MODE" --argjson insecure "$ANYTLS_INSECURE" \
    --arg pm "$ANYTLS_PADDING_MODE" --arg pt "$ANYTLS_PADDING_TEXT" --argjson padding "$padding" \
    --arg check "$ANYTLS_IDLE_CHECK" --arg timeout "$ANYTLS_IDLE_TIMEOUT" --argjson min "$ANYTLS_MIN_IDLE" \
    --arg cm "$ANYTLS_CLIENT_METADATA" --argjson alpn "$ANYTLS_ALPN" --arg min_tls "$ANYTLS_MIN_TLS" \
    --arg max_tls "$ANYTLS_MAX_TLS" --arg handshake "$ANYTLS_HANDSHAKE_TIMEOUT" \
    --arg fp "$ANYTLS_FP" --arg target "$ANYTLS_TARGET" --argjson target_port "$ANYTLS_TARGET_PORT" \
    --arg time_diff "$ANYTLS_TIME_DIFF" --arg cert_source "$ANYTLS_IMPORTED_CERT" --arg key_source "$ANYTLS_IMPORTED_KEY" \
    --arg private "$private" --arg public "$public" --arg sid "$sid" --argjson users "$users" \
    '{id:$id,port:$port,address:$address,sni:$sni,security:$security,certificate_mode:$cert,insecure:$insecure,
      padding_mode:$pm,padding_text:$pt,padding_scheme:$padding,idle_session_check_interval:$check,
      idle_session_timeout:$timeout,min_idle_session:$min,client_metadata:$cm,alpn:$alpn,
      min_tls_version:$min_tls,max_tls_version:$max_tls,handshake_timeout:$handshake,reality_private_key:$private,
      reality_public_key:$public,reality_short_id:$sid,users:$users,fingerprint:$fp,handshake_server:$target,handshake_port:$target_port,max_time_difference:$time_diff,imported_cert:$cert_source,imported_key:$key_source}' >"$file"
  )
}
anytls_build_config() {
  local dir="$1" output="$2" meta="$1/meta.json"
  if [[ "$(jq -r .security "$meta")" == reality ]]; then
    jq '{log:{level:"error",timestamp:true},inbounds:[{type:"anytls",tag:"anytls-in",listen:"::",listen_port:.port,
      users:[.users[]|{name,password}],padding_scheme:.padding_scheme,tls:{enabled:true,server_name:.sni,
      alpn:.alpn,min_version:"1.3",max_version:"1.3",handshake_timeout:.handshake_timeout,
      reality:{enabled:true,handshake:{server:(.handshake_server//.sni),server_port:(.handshake_port//443)},max_time_difference:(.max_time_difference//"0s"),private_key:.reality_private_key,short_id:[.reality_short_id]}}}],
      outbounds:[{type:"direct",tag:"direct"}],route:{final:"direct"}}' "$meta" >"$output" || return 1
  else
    jq --arg dir "$dir" '{log:{level:"error",timestamp:true},inbounds:[{type:"anytls",tag:"anytls-in",listen:"::",
      listen_port:.port,users:[.users[]|{name,password}],padding_scheme:.padding_scheme,
      tls:{enabled:true,alpn:.alpn,min_version:.min_tls_version,max_version:.max_tls_version,
      handshake_timeout:.handshake_timeout,certificate_path:($dir+"/server.crt"),key_path:($dir+"/server.key")}}],
      outbounds:[{type:"direct",tag:"direct"}],route:{final:"direct"}}' "$meta" >"$output" || return 1
  fi
  gecko_warp_apply_singbox_json "$output"
}
anytls_write_service() {
  local id="$1" dir="$(anytls_dir "$1")"
  cat >"/etc/systemd/system/$(anytls_unit "$id")" <<EOF_ANYTLS_SERVICE
[Unit]
Description=GECKO AnyTLS ($id)
After=network-online.target
Wants=network-online.target
[Service]
Type=simple
ExecStart=$ANYTLS_BINARY run -c $dir/config.json
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadWritePaths=$dir
LogRateLimitIntervalSec=30s
LogRateLimitBurst=100
[Install]
WantedBy=multi-user.target
EOF_ANYTLS_SERVICE
}
anytls_commit() (
  local id="$1" dir candidate backup active=false failed=false
  dir="$(anytls_dir "$id")"
  backup="$(mktemp -d /tmp/anytls-commit.XXXXXX)" || return 1
  trap 'rm -rf "$backup"' EXIT
  candidate="$backup/config.json"
  anytls_build_config "$dir" "$candidate" || return 1
  "$ANYTLS_BINARY" check -c "$candidate" || return 1
  anytls_validate_clients "$dir/meta.json" "$backup" || return 1
  [[ ! -f "$dir/config.json" ]] || cp -a "$dir/config.json" "$backup/old.json" || return 1
  local unit="/etc/systemd/system/$(anytls_unit "$id")"
  [[ ! -f "$unit" ]] || cp -a "$unit" "$backup/unit" || return 1
  systemctl is-active --quiet "$(anytls_unit "$id")" && active=true
  install -m 0600 "$candidate" "$dir/config.json" && anytls_write_service "$id" && systemctl daemon-reload || failed=true
  if [[ "$failed" == false && "$active" == true ]]; then
    systemctl restart "$(anytls_unit "$id")" && systemctl is-active --quiet "$(anytls_unit "$id")" || failed=true
  fi
  if [[ "$failed" == true ]]; then
    [[ ! -f "$backup/old.json" ]] || cp -a "$backup/old.json" "$dir/config.json"
    if [[ -f "$backup/unit" ]]; then cp -a "$backup/unit" "$unit"; else rm -f "$unit"; fi
    systemctl daemon-reload
    [[ "$active" != true ]] || systemctl restart "$(anytls_unit "$id")" || true
    return 1
  fi
  anytls_show "$id" >/dev/null
)
anytls_create() {
  local name password users padding dir
  [[ "$(id -u)" == 0 ]] || { tui_error "Run as root."; return 1; }
  mkdir -p "$ANYTLS_INSTANCES_DIR"; chmod 0700 "$ANYTLS_DIR" "$ANYTLS_INSTANCES_DIR"
  [[ -x "$ANYTLS_BINARY" ]] || install_core AT || return 1
  anytls_collect "" || return 1
  name=$(whiptail --inputbox "First user name:" 10 60 "user1" 2>&1 >/dev/tty) || return 1
  anytls_valid_name "$name" || { tui_error "Invalid user name."; return 1; }
  password=$(whiptail --inputbox "Password (blank = secure random):" 10 72 "" 2>&1 >/dev/tty) || return 1
  [[ -n "$password" ]] || password="$(openssl rand -base64 24 | tr -d '\n')"
  anytls_valid_password "$password" || { tui_error "Password is empty, too long or contains control characters."; return 1; }
  users="$(jq -n --arg n "$name" --arg p "$password" '[{name:$n,password:$p}]')"
  padding="$(anytls_padding_json "$ANYTLS_PADDING_MODE" "$ANYTLS_PADDING_TEXT")" || return 1
  ANYTLS_PRIVATE=""; ANYTLS_PUBLIC=""; ANYTLS_SID=""
  [[ "$ANYTLS_SECURITY" != reality ]] || anytls_generate_keys || return 1
  dir="$(anytls_dir "$ANYTLS_ID")"; mkdir -p "$dir"; chmod 0700 "$dir"
  [[ "$ANYTLS_SECURITY" != tls ]] || anytls_prepare_certificate "$dir" "$ANYTLS_CERT_MODE" "$ANYTLS_SNI" || { rm -rf "$dir"; return 1; }
  anytls_write_meta "$dir/meta.json" "$users" "$padding" "$ANYTLS_PRIVATE" "$ANYTLS_PUBLIC" "$ANYTLS_SID" || { rm -rf "$dir"; return 1; }
  chmod 0600 "$dir/meta.json"
  anytls_commit "$ANYTLS_ID" || { rm -rf "$dir"; rm -f "/etc/systemd/system/$(anytls_unit "$ANYTLS_ID")"; return 1; }
  if ! systemctl enable --now "$(anytls_unit "$ANYTLS_ID")" || ! systemctl is-active --quiet "$(anytls_unit "$ANYTLS_ID")"; then
    tui_error "AnyTLS did not start. Configuration was retained; use Status and diagnostics."
    return 1
  fi
  anytls_renewal_hook "$ANYTLS_ID" || return 1
  anytls_show "$ANYTLS_ID"
}
anytls_modify() {
  local id="$1" dir="$(anytls_dir "$1")" meta users padding private public sid backup
  meta="$dir/meta.json"; users="$(jq -c .users "$meta")"; private="$(jq -r '.reality_private_key//""' "$meta")"
  public="$(jq -r '.reality_public_key//""' "$meta")"; sid="$(jq -r '.reality_short_id//""' "$meta")"
  anytls_collect "$meta" || return 1
  [[ "$ANYTLS_ID" == "$id" ]] || { tui_error "Renaming is not supported."; return 1; }
  padding="$(anytls_padding_json "$ANYTLS_PADDING_MODE" "$ANYTLS_PADDING_TEXT")" || return 1
  if [[ "$ANYTLS_SECURITY" == reality && -z "$private" ]]; then anytls_generate_keys || return 1; private="$ANYTLS_PRIVATE"; public="$ANYTLS_PUBLIC"; sid="$ANYTLS_SID"; fi
  backup="$(mktemp -d /tmp/anytls-edit.XXXXXX)" || return 1
  cp -a "$dir/." "$backup/" || { rm -rf "$backup"; return 1; }
  [[ "$ANYTLS_SECURITY" != tls ]] || anytls_prepare_certificate "$dir" "$ANYTLS_CERT_MODE" "$ANYTLS_SNI" || { cp -a "$backup/." "$dir/"; rm -rf "$backup"; return 1; }
  anytls_write_meta "$meta" "$users" "$padding" "$private" "$public" "$sid" && anytls_commit "$id" || {
    cp -a "$backup/." "$dir/"; systemctl try-restart "$(anytls_unit "$id")" || true; rm -rf "$backup"; return 1;
  }
  rm -rf "$backup"
  anytls_renewal_hook "$id" || return 1
  anytls_show "$id"
}
anytls_replace_meta() {
  local id="$1" candidate="$2" meta="$(anytls_dir "$1")/meta.json" backup
  backup="$(mktemp /tmp/anytls-meta-old.XXXXXX)" || return 1
  cp -a "$meta" "$backup" || { rm -f "$backup"; return 1; }
  if ! install -m 0600 "$candidate" "$meta" || ! anytls_commit "$id"; then
    cp -a "$backup" "$meta"
    rm -f "$backup"
    return 1
  fi
  rm -f "$backup"
}
anytls_add_user() {
  local id="$1" meta="$(anytls_dir "$1")/meta.json" name password tmp rc
  name=$(whiptail --inputbox "New user name:" 10 60 "" 2>&1 >/dev/tty) || return 1
  anytls_valid_name "$name" || { tui_error "Invalid user name."; return 1; }
  jq -e --arg n "$name" 'any(.users[];.name==$n)' "$meta" >/dev/null && { tui_error "User exists."; return 1; }
  password=$(whiptail --inputbox "Password (blank = secure random):" 10 72 "" 2>&1 >/dev/tty) || return 1
  [[ -n "$password" ]] || password="$(openssl rand -base64 24 | tr -d '\n')"
  anytls_valid_password "$password" || { tui_error "Password is empty, too long or contains control characters."; return 1; }
  jq -e --arg p "$password" 'any(.users[];.password==$p)' "$meta" >/dev/null && { tui_error "Password is already assigned to another user."; return 1; }
  tmp="$(mktemp /tmp/anytls-meta.XXXXXX)" || return 1
  jq --arg n "$name" --arg p "$password" '.users += [{name:$n,password:$p}]' "$meta" >"$tmp" &&
    anytls_replace_meta "$id" "$tmp"; rc=$?; rm -f "$tmp"; return "$rc"
}
anytls_remove_user() {
  local id="$1" meta="$(anytls_dir "$1")/meta.json" name tmp rc
  [[ "$(jq '.users|length' "$meta")" -gt 1 ]] || { tui_error "At least one user must remain."; return 1; }
  local -a rows=(); while read -r name; do rows+=("$name" ""); done < <(jq -r '.users[].name' "$meta")
  name=$(whiptail --title "Remove user" --menu "Select:" 20 68 10 "${rows[@]}" 2>&1 >/dev/tty) || return 1
  tmp="$(mktemp /tmp/anytls-meta.XXXXXX)" || return 1
  jq --arg n "$name" '.users|=map(select(.name!=$n))' "$meta" >"$tmp" &&
    anytls_replace_meta "$id" "$tmp"; rc=$?; rm -f "$tmp"; return "$rc"
}
anytls_client_json() {
  jq -n --slurpfile m "$1" --arg p "$2" '$m[0] as $x|{log:{level:"warn"},inbounds:[{type:"mixed",tag:"local",listen:"127.0.0.1",listen_port:1080}],outbounds:[{
    type:"anytls",tag:"proxy",server:$x.address,server_port:$x.port,password:$p,
    idle_session_check_interval:$x.idle_session_check_interval,idle_session_timeout:$x.idle_session_timeout,
    min_idle_session:$x.min_idle_session,client_metadata:$x.client_metadata,
    tls:({enabled:true,server_name:$x.sni,insecure:$x.insecure,alpn:$x.alpn,
      min_version:$x.min_tls_version,max_version:$x.max_tls_version,handshake_timeout:$x.handshake_timeout}+
      if $x.security=="reality" then {insecure:false,min_version:"1.3",max_version:"1.3",utls:{enabled:true,fingerprint:($x.fingerprint//"chrome")},reality:{enabled:true,public_key:$x.reality_public_key,short_id:$x.reality_short_id}} else {} end)}],
    route:{final:"proxy"}}'
}
anytls_certificate_pin() {
  local config_file="$1" cert_path fingerprint
  cert_path="$(jq -er '.inbounds[0].tls.certificate_path // empty' "$config_file" 2>/dev/null)" || {
    echo "Could not find this AnyTLS config's TLS certificate path." >&2; return 1
  }
  [[ "$cert_path" == /* ]] || cert_path="$(dirname "$config_file")/$cert_path"
  fingerprint="$(openssl x509 -in "$cert_path" -noout -fingerprint -sha256 2>/dev/null)" || {
    echo "Could not read this AnyTLS config's TLS certificate for pcs." >&2; return 1
  }
  fingerprint="${fingerprint#*=}"
  fingerprint="${fingerprint//:/}"
  fingerprint="${fingerprint,,}"
  [[ "$fingerprint" =~ ^[0-9a-f]{64}$ ]] || {
    echo "Invalid AnyTLS certificate SHA-256 fingerprint." >&2; return 1
  }
  printf '%s\n' "$fingerprint"
}
anytls_show() (
  umask 077
  local id="$1" dir="$(anytls_dir "$1")" meta host name password auth tag query link
  meta="$dir/meta.json"
  local work pcs="" uri_path="/"
  if [[ "$(jq -r .security "$meta")" == tls ]]; then
    pcs="$(anytls_certificate_pin "$dir/config.json")" || return 1
  fi
  work="$(mktemp -d "$dir/.clients.XXXXXX")" || return 1
  trap 'rm -rf "$work"' EXIT
  mkdir "$work/clients" || return 1
  : >"$work/links.txt"
  host="$(jq -r .address "$meta")"; [[ "$host" == *:* ]] && host="[$host]"
  local row
  while IFS= read -r row; do
    name="$(jq -r .name <<<"$row")"; password="$(jq -r .password <<<"$row")"
    auth="$(jq -rn --arg v "$password" '$v|@uri')"; tag="$(jq -rn --arg v "$name" '$v|@uri')"
    query="sni=$(jq -rn --arg v "$(jq -r .sni "$meta")" '$v|@uri')&insecure=$([[ "$(jq -r '(.security=="tls") and (.insecure==true)' "$meta")" == true ]] && echo 1 || echo 0)"
    if [[ "$(jq -r .security "$meta")" == reality ]]; then
      uri_path=""
      query="$(jq -r '[
        ["idle_session_check_interval", (.idle_session_check_interval // "30s")],
        ["idle_session_timeout", (.idle_session_timeout // "30s")],
        ["min_idle_session", (.min_idle_session // 0)],
        ["security", "reality"], ["sni", .sni],
        ["fp", (.fingerprint // "chrome")],
        ["pbk", .reality_public_key], ["sid", .reality_short_id]
      ] | map(.[0] + "=" + (.[1] | tostring | @uri)) | join("&")' "$meta")" || return 1
    fi
    [[ -z "$pcs" ]] || query="$query&pcs=$pcs"
    link="anytls://$auth@$host:$(jq -r .port "$meta")$uri_path?$query#$tag"; printf '%s\n' "$link" | tee -a "$work/links.txt"
    anytls_client_json "$meta" "$password" >"$work/clients/$name.json" || return 1
  done < <(jq -c '.users[]' "$meta")
  [[ ! -d "$dir/clients" ]] || mv "$dir/clients" "$work/old-clients" || return 1
  mv "$work/clients" "$dir/clients" || { [[ ! -d "$work/old-clients" ]] || mv "$work/old-clients" "$dir/clients"; return 1; }
  mv "$work/links.txt" "$dir/links.txt" || return 1
  echo; echo "Client JSON files: $dir/clients"
  if [[ "$(jq -r .security "$meta")" == reality ]]; then
    echo "AnyTLS+Reality requires client support. URI import may silently drop Reality settings."
    echo "Use the client JSON with a compatible sing-box core; local SOCKS/HTTP proxy: 127.0.0.1:1080."
    while IFS= read -r name; do
      echo "----- Client JSON: $name -----"
      cat "$dir/clients/$name.json"
    done < <(jq -r '.users[].name' "$meta")
  fi
  return 0
)
anytls_status() {
  systemctl --no-pager --full status "$(anytls_unit "$1")" || true
  "$ANYTLS_BINARY" check -c "$(anytls_dir "$1")/config.json" || true
  journalctl -u "$(anytls_unit "$1")" -n 30 --no-pager || true
  anytls_reality_diagnostics "$(anytls_dir "$1")/config.json"
}
anytls_reality_diagnostics() {
  python3 - "$1" <<'PY_ANYTLS_TARGET'
import json, socket, ssl, sys
with open(sys.argv[1]) as f:
    inbound = json.load(f)['inbounds'][0]
tls = inbound['tls']
reality = tls.get('reality', {})
if not reality.get('enabled'):
    sys.exit(0)
target = reality['handshake']
host, port = target['server'], target['server_port']
sni = tls['server_name']
print(f'Reality target test: {host}:{port}, SNI={sni}', flush=True)
try:
    ctx = ssl.create_default_context()
    ctx.minimum_version = ssl.TLSVersion.TLSv1_3
    ctx.maximum_version = ssl.TLSVersion.TLSv1_3
    ctx.set_alpn_protocols(tls.get('alpn') or ['h2', 'http/1.1'])
    with socket.create_connection((host, port), timeout=10) as raw:
        with ctx.wrap_socket(raw, server_hostname=sni) as conn:
            print(f'Target reachable; certificate verified; {conn.version()}; ALPN={conn.selected_alpn_protocol()}')
    print('This checks the camouflage target only, not client authentication or the complete tunnel.')
except (OSError, ssl.SSLError, ValueError) as e:
    print(f'Target test failed: {e}')
    print('Check target/SNI, target port, DNS, outbound connectivity and system time.')
print('Client must support AnyTLS + Reality, with uTLS, matching public key and Short ID.')
print('If URI import loses these fields, import the generated client JSON instead.')
PY_ANYTLS_TARGET
}
anytls_delete() {
  local answer
  answer=$(whiptail --inputbox "Type $1 to delete:" 10 64 "" 2>&1 >/dev/tty) || return 1
  [[ "$answer" == "$1" ]] || return 1
  systemctl disable --now "$(anytls_unit "$1")" >/dev/null 2>&1 || true
  rm -f "/etc/letsencrypt/renewal-hooks/deploy/gecko-anytls-$1"
  rm -f "/etc/systemd/system/$(anytls_unit "$1")"; rm -rf "$(anytls_dir "$1")"; systemctl daemon-reload
}
anytls_action() { systemctl "$2" "$(anytls_unit "$1")"; }
anytls_chosen() { local fn="$1" id; shift; id="$(anytls_select)" || return 1; "$fn" "$id" "$@"; }
anytls_update() (
  local backup id failed=false
  backup="$(mktemp -d /tmp/anytls-core-backup.XXXXXX)" || return 1
  trap 'rm -rf "$backup"' EXIT
  [[ ! -x "$ANYTLS_BINARY" ]] || cp -a "$ANYTLS_BINARY" "$backup/core" || return 1
  install_core AT || { [[ ! -f "$backup/core" ]] || install -m 0755 "$backup/core" "$ANYTLS_BINARY"; return 1; }
  while read -r id; do
    anytls_validate_instance "$id" || failed=true
  done < <(anytls_ids)
  if [[ "$failed" == true ]]; then
    [[ ! -f "$backup/core" ]] || install -m 0755 "$backup/core" "$ANYTLS_BINARY"
    tui_error "New core rejected a config; previous core restored."
    return 1
  fi
  while read -r id; do
    systemctl is-active --quiet "$(anytls_unit "$id")" && touch "$backup/active-$id"
  done < <(anytls_ids)
  while read -r id; do
    systemctl try-restart "$(anytls_unit "$id")" || failed=true
  done < <(anytls_ids)
  if [[ "$failed" == true ]]; then
    [[ ! -f "$backup/core" ]] || install -m 0755 "$backup/core" "$ANYTLS_BINARY"
    while read -r id; do [[ ! -f "$backup/active-$id" ]] || systemctl restart "$(anytls_unit "$id")" || true; done < <(anytls_ids)
    return 1
  fi
)
anytls_warp_refresh_all() {
  local id failed=false; while read -r id; do anytls_commit "$id" || failed=true; done < <(anytls_ids)
  [[ "$failed" == false ]]
}
anytls_menu() {
  anytls_prerequisites || return 1
  local c
  while true; do
    c=$(whiptail --title "AnyTLS [sing-box-extended]" --menu "Independent TLS / Reality configs." 25 88 13 \
      1 "Create config" 2 "Edit config" 3 "Add user" 4 "Remove user" 5 "Show links and client JSON" \
      6 "Update core" 7 "Delete config" 8 "Status and diagnostics" 9 "Start" 10 "Stop" 11 "Restart" 12 "Rotate Reality keys / Short ID" 0 "Back" 2>&1 >/dev/tty) || return
    case "$c" in 1) anytls_create;; 2) anytls_chosen anytls_modify;; 3) anytls_chosen anytls_add_user;;
      4) anytls_chosen anytls_remove_user;; 5) anytls_chosen anytls_show;; 6) anytls_update;;
      7) anytls_chosen anytls_delete;; 8) anytls_chosen anytls_status;; 9) anytls_chosen anytls_action start;;
      10) anytls_chosen anytls_action stop;; 11) anytls_chosen anytls_action restart;; 12) anytls_chosen anytls_rotate_keys;; 0) return;; esac
    read -rp "Press Enter to return to AnyTLS menu..."
  done
}

# ---- Swap management ----
GECKO_SWAP_FILE="/swapfile"
GECKO_SWAP_SYSCTL="/etc/sysctl.d/99-zz-gecko-swap.conf"

gecko_swap_is_active() {
  swapon --noheadings --raw --output NAME 2>/dev/null | grep -Fxq "$GECKO_SWAP_FILE"
}

gecko_swap_status() {
  clear
  echo "======================================================="
  echo " GECKO Swap Status"
  echo "======================================================="
  free -h
  echo
  swapon --show 2>/dev/null || true
  echo
  echo "vm.swappiness: $(sysctl -n vm.swappiness 2>/dev/null || echo unknown)"
  if [ -f "$GECKO_SWAP_FILE" ]; then
    echo "Managed file : $GECKO_SWAP_FILE ($(du -h "$GECKO_SWAP_FILE" 2>/dev/null | awk '{print $1}'))"
  else
    echo "Managed file : not installed"
  fi
}

gecko_swap_create() {
  clear
  echo "======================================================="
  echo " Create GECKO Swap File"
  echo "======================================================="
  echo "Swap will use vm.swappiness=10, so Linux strongly prefers"
  echo "physical RAM and uses swap only under heavy memory pressure."
  echo "======================================================="

  [ "$(id -u)" -eq 0 ] || { echo "Please run as root."; return 1; }
  command -v mkswap >/dev/null 2>&1 || { echo "mkswap is not installed (package: util-linux)."; return 1; }

  if gecko_swap_is_active; then
    echo "$GECKO_SWAP_FILE is already active. Remove it from this menu before changing its size."
    return 1
  fi
  if [ -e "$GECKO_SWAP_FILE" ]; then
    echo "$GECKO_SWAP_FILE already exists but is not an active GECKO swap file."
    echo "It was not overwritten. Move or remove it manually, then try again."
    return 1
  fi

  local size_gb size_bytes available_bytes reserve_bytes backup_fstab=""
  read -rp "Enter swap size in GB (whole number, e.g. 2): " size_gb
  if ! [[ "$size_gb" =~ ^[1-9][0-9]*$ ]] || [ "$size_gb" -gt 1024 ]; then
    echo "Invalid size. Enter a whole number from 1 to 1024 GB."
    return 1
  fi
  size_bytes=$((size_gb * 1024 * 1024 * 1024))
  available_bytes=$(df --output=avail -B1 / | awk 'NR==2 {print $1}')
  reserve_bytes=$((512 * 1024 * 1024))
  if ! [[ "$available_bytes" =~ ^[0-9]+$ ]] || [ "$available_bytes" -lt $((size_bytes + reserve_bytes)) ]; then
    echo "Not enough free disk space. At least ${size_gb} GB plus 512 MB reserve is required."
    return 1
  fi

  echo "Creating ${size_gb} GB swap file..."
  if ! fallocate -l "${size_gb}G" "$GECKO_SWAP_FILE" 2>/dev/null; then
    dd if=/dev/zero of="$GECKO_SWAP_FILE" bs=1M count=$((size_gb * 1024)) status=progress || {
      rm -f "$GECKO_SWAP_FILE"
      echo "Could not allocate the swap file."
      return 1
    }
  fi
  chmod 600 "$GECKO_SWAP_FILE"
  if ! mkswap "$GECKO_SWAP_FILE" >/dev/null || ! swapon "$GECKO_SWAP_FILE"; then
    swapoff "$GECKO_SWAP_FILE" >/dev/null 2>&1 || true
    rm -f "$GECKO_SWAP_FILE"
    echo "Could not initialize or activate swap. Changes were rolled back."
    return 1
  fi

  backup_fstab="/etc/fstab.gecko-swap.$(date +%Y%m%d-%H%M%S).bak"
  if ! cp -a /etc/fstab "$backup_fstab"; then
    swapoff "$GECKO_SWAP_FILE" >/dev/null 2>&1 || true
    rm -f "$GECKO_SWAP_FILE"
    echo "Could not back up /etc/fstab. Changes were rolled back."
    return 1
  fi
  if ! grep -Eq '^[[:space:]]*/swapfile[[:space:]]+none[[:space:]]+swap([[:space:]]|$)' /etc/fstab; then
    if ! printf '%s\n' '/swapfile none swap sw 0 0' >> /etc/fstab; then
      cp -a "$backup_fstab" /etc/fstab
      swapoff "$GECKO_SWAP_FILE" >/dev/null 2>&1 || true
      rm -f "$GECKO_SWAP_FILE"
      echo "Could not update /etc/fstab. Changes were rolled back."
      return 1
    fi
  fi
  if ! cat > "$GECKO_SWAP_SYSCTL" <<'EOF_GECKO_SWAP_SYSCTL'
# Prefer physical RAM; keep a small safety margin before severe memory pressure.
vm.swappiness = 10
EOF_GECKO_SWAP_SYSCTL
  then
    cp -a "$backup_fstab" /etc/fstab
    swapoff "$GECKO_SWAP_FILE" >/dev/null 2>&1 || true
    rm -f "$GECKO_SWAP_FILE" "$GECKO_SWAP_SYSCTL"
    echo "Could not save the swappiness setting. Changes were rolled back."
    return 1
  fi
  if ! sysctl -w vm.swappiness=10 >/dev/null; then
    cp -a "$backup_fstab" /etc/fstab
    swapoff "$GECKO_SWAP_FILE" >/dev/null 2>&1 || true
    rm -f "$GECKO_SWAP_FILE" "$GECKO_SWAP_SYSCTL"
    echo "Could not apply swappiness. Changes were rolled back."
    return 1
  fi

  echo "Swap created and enabled successfully."
  echo "Size          : ${size_gb} GB"
  echo "Swappiness    : 10"
  echo "fstab backup  : $backup_fstab"
}

gecko_swap_remove() {
  clear
  echo "======================================================="
  echo " Remove GECKO Swap File"
  echo "======================================================="
  [ "$(id -u)" -eq 0 ] || { echo "Please run as root."; return 1; }
  [ -e "$GECKO_SWAP_FILE" ] || { echo "GECKO swap file is not installed."; return 0; }
  read -rp "Disable and remove $GECKO_SWAP_FILE? [y/N]: " confirm
  case "$confirm" in y|Y|yes|YES|Yes) ;; *) echo "Cancelled."; return 0 ;; esac

  if gecko_swap_is_active && ! swapoff "$GECKO_SWAP_FILE"; then
    echo "Swap could not be disabled, usually because RAM is insufficient. Nothing was removed."
    return 1
  fi
  local remove_backup
  remove_backup="/etc/fstab.gecko-swap-remove.$(date +%Y%m%d-%H%M%S).bak"
  if ! cp -a /etc/fstab "$remove_backup" ||
     ! sed -Ei '\#^[[:space:]]*/swapfile[[:space:]]+none[[:space:]]+swap([[:space:]]|$)#d' /etc/fstab; then
    [ -f "$remove_backup" ] && cp -a "$remove_backup" /etc/fstab
    swapon "$GECKO_SWAP_FILE" >/dev/null 2>&1 || true
    echo "Could not update /etc/fstab. The swap file was not removed."
    return 1
  fi
  rm -f "$GECKO_SWAP_FILE" "$GECKO_SWAP_SYSCTL"
  sysctl -w vm.swappiness=10 >/dev/null 2>&1 || true
  echo "GECKO swap file was removed."
}

gecko_swap_menu() {
  while true; do
    clear
    echo "======================================================="
    echo " GECKO Swap RAM Menu"
    echo "======================================================="
    echo " 1) Create swap with a custom size"
    echo " 2) Show swap and memory status"
    echo " 3) Remove GECKO swap"
    echo " 0) Back"
    echo "======================================================="
    read -rp "Choose: " GECKO_SWAP_CHOICE
    case "$GECKO_SWAP_CHOICE" in
      1) gecko_swap_create; read -rp "Press Enter to return to menu..." ;;
      2) gecko_swap_status; read -rp "Press Enter to return to menu..." ;;
      3) gecko_swap_remove; read -rp "Press Enter to return to menu..." ;;
      0) return ;;
      *) echo "Invalid choice."; sleep 1 ;;
    esac
  done
}

if ! gecko_apply_log_protection; then
  echo "WARNING: GECKO could not fully apply log cleanup and error-only Hysteria logging." >&2
fi

while true; do
  echo "
â•­â”â”â”â•®â•±â•±â•±â•±â•±â•±â•±â•±â•±â•­â”â”â•®â•±â•±â•±â•±â•±â•±â•±â•­â”â”â”â•®â•±â•±â•±â•±â•±â•­â”â•®â•±â•±â•±â•±â•­â”â”â•®â•±â•±â•±â•±â•±â•­â•®â•±â•±â•±â•­â•®â•­â•®
â”ƒâ•­â”â•®â”ƒâ•±â•±â•±â•±â•±â•±â•±â•±â•±â”ƒâ•­â•®â”ƒâ•±â•±â•±â•±â•±â•±â•±â”ƒâ•­â”â•®â”ƒâ•±â•±â•±â•±â•±â”ƒâ•­â•¯â•±â•±â•±â•±â•°â”«â”£â•¯â•±â•±â•±â•±â•­â•¯â•°â•®â•±â•±â”ƒâ”ƒâ”ƒâ”ƒ
â”ƒâ•°â”â”â”³â”³â”â•®â•­â”â”â•®â•±â•±â”ƒâ•°â•¯â•°â”³â”â”â”³â•®â•­â•®â”ƒâ”ƒâ•±â•°â•‹â”â”â”³â”â”³â•¯â•°â”³â”³â”â”â•®â•±â”ƒâ”ƒâ•­â”â•®â•­â”â”»â•®â•­â•‹â”â”â”«â”ƒâ”ƒâ”ƒâ•­â”â”â”³â”â•®
â•°â”â”â•®â”£â”«â•­â•®â”«â•­â•®â”£â”â”â”«â•­â”â•®â”ƒâ•­â•®â”£â•‹â•‹â•¯â”ƒâ”ƒâ•±â•­â”«â•­â•®â”ƒâ•­â•‹â•®â•­â•‹â”«â•­â•®â”ƒâ•±â”ƒâ”ƒâ”ƒâ•­â•®â”«â”â”â”«â”ƒâ”ƒâ•­â•®â”ƒâ”ƒâ”ƒâ”ƒâ”ƒâ”ƒâ”â”«â•­â•¯
â”ƒâ•°â”â•¯â”ƒâ”ƒâ”ƒâ”ƒâ”ƒâ•°â•¯â”£â”â”â”«â•°â”â•¯â”ƒâ•°â•¯â”£â•‹â•‹â•®â”ƒâ•°â”â•¯â”ƒâ•°â•¯â”ƒâ”ƒâ”ƒâ”ƒâ”ƒâ”ƒâ”ƒâ•°â•¯â”ƒâ•­â”«â”£â”«â”ƒâ”ƒâ”£â”â”â”ƒâ•°â”«â•­â•®â”ƒâ•°â”«â•°â”«â”ƒâ”â”«â”ƒ
â•°â”â”â”â”»â”»â•¯â•°â”»â”â•®â”ƒâ•±â•±â•°â”â”â”â”»â”â”â”»â•¯â•°â•¯â•°â”â”â”â”»â”â”â”»â•¯â•°â”»â•¯â•°â”»â”â•®â”ƒâ•°â”â”â”»â•¯â•°â”»â”â”â”»â”â”»â•¯â•°â”»â”â”»â”â”»â”â”â”»â•¯
â•±â•±â•±â•±â•±â•±â•±â•±â•­â”â•¯â”ƒâ•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•­â”â•¯â”ƒ
â•±â•±â•±â•±â•±â•±â•±â•±â•°â”â”â•¯â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•±â•°â”â”â•¯V6.1.0"

  echo "By theTCS"

  echo

  echo "#######################################################"
  echo "Operating System: $SYS"
  echo "Kernel: $KERNEL"
  echo "Architecture: $ARCHITECTURE"
  echo "Virtualization: $VIRT"
  echo "======================================================="
  echo "CPU Usage: $cpu_usage%"
  echo "Memory Usage: $memory_usage%"
  echo "Storage Usage: $storage_usage%"
  echo "======================================================="
  echo "IPv4: $WAN4"
  echo "IPv6: $WAN6"
  echo "Country/ISP: $COUNTRY $ISP"
  echo "======================================================="
  for process_info in "${processes[@]}"; do
    IFS=":" read -r process_name custom_name json_file <<<"$process_info"
    check_and_display_process_status "$process_name" "$custom_name" "$json_file"
  done
  echo "#######################################################"

  echo

  echo "
â–’â–ˆâ–€â–€â–€â–ˆ â–ˆâ–€â–€ â–ˆâ–‘â–‘ â–ˆâ–€â–€ â–ˆâ–€â–€ â–€â–€â–ˆâ–€â–€ ã€€ â–ˆâ–€â–„â–€â–ˆ â–ˆâ–€â–€ â–ˆâ–€â–€â–„ â–ˆâ–‘â–‘â–ˆ ã€€ â–„ 
â–‘â–€â–€â–€â–„â–„ â–ˆâ–€â–€ â–ˆâ–‘â–‘ â–ˆâ–€â–€ â–ˆâ–‘â–‘ â–‘â–‘â–ˆâ–‘â–‘ ã€€ â–ˆâ–‘â–€â–‘â–ˆ â–ˆâ–€â–€ â–ˆâ–‘â–‘â–ˆ â–ˆâ–‘â–‘â–ˆ ã€€ â–‘ 
â–’â–ˆâ–„â–„â–„â–ˆ â–€â–€â–€ â–€â–€â–€ â–€â–€â–€ â–€â–€â–€ â–‘â–‘â–€â–‘â–‘ ã€€ â–€â–‘â–‘â–‘â–€ â–€â–€â–€ â–€â–‘â–‘â–€ â–‘â–€â–€â–€ ã€€ â–€"

  echo

  echo

  echo -e "1)  \e[93mTUI Menu\e[0m"
  echo -e "2)  \e[93mLegacy Menu\e[0m"
  echo -e "3)  \e[96mHysteria2 + Gecko / Salamander + Masquerade / Realms [Core: $(hysteria_core_version)]\e[0m"
  echo -e "4)  \e[92mApply Optimize 10 + 12 (Network + System Limits)\e[0m"
  echo -e "5)  \e[96mHysteria2 Gecko Port Hop Menu (Kharej only)\e[0m"
  echo -e "6)  \e[93mGECKO WARP Proxy Outbound Menu\e[0m"
  echo -e "7)  \e[96mGECKO Relay Tunnel Menu (Iran <-> Kharej)\e[0m"
  echo -e "8)  \e[93mGOST Multi-Tunnel Menu\e[0m"
  echo -e "9)  \e[91mCSF Firewall Menu\e[0m"
  echo -e "10) \e[96mCustom SOCKS5 Outbound (all service traffic)\e[0m"
  echo -e "11) \e[92mSwap RAM Management (custom size, RAM-first)\e[0m"
  echo -e "12) \e[96mMieru Protocol [Core: sing-box-extended]\e[0m"
  echo -e "13) \e[96mAnyTLS Multi-Config [Core: sing-box-extended | TLS / Reality]\e[0m"
  echo -e "14) \e[91mDisable IPv6 (sysctl + GRUB)\e[0m"
  echo -e "15) \e[96mFind the best tunnel\e[0m"
  echo -e "0)  \e[95mExit\e[0m"

  read -p "Enter your choice: " user_choice

  case $user_choice in

  1)
    clear    
    tui
    ;;
  2)
    check_dep
    clear
    legacy
    ;;
  3)
    if [ -f /etc/systemd/system/hysteria2-gecko.service ] || [ -f /etc/hysteria2/server.yaml ]; then
      clear
      echo "======================================================="
      echo " Hysteria2 Gecko / Salamander is already installed."
      echo "======================================================="
      echo " 1) Update Core only (Current: $(hysteria_core_version))"
      echo " 2) Reinstall / Repair Hysteria2 + Gecko / Salamander"
      echo " 3) Uninstall"
      echo " 4) Hysteria 2 Realms"
      echo " 0) Cancel"
      echo "======================================================="
      read -rp "Choose: " HY2_MANAGE_CHOICE
      case "$HY2_MANAGE_CHOICE" in
        1) clear; update_hysteria2_gecko_core ;;
        2) clear; install_hysteria2_gecko_v292 ;;
        3) clear; uninstall_hysteria2_gecko_v292 ;;
        4) clear; hysteria2_realm_menu ;;
        *) echo "Cancelled." ;;
      esac
    else
      clear
      echo " 1) Install Hysteria2 Gecko / Salamander (direct)"
      echo " 4) Hysteria 2 Realms"
      echo " 0) Cancel"
      read -rp "Choose: " HY2_MANAGE_CHOICE
      case "$HY2_MANAGE_CHOICE" in
        1) install_hysteria2_gecko_v292 ;;
        4) hysteria2_realm_menu ;;
        *) echo "Cancelled." ;;
      esac
    fi
    read -rp "Press Enter to return to menu..."
    ;;
  4)
    clear
    apply_hy2_network_and_limits_optimize
    read -rp "Press Enter to return to menu..."
    ;;
  5)
    clear
    hysteria2_gecko_porthop_menu
    ;;
  6)
    clear
    gecko_warp_proxy_menu
    ;;
  7)
    clear
    gecko_relay_tunnel_menu
    ;;
  8)
    clear
    gost_multi_menu
    ;;
  9)
    clear
    csf_menu
    ;;
  10)
    clear
    gecko_socks_menu
    ;;
  11)
    clear
    gecko_swap_menu
    ;;
  12)
    clear
    mieru_menu
    ;;
  13)
    clear
    anytls_menu
    ;;
  14)
    clear
    hy2_disable_ipv6 || true
    read -rp "Press Enter to return to menu..."
    ;;
  15)
    clear
    gecko_find_best_tunnel
    read -rp "Press Enter to return to menu..."
    ;;
  0)
    clear
    echo "Exiting."
    exit 0
    ;;
  *)
    echo "Invalid choice. Please select a valid option."
    ;;
  esac
done



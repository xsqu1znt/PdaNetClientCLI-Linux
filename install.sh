#!/usr/bin/env bash
set -Eeuo pipefail

readonly PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly SYSTEM_SOURCE_DIR="$PROJECT_DIR/system/etc"
readonly SYSTEM_BIN_DIR="/usr/local/bin"
readonly SYSTEM_LIBEXEC_DIR="/usr/local/libexec"
readonly SUDOERS_FILE="/etc/sudoers.d/pdanet"
readonly USER_BIN_DIR="${PDANET_INSTALL_BIN_DIR:-$HOME/.local/bin}"
readonly USER_LIBEXEC_DIR="${PDANET_INSTALL_LIBEXEC_DIR:-$HOME/.local/libexec}"

info() {
  printf '==> %s\n' "$*"
}

ok() {
  printf '  OK  %s\n' "$*"
}

warn() {
  printf '  !!  %s\n' "$*" >&2
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Usage: ./install.sh [OPTIONS]

Installs PdaNet and all of its runtime dependencies.

Options:
  --skip-packages    Do not install or verify distribution packages
  --skip-system      Install only user-local files under ~/.local (no /etc or sudoers)
  --no-passwordless  Do not install the passwordless sudoers rule for pdanet
  -h, --help         Show this help
EOF
}

run_as_root() {
  if (( EUID == 0 )); then
    "$@"
  else
    command -v sudo >/dev/null 2>&1 \
      || die "sudo is required to install packages or system files (or run as root)."
    sudo -- "$@"
  fi
}

find_visudo() {
  if command -v visudo >/dev/null 2>&1; then
    command -v visudo
  elif [[ -x /usr/sbin/visudo ]]; then
    printf '%s\n' /usr/sbin/visudo
  elif [[ -x /sbin/visudo ]]; then
    printf '%s\n' /sbin/visudo
  else
    return 1
  fi
}

install_sudoers_rule() {
  local target_user="${1:-}"
  local principal=""
  local visudo_bin tmp_file

  if [[ -n "$target_user" && "$target_user" != root ]]; then
    [[ "$target_user" =~ ^[a-z_][a-z0-9_-]*\$?$ ]] \
      || die "Invalid target username for sudoers rule: $target_user"
    id -u "$target_user" >/dev/null 2>&1 \
      || die "User does not exist: $target_user"
    principal="$target_user"
  elif getent group wheel >/dev/null 2>&1; then
    principal="%wheel"
  elif getent group sudo >/dev/null 2>&1; then
    principal="%sudo"
  else
    warn "Could not determine a non-root user or admin group; skipping $SUDOERS_FILE."
    return
  fi

  visudo_bin="$(find_visudo)" \
    || die "visudo is required to validate $SUDOERS_FILE."

  install -d -m 0750 -o root -g root /etc/sudoers.d
  tmp_file="$(mktemp /tmp/pdanet-sudoers.XXXXXX)"
  trap 'rm -f -- "${tmp_file:-}"' EXIT RETURN
  chmod 0440 "$tmp_file"

  cat > "$tmp_file" <<EOF
# Managed by pdanet-cli
Defaults!${SYSTEM_BIN_DIR}/pdanet env_reset
${principal} ALL=(root) NOPASSWD: ${SYSTEM_BIN_DIR}/pdanet on, ${SYSTEM_BIN_DIR}/pdanet off, ${SYSTEM_BIN_DIR}/pdanet restart, ${SYSTEM_BIN_DIR}/pdanet usb on, ${SYSTEM_BIN_DIR}/pdanet usb on --serial *, ${SYSTEM_BIN_DIR}/pdanet usb off
EOF

  "$visudo_bin" -cf "$tmp_file" >/dev/null \
    || die "Generated sudoers rule failed visudo validation."

  install -m 0440 -o root -g root "$tmp_file" "$SUDOERS_FILE"
  rm -f -- "$tmp_file"
  tmp_file=""
  trap - EXIT RETURN
  ok "Configured passwordless sudo for $principal ($SUDOERS_FILE)."
}

install_system_files() {
  local target_user=""
  local passwordless=1

  (( EUID == 0 )) || die "--install-system must run as root."
  export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  [[ -d "$SYSTEM_SOURCE_DIR" ]] || die "Missing system source directory."

  while (( $# > 0 )); do
    case "$1" in
      --user)
        (( $# >= 2 )) || die "--user requires a username."
        target_user="$2"
        shift
        ;;
      --no-passwordless)
        passwordless=0
        ;;
      *)
        die "Unknown --install-system option: $1"
        ;;
    esac
    shift
  done

  if [[ -z "$target_user" && -n "${SUDO_USER:-}" && "${SUDO_USER:-}" != root ]]; then
    target_user="$SUDO_USER"
  fi

  install -d -m 0755 -o root -g root "$SYSTEM_BIN_DIR" "$SYSTEM_LIBEXEC_DIR"
  [[ ! -L "$SYSTEM_BIN_DIR/pdanet" ]] || unlink -- "$SYSTEM_BIN_DIR/pdanet"
  [[ ! -L "$SYSTEM_LIBEXEC_DIR/pdanet-usb-helper" ]] \
    || unlink -- "$SYSTEM_LIBEXEC_DIR/pdanet-usb-helper"
  install -m 0755 -o root -g root \
    "$PROJECT_DIR/bin/pdanet" \
    "$SYSTEM_BIN_DIR/pdanet"
  install -m 0755 -o root -g root \
    "$PROJECT_DIR/libexec/pdanet-usb-helper" \
    "$SYSTEM_LIBEXEC_DIR/pdanet-usb-helper"
  ok "Installed root-owned pdanet and USB helper under /usr/local."

  install -D -m 0644 -o root -g root \
    "$SYSTEM_SOURCE_DIR/nftables-pdanet.nft" \
    /etc/nftables-pdanet.nft
  install -D -m 0644 -o root -g root \
    "$SYSTEM_SOURCE_DIR/redsocks-pdanet.conf" \
    /etc/redsocks-pdanet.conf
  install -D -m 0644 -o root -g root \
    "$SYSTEM_SOURCE_DIR/dnscrypt-proxy-pdanet.toml" \
    /etc/dnscrypt-proxy-pdanet.toml
  install -D -m 0644 -o root -g root \
    "$SYSTEM_SOURCE_DIR/dnscrypt-proxy-pdanet-usb.toml" \
    /etc/dnscrypt-proxy-pdanet-usb.toml
  install -D -m 0644 -o root -g root \
    "$SYSTEM_SOURCE_DIR/systemd/system/pdanet-redsocks.service" \
    /etc/systemd/system/pdanet-redsocks.service
  install -D -m 0644 -o root -g root \
    "$SYSTEM_SOURCE_DIR/systemd/system/pdanet-dnscrypt.service" \
    /etc/systemd/system/pdanet-dnscrypt.service
  install -D -m 0644 -o root -g root \
    "$SYSTEM_SOURCE_DIR/systemd/system/pdanet-usb-dnscrypt.service" \
    /etc/systemd/system/pdanet-usb-dnscrypt.service

  systemctl daemon-reload
  ok "Installed system configuration and refreshed systemd."

  if (( passwordless == 1 )); then
    install_sudoers_rule "$target_user"
  elif [[ -e "$SUDOERS_FILE" ]]; then
    rm -f -- "$SUDOERS_FILE"
    ok "Removed passwordless sudoers rule ($SUDOERS_FILE)."
  fi
}

if [[ "${1:-}" == "--install-system" ]]; then
  shift
  install_system_files "$@"
  exit
fi

package_is_installed() {
  local manager="$1"
  local package="$2"

  case "$manager" in
    dnf) rpm -q "$package" >/dev/null 2>&1 ;;
    apt) dpkg-query -W -f='${Status}' "$package" 2>/dev/null \
      | grep -qx 'install ok installed' ;;
    pacman) pacman -Q "$package" >/dev/null 2>&1 ;;
  esac
}

install_dependencies() {
  local manager manager_path package
  local -a packages=()
  local -a missing=()

  if command -v dnf >/dev/null 2>&1; then
    manager="dnf"
    manager_path="$(command -v dnf)"
    packages=(
      android-tools bash coreutils curl dnscrypt-proxy gawk glibc grep
      iproute nftables python3 redsocks sudo systemd util-linux
    )
  elif command -v apt-get >/dev/null 2>&1; then
    manager="apt"
    manager_path="$(command -v apt-get)"
    packages=(
      adb bash coreutils curl dnscrypt-proxy gawk grep iproute2 libc-bin
      nftables python3 redsocks sudo systemd util-linux
    )
  elif command -v pacman >/dev/null 2>&1; then
    manager="pacman"
    manager_path="$(command -v pacman)"
    packages=(
      android-tools bash coreutils curl dnscrypt-proxy gawk glibc grep
      iproute2 nftables python redsocks sudo systemd util-linux
    )
  else
    die "Supported package manager not found (dnf, apt-get, or pacman)."
  fi

  for package in "${packages[@]}"; do
    package_is_installed "$manager" "$package" || missing+=("$package")
  done

  if (( ${#missing[@]} == 0 )); then
    ok "All required $manager packages are installed."
    return
  fi

  info "Installing missing packages with $manager: ${missing[*]}"
  case "$manager" in
    dnf)
      run_as_root "$manager_path" install -y "${missing[@]}"
      ;;
    apt)
      run_as_root "$manager_path" update
      run_as_root "$manager_path" install -y "${missing[@]}"
      ;;
    pacman)
      run_as_root "$manager_path" -S --needed --noconfirm "${missing[@]}"
      ;;
  esac
  ok "Installed required system packages."
}

install_user_files() {
  local command_target="$USER_BIN_DIR/pdanet"
  local helper_target="$USER_LIBEXEC_DIR/pdanet-usb-helper"

  mkdir -p -- "$USER_BIN_DIR" "$USER_LIBEXEC_DIR"

  # GNU Stow may have left a symlink to the former dotfiles package.
  [[ ! -L "$command_target" ]] || unlink -- "$command_target"
  [[ ! -L "$helper_target" ]] || unlink -- "$helper_target"

  install -m 0755 "$PROJECT_DIR/bin/pdanet" "$command_target"
  install -m 0755 \
    "$PROJECT_DIR/libexec/pdanet-usb-helper" \
    "$helper_target"
  ok "Installed pdanet and its USB helper under $USER_BIN_DIR and $USER_LIBEXEC_DIR."
}

cleanup_legacy_user_files() {
  local user_home="$HOME"
  local legacy_bin legacy_helper

  if (( EUID == 0 )) && [[ -n "${SUDO_USER:-}" && "${SUDO_USER:-}" != root ]]; then
    user_home="$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)"
    [[ -n "$user_home" ]] || return 0
  fi

  legacy_bin="${PDANET_INSTALL_BIN_DIR:-$user_home/.local/bin}/pdanet"
  legacy_helper="${PDANET_INSTALL_LIBEXEC_DIR:-$user_home/.local/libexec}/pdanet-usb-helper"

  if [[ "$legacy_bin" != "$SYSTEM_BIN_DIR/pdanet" ]] \
      && [[ -e "$legacy_bin" || -L "$legacy_bin" ]]; then
    rm -f -- "$legacy_bin"
    ok "Removed legacy user-local CLI copy ($legacy_bin)."
  fi
  if [[ "$legacy_helper" != "$SYSTEM_LIBEXEC_DIR/pdanet-usb-helper" ]] \
      && [[ -e "$legacy_helper" || -L "$legacy_helper" ]]; then
    rm -f -- "$legacy_helper"
    ok "Removed legacy user-local USB helper ($legacy_helper)."
  fi
}

verify_installation() {
  local bin_dir="$1"
  local libexec_dir="$2"
  local command_target="$bin_dir/pdanet"
  local helper_target="$libexec_dir/pdanet-usb-helper"
  local required
  local -a required_commands=(
    adb awk bash curl dnscrypt-proxy getent grep ip journalctl logger nft
    nohup python3 redsocks resolvectl ss sudo systemctl timeout
  )
  local -a missing_commands=()

  for required in "${required_commands[@]}"; do
    PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin" command -v "$required" >/dev/null 2>&1 \
      || missing_commands+=("$required")
  done
  (( ${#missing_commands[@]} == 0 )) \
    || die "Required commands are still missing: ${missing_commands[*]}"

  bash -n "$command_target"
  "$helper_target" --self-test
  ok "CLI syntax and USB protocol self-test passed."
}

skip_packages=0
skip_system=0
passwordless=1
while (( $# > 0 )); do
  case "$1" in
    --skip-packages) skip_packages=1 ;;
    --skip-system) skip_system=1 ;;
    --no-passwordless) passwordless=0 ;;
    -h|--help)
      usage
      exit
      ;;
    *)
      usage >&2
      die "Unknown option: $1"
      ;;
  esac
  shift
done

info "Installing PdaNet"
(( skip_packages == 1 )) || install_dependencies

if (( skip_system == 0 )); then
  install_user=""
  if (( EUID != 0 )); then
    install_user="$(id -un)"
  elif [[ -n "${SUDO_USER:-}" && "${SUDO_USER:-}" != root ]]; then
    install_user="$SUDO_USER"
  fi

  install_args=(--install-system)
  [[ -n "$install_user" ]] && install_args+=(--user "$install_user")
  (( passwordless == 1 )) || install_args+=(--no-passwordless)

  info "Installing PdaNet CLI and system configuration"
  run_as_root "$(command -v bash)" "$PROJECT_DIR/install.sh" "${install_args[@]}"
  cleanup_legacy_user_files
  verify_installation "$SYSTEM_BIN_DIR" "$SYSTEM_LIBEXEC_DIR"
  installed_bin_dir="$SYSTEM_BIN_DIR"
else
  install_user_files
  verify_installation "$USER_BIN_DIR" "$USER_LIBEXEC_DIR"
  installed_bin_dir="$USER_BIN_DIR"
fi

case ":$PATH:" in
  *":$installed_bin_dir:"*) ;;
  *) printf 'NOTE: Add %s to PATH to run pdanet directly.\n' "$installed_bin_dir" ;;
esac

printf '\nPdaNet installation complete.\n'
printf 'Safe USB check: pdanet usb test\n'
printf 'Enable USB:     pdanet usb\n'
printf 'Disable USB:    pdanet usb off\n'

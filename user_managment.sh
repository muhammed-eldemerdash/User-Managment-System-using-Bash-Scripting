#!/usr/bin/env bash
#
# User Management System (menu-driven)
# Requires: Linux with useradd/userdel/passwd/getent/chpasswd
# Usage: sudo ./user_mgmt.sh [--dry-run]
# Log file: /var/log/user_mgmt.log

set -euo pipefail

DRY_RUN=false
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=true

LOG_FILE="/var/log/user_mgmt.log"

# ---------- helpers ----------
color() { local c="$1"; shift; printf "\e[%sm%s\e[0m" "$c" "$*"; }
info()  { echo -e "$(color 36 "[INFO]") $*"; }
warn()  { echo -e "$(color 33 "[WARN]") $*"; }
err()   { echo -e "$(color 31 "[ERROR]") $*"; }
ok()    { echo -e "$(color 32 "[OK]") $*"; }
log()   { local msg="$*"; logger -t user_mgmt "$msg" || true; echo "$(date +'%F %T') $msg" >> "$LOG_FILE" 2>/dev/null || true; }

need_root() {
  if [[ $EUID -ne 0 ]]; then
    err "This script must be run as root. Try: sudo $0"
    exit 1
  fi
}

cmd() {
  # run a command or show it in dry-run
  if $DRY_RUN; then
    warn "[dry-run] $*"
  else
    eval "$@"
  fi
}

pause() { read -rp "Press Enter to continue..."; }

validate_username() {
  local u="$1"
  # POSIX-ish username: start with letter/underscore, then letters/nums/_/-
  [[ "$u" =~ ^[a-z_][a-z0-9_-]*$ ]] && [[ "${#u}" -ge 1 && "${#u}" -le 32 ]]
}

user_exists() { getent passwd "$1" >/dev/null 2>&1; }

prompt_secret() {
  local prompt="${1:-Password: }"
  local p1 p2
  while true; do
    read -rsp "$prompt" p1; echo
    read -rsp "Confirm password: " p2; echo
    if [[ "$p1" == "$p2" && -n "$p1" ]]; then
      printf "%s" "$p1"
      return 0
    fi
    err "Passwords do not match or empty. Try again."
  fi
}

# ---------- core actions ----------
add_user() {
  clear
  echo -e "$(color 1 'Add New User')"
  local username full_name shell home create_home groups pass force_change
  while true; do
    read -rp "Username: " username
    if ! validate_username "$username"; then
      err "Invalid username. Use lowercase letters, digits, _ or -, starting with a letter/_ (max 32 chars)."
      continue
    fi
    if user_exists "$username"; then
      err "User '$username' already exists."
      continue
    fi
    break
  done

  read -rp "Full name (GECOS, optional): " full_name
  read -rp "Login shell [/bin/bash]: " shell; shell="${shell:-/bin/bash}"
  read -rp "Home directory [/home/$username]: " home; home="${home:-/home/$username}"
  read -rp "Create home directory? [Y/n]: " create_home; create_home="${create_home:-Y}"
  read -rp "Supplementary groups (comma-separated, optional): " groups

  local passwd
  passwd="$(prompt_secret 'Initial password: ')"
  read -rp "Force password change at first login? [Y/n]: " force_change; force_change="${force_change:-Y}"

  local opts="-m"
  [[ "$create_home" =~ ^[Nn]$ ]] && opts="-M"
  local grp_opt=""
  [[ -n "$groups" ]] && grp_opt=" -G $(echo "$groups" | tr -d ' ')"

  info "Creating user '$username'..."
  cmd "useradd ${opts} -d '$home' -s '$shell' -c '$full_name'${grp_opt} '$username'"
  log "useradd $username home=$home shell=$shell groups=$groups"

  info "Setting password..."
  # Use chpasswd to avoid interactive passwd prompts
  if $DRY_RUN; then
    warn "[dry-run] echo '$username:*' | chpasswd"
  else
    echo "$username:$passwd" | chpasswd
  fi
  log "password set $username"

  if [[ "$force_change" =~ ^[Yy]$ ]]; then
    info "Forcing password change at next login..."
    cmd "chage -d 0 '$username'"
    log "chage -d 0 $username"
  fi

  ok "User '$username' created."
  pause
}

delete_user() {
  clear
  echo -e "$(color 1 'Delete User')"
  local username remove_home kill_procs
  read -rp "Username to delete: " username
  if ! user_exists "$username"; then
    err "User '$username' does not exist."
    pause; return
  fi
  read -rp "Also remove home directory? [y/N]: " remove_home; remove_home="${remove_home:-N}"
  read -rp "Kill running processes of this user? [y/N]: " kill_procs; kill_procs="${kill_procs:-N}"

  if [[ "$kill_procs" =~ ^[Yy]$ ]]; then
    info "Killing processes for user '$username'..."
    cmd "pkill -KILL -u '$username' || true"
    log "killed processes for $username"
  fi

  local opts=""
  [[ "$remove_home" =~ ^[Yy]$ ]] && opts=" -r"

  read -rp "Type the username again to confirm deletion: " confirm
  if [[ "$confirm" != "$username" ]]; then
    err "Confirmation mismatch. Aborting."
    pause; return
  fi

  info "Deleting user '$username'..."
  cmd "userdel${opts} '$username'"
  log "userdel$opts $username"

  ok "User '$username' deleted."
  pause
}

reset_password() {
  clear
  echo -e "$(color 1 'Reset User Password')"
  local username
  read -rp "Username: " username
  if ! user_exists "$username"; then
    err "User '$username' does not exist."
    pause; return
  fi
  local passwd
  passwd="$(prompt_secret 'New password: ')"
  info "Setting new password for '$username'..."
  if $DRY_RUN; then
    warn "[dry-run] echo '$username:*' | chpasswd"
  else
    echo "$username:$passwd" | chpasswd
  fi
  log "password reset $username"
  read -rp "Force change at next login? [Y/n]: " force; force="${force:-Y}"
  if [[ "$force" =~ ^[Yy]$ ]]; then
    cmd "chage -d 0 '$username'"
    log "chage -d 0 $username"
  fi
  ok "Password updated."
  pause
}

check_user_exists() {
  clear
  echo -e "$(color 1 'Check if User Exists')"
  local username
  read -rp "Username: " username
  if user_exists "$username"; then
    ok "User '$username' EXISTS."
  else
    warn "User '$username' does NOT exist."
  fi
  pause
}

list_users() {
  clear
  echo -e "$(color 1 'List Users')"
  echo "1) Human users (UID >= 1000)"
  echo "2) All users (/etc/passwd)"
  echo "3) Show details for a username"
  read -rp "Choose [1-3]: " ch
  case "$ch" in
    1)
      printf "%-20s %-6s %-30s %-18s %s\n" "USERNAME" "UID" "HOME" "SHELL" "FULL NAME"
      awk -F: '$3>=1000 && $1!="nobody"{printf "%-20s %-6s %-30s %-18s %s\n",$1,$3,$6,$7,$5}' /etc/passwd \
        | sort
      ;;
    2)
      printf "%-20s %-6s %-30s %-18s %s\n" "USERNAME" "UID" "HOME" "SHELL" "FULL NAME"
      awk -F: '{printf "%-20s %-6s %-30s %-18s %s\n",$1,$3,$6,$7,$5}' /etc/passwd \
        | sort -k2n
      ;;
    3)
      local u; read -rp "Username: " u
      if ! user_exists "$u"; then err "User '$u' not found."; pause; return; fi
      echo
      info "Basic info:"
      getent passwd "$u"
      echo
      info "Groups:"
      id "$u"
      echo
      info "Last login (if available):"
      lastlog -u "$u" || true
      ;;
    *)
      warn "Invalid choice."
      ;;
  esac
  pause
}

lock_unlock_user() {
  clear
  echo -e "$(color 1 'Lock/Unlock Account')"
  local username
  read -rp "Username: " username
  if ! user_exists "$username"; then
    err "User '$username' does not exist."
    pause; return
  fi
  echo "1) Lock account (passwd -l)"
  echo "2) Unlock account (passwd -u)"
  read -rp "Choose [1-2]: " ch
  case "$ch" in
    1) cmd "passwd -l '$username'"; log "locked $username"; ok "Locked." ;;
    2) cmd "passwd -u '$username'"; log "unlocked $username"; ok "Unlocked." ;;
    *) warn "Invalid choice." ;;
  esac
  pause
}

# ---------- main menu ----------
main_menu() {
  while true; do
    clear
    echo -e "$(color 95 'Robotics Corner – User Management System')"
    $DRY_RUN && warn "DRY-RUN mode: no changes will be applied."
    echo
    echo "1) Add new user"
    echo "2) Delete user"
    echo "3) List users"
    echo "4) Reset user password"
    echo "5) Check if user exists"
    echo "6) Lock/Unlock user"
    echo "7) Exit"
    echo
    read -rp "Select an option [1-7]: " opt
    case "$opt" in
      1) add_user ;;
      2) delete_user ;;
      3) list_users ;;
      4) reset_password ;;
      5) check_user_exists ;;
      6) lock_unlock_user ;;
      7) info "Goodbye!"; exit 0 ;;
      *) warn "Invalid option." ; sleep 1 ;;
    esac
  done
}

# ---------- start ----------
need_root
trap 'err "Interrupted"; exit 130' INT
main_menu

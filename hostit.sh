#!/usr/bin/env bash
#
# hostit.sh — auto-detect a project's type, serve it on a port,
#             and optionally run it in the background as a systemd service.
#
# FOREGROUND (Ctrl+C to stop)
#   ./hostit.sh <port> <path> [bind]
#   ./hostit.sh serve <port> <path> [bind]
#
# BACKGROUND SERVICE (needs root)
#   ./hostit.sh install <name> <port> <path> [bind]   create + enable + start
#   ./hostit.sh start|stop|restart <name>
#   ./hostit.sh status <name>
#   ./hostit.sh logs <name> [-f]
#   ./hostit.sh remove <name>                         stop + disable + delete
#   ./hostit.sh list                                  all hostit services
#
# Detection:
#   file -> .py / .php / .html|.htm / other=static
#   dir  -> *.php | manage.py | app.py|main.py|wsgi.py | *.html | static
#
set -euo pipefail

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
INSTALL_PATH="/usr/local/bin/hostit.sh"
UNIT_DIR="/etc/systemd/system"
UNIT_PREFIX="hostit-"

# ---------------------------------------------------------------- colors ----
if [[ -t 1 ]]; then
  R='\033[0;31m'; G='\033[0;32m'; Y='\033[0;33m'; C='\033[0;36m'; B='\033[1m'; N='\033[0m'
else
  R=''; G=''; Y=''; C=''; B=''; N=''
fi
info(){ printf "${C}[*]${N} %s\n" "$*"; }
ok(){   printf "${G}[+]${N} %s\n" "$*"; }
warn(){ printf "${Y}[!]${N} %s\n" "$*"; }
err(){  printf "${R}[x]${N} %s\n" "$*" >&2; }

# ------------------------------------------------------------------ usage ----
usage() {
  cat <<EOF
hostit.sh — host any project on a port, foreground or as a background service.

Foreground
  $0 <port> <path> [bind]              e.g. $0 8080 /var/www/site
  $0 serve <port> <path> [bind]

Background service (run as root)
  $0 install <name> <port> <path> [bind]
                                       e.g. $0 install mysite 8080 /var/www/site
  $0 start <name>
  $0 stop <name>
  $0 restart <name>
  $0 status <name>
  $0 logs <name> [-f]
  $0 remove <name>
  $0 list

  <bind> defaults to 0.0.0.0 (reachable externally). Use 127.0.0.1 for local-only.
EOF
}

# --------------------------------------------------------------- helpers ----
need_root() {
  if [[ "$(id -u)" -ne 0 ]]; then
    err "This command needs root. Re-run with: sudo $0 $*"
    exit 1
  fi
}

validate_name() {
  local n="$1"
  if ! [[ "$n" =~ ^[A-Za-z0-9._-]+$ ]]; then
    err "Invalid service name: '$n' (letters, numbers, . _ - only)"; exit 1
  fi
}

validate_port() {
  local p="$1"
  if ! [[ "$p" =~ ^[0-9]+$ ]] || (( p < 1 || p > 65535 )); then
    err "Invalid port: '$p' (must be 1-65535)"; exit 1
  fi
}

unit_name(){ printf "%s%s.service" "$UNIT_PREFIX" "$1"; }
unit_file(){ printf "%s/%s" "$UNIT_DIR" "$(unit_name "$1")"; }

require_unit() {
  [[ -f "$(unit_file "$1")" ]] || { err "No such hostit service: $1"; \
    info "See existing ones with: $0 list"; exit 1; }
}

have_systemd() { [[ -d /run/systemd/system ]]; }

port_in_use() {
  local p="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -ltnH "sport = :$p" 2>/dev/null | grep -q .
  elif command -v lsof >/dev/null 2>&1; then
    lsof -iTCP:"$p" -sTCP:LISTEN >/dev/null 2>&1
  else
    return 1
  fi
}

PYBIN=""
pick_python() {
  for c in python3 python; do
    command -v "$c" >/dev/null 2>&1 && { PYBIN="$c"; return 0; }
  done
  return 1
}

show_urls() {
  local port="$1" bind="$2"
  info "Binding on $bind:$port"
  if [[ "$bind" == "0.0.0.0" ]]; then
    printf "    local:    http://127.0.0.1:%s\n" "$port"
    local ip; ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
    [[ -n "${ip:-}" ]] && printf "    network:  http://%s:%s\n" "$ip" "$port"
  else
    printf "    url:      http://%s:%s\n" "$bind" "$port"
  fi
  echo
}

# ================================================================ SERVE =====
serve_static() {
  local dir="$1" port="$2" bind="$3"
  pick_python || { err "python needed for static hosting but not found."; exit 1; }
  ok "Static  ->  $dir"
  show_urls "$port" "$bind"
  if "$PYBIN" -c 'import sys; sys.exit(0 if sys.version_info >= (3,7) else 1)' 2>/dev/null; then
    exec "$PYBIN" -m http.server "$port" --bind "$bind" -d "$dir"
  else
    cd "$dir" && exec "$PYBIN" -m http.server "$port" --bind "$bind"
  fi
}

serve_php() {
  local docroot="$1" port="$2" bind="$3" router="${4:-}"
  command -v php >/dev/null 2>&1 || {
    err "php not installed. Install php-cli  (dnf install php-cli / apt install php-cli)"; exit 1; }
  ok "PHP  ->  $docroot ${router:+(entry: $(basename "$router"))}"
  show_urls "$port" "$bind"
  cd "$docroot"
  if [[ -n "$router" ]]; then
    exec php -S "$bind:$port" -t "$docroot" "$router"
  else
    exec php -S "$bind:$port" -t "$docroot"
  fi
}

serve_python() {
  local entry="$1" port="$2" bind="$3"
  pick_python || { err "python not found."; exit 1; }
  local dir base; dir="$(dirname "$entry")"; base="$(basename "$entry")"
  cd "$dir"

  local v
  for v in .venv venv env; do
    if [[ -f "$v/bin/activate" ]]; then
      info "Using virtualenv: $v"
      # shellcheck disable=SC1090
      source "$v/bin/activate"
      PYBIN="python"
      break
    fi
  done
  [[ -f requirements.txt ]] && \
    warn "requirements.txt present — if imports fail: $PYBIN -m pip install -r requirements.txt"

  export PORT="$port" HOST="$bind" BIND="$bind" PYTHONUNBUFFERED=1

  if [[ "$base" == "manage.py" ]]; then
    ok "Django  ->  $entry"
    show_urls "$port" "$bind"
    exec "$PYBIN" "$base" runserver "$bind:$port"
  fi

  ok "Python  ->  $entry"
  info "PORT=$port HOST=$bind exported — your app must read these to bind correctly."
  show_urls "$port" "$bind"
  exec "$PYBIN" "$base"
}

do_serve() {
  local port="$1" target="$2" bind="${3:-0.0.0.0}"
  validate_port "$port"
  [[ -e "$target" ]] || { err "Path not found: $target"; exit 1; }
  target="$(readlink -f "$target")"

  # only guard the port in foreground use; under systemd the unit owns it
  if [[ "${HOSTIT_UNDER_SYSTEMD:-0}" != "1" ]] && port_in_use "$port"; then
    err "Port $port is already in use. Pick another or free it first."; exit 1
  fi

  if [[ -f "$target" ]]; then
    case "${target,,}" in
      *.py)         serve_python "$target" "$port" "$bind" ;;
      *.php)        serve_php "$(dirname "$target")" "$port" "$bind" "$target" ;;
      *.html|*.htm) serve_static "$(dirname "$target")" "$port" "$bind" ;;
      *)            warn "Unknown file type — serving its folder as static."
                    serve_static "$(dirname "$target")" "$port" "$bind" ;;
    esac
  elif [[ -d "$target" ]]; then
    if [[ -f "$target/index.php" ]] || compgen -G "$target/*.php" >/dev/null; then
      serve_php "$target" "$port" "$bind"
    elif [[ -f "$target/manage.py" ]]; then
      serve_python "$target/manage.py" "$port" "$bind"
    elif [[ -f "$target/app.py" ]]; then
      serve_python "$target/app.py" "$port" "$bind"
    elif [[ -f "$target/main.py" ]]; then
      serve_python "$target/main.py" "$port" "$bind"
    elif [[ -f "$target/wsgi.py" ]]; then
      serve_python "$target/wsgi.py" "$port" "$bind"
    elif [[ -f "$target/index.html" ]] || compgen -G "$target/*.html" >/dev/null; then
      serve_static "$target" "$port" "$bind"
    else
      warn "No obvious entrypoint — serving folder as static."
      serve_static "$target" "$port" "$bind"
    fi
  else
    err "Not a regular file or directory: $target"; exit 1
  fi
}

# ============================================================== INSTALL =====
do_install() {
  need_root install "$@"
  [[ $# -ge 3 ]] || { err "Usage: $0 install <name> <port> <path> [bind]"; exit 1; }

  local name="$1" port="$2" target="$3" bind="${4:-0.0.0.0}"
  validate_name "$name"
  validate_port "$port"
  [[ -e "$target" ]] || { err "Path not found: $target"; exit 1; }
  target="$(readlink -f "$target")"

  local uf un
  uf="$(unit_file "$name")"
  un="$(unit_name "$name")"

  if [[ -f "$uf" ]]; then
    warn "Service '$name' already exists — overwriting and restarting it."
  elif port_in_use "$port"; then
    err "Port $port is already in use. Pick another or free it first."; exit 1
  fi

  local workdir
  if [[ -d "$target" ]]; then workdir="$target"; else workdir="$(dirname "$target")"; fi

  # copy this script to a stable path so the unit never points at a moved file
  if [[ "$SCRIPT_PATH" != "$INSTALL_PATH" ]]; then
    install -m 0755 "$SCRIPT_PATH" "$INSTALL_PATH"
    info "Installed script to $INSTALL_PATH"
  fi

  # low ports need the capability when not running as root
  local runas="${HOSTIT_USER:-root}"
  local caps=""
  if (( port < 1024 )) && [[ "$runas" != "root" ]]; then
    caps=$'AmbientCapabilities=CAP_NET_BIND_SERVICE\nCapabilityBoundingSet=CAP_NET_BIND_SERVICE'
  fi

  cat > "$uf" <<EOF
[Unit]
Description=hostit: $name (port $port)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$runas
WorkingDirectory=$workdir
Environment=HOSTIT_UNDER_SYSTEMD=1
Environment=PYTHONUNBUFFERED=1
ExecStart=$INSTALL_PATH serve $port $target $bind
Restart=always
RestartSec=3
StandardOutput=journal
StandardError=journal
SyslogIdentifier=hostit-$name
NoNewPrivileges=yes
$caps

[Install]
WantedBy=multi-user.target
EOF

  chmod 0644 "$uf"
  ok "Wrote unit: $uf"

  if ! have_systemd; then
    warn "systemd is not running here (container?) — unit written but not started."
    info "On a real host run:  systemctl daemon-reload && systemctl enable --now $un"
    return 0
  fi

  systemctl daemon-reload
  systemctl enable "$un" >/dev/null 2>&1 || true
  systemctl restart "$un"
  sleep 1

  if systemctl is-active --quiet "$un"; then
    ok "Service '$name' is running and enabled at boot."
    show_urls "$port" "$bind"
    info "Manage it:  $0 status $name  |  $0 logs $name -f  |  $0 stop $name"
    firewall_hint "$port" "$bind"
  else
    err "Service failed to start. Recent logs:"
    journalctl -u "$un" -n 25 --no-pager || true
    exit 1
  fi
}

firewall_hint() {
  local port="$1" bind="$2"
  [[ "$bind" == "127.0.0.1" || "$bind" == "localhost" ]] && return 0
  if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    warn "firewalld is active. To open the port:"
    printf "    firewall-cmd --permanent --add-port=%s/tcp && firewall-cmd --reload\n" "$port"
  elif command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi '^Status: active'; then
    warn "ufw is active. To open the port:"
    printf "    ufw allow %s/tcp\n" "$port"
  fi
  return 0
}

# ============================================================== MANAGE ======
do_remove() {
  need_root remove "$@"
  [[ $# -ge 1 ]] || { err "Usage: $0 remove <name>"; exit 1; }
  local name="$1"; validate_name "$name"; require_unit "$name"
  local un; un="$(unit_name "$name")"
  if have_systemd; then
    systemctl stop "$un" 2>/dev/null || true
    systemctl disable "$un" >/dev/null 2>&1 || true
  fi
  rm -f "$(unit_file "$name")"
  if have_systemd; then
    systemctl daemon-reload
    systemctl reset-failed 2>/dev/null || true
  fi
  ok "Removed service '$name'. (Your project files were not touched.)"
}

do_simple() {
  local action="$1" name="$2"
  validate_name "$name"; require_unit "$name"
  have_systemd || { err "systemd is not running here."; exit 1; }
  need_root "$action" "$name"
  systemctl "$action" "$(unit_name "$name")"
  ok "$action -> $name"
}

do_status() {
  local name="$1"; validate_name "$name"; require_unit "$name"
  have_systemd || { err "systemd is not running here."; exit 1; }
  systemctl status "$(unit_name "$name")" --no-pager || true
}

do_logs() {
  local name="$1"; shift || true
  validate_name "$name"; require_unit "$name"
  have_systemd || { err "systemd is not running here."; exit 1; }
  if [[ "${1:-}" == "-f" ]]; then
    journalctl -u "$(unit_name "$name")" -f
  else
    journalctl -u "$(unit_name "$name")" -n 100 --no-pager
  fi
}

do_list() {
  shopt -s nullglob
  local files=("$UNIT_DIR/${UNIT_PREFIX}"*.service)
  shopt -u nullglob
  if (( ${#files[@]} == 0 )); then
    info "No hostit services installed."; return 0
  fi
  printf "%-16s %-7s %-10s %s\n" "NAME" "PORT" "STATE" "PATH"
  local f base name port state execline target
  for f in "${files[@]}"; do
    base="$(basename "$f" .service)"
    name="${base#$UNIT_PREFIX}"
    execline="$(grep -m1 '^ExecStart=' "$f" | cut -d= -f2-)"
    # ExecStart=<script> serve <port> <target> <bind>
    port="$(awk '{print $3}' <<<"$execline")"
    target="$(awk '{print $4}' <<<"$execline")"
    if have_systemd; then
      state="$(systemctl is-active "$base.service" 2>/dev/null || echo unknown)"
    else
      state="n/a"
    fi
    printf "%-16s %-7s %-10s %s\n" "$name" "$port" "$state" "$target"
  done
}

# ================================================================ MAIN ======
[[ $# -ge 1 ]] || { usage; exit 1; }

case "$1" in
  serve)
    shift; [[ $# -ge 2 ]] || { err "Usage: $0 serve <port> <path> [bind]"; exit 1; }
    do_serve "$@" ;;
  install)  shift; do_install "$@" ;;
  remove|uninstall|delete)
            shift; do_remove "$@" ;;
  start|stop|restart)
            act="$1"; shift
            [[ $# -ge 1 ]] || { err "Usage: $0 $act <name>"; exit 1; }
            do_simple "$act" "$1" ;;
  status)   shift; [[ $# -ge 1 ]] || { err "Usage: $0 status <name>"; exit 1; }
            do_status "$1" ;;
  logs)     shift; [[ $# -ge 1 ]] || { err "Usage: $0 logs <name> [-f]"; exit 1; }
            do_logs "$@" ;;
  list)     do_list ;;
  -h|--help|help) usage ;;
  *)
    # backwards compatible: hostit.sh <port> <path> [bind]
    if [[ "$1" =~ ^[0-9]+$ ]]; then
      [[ $# -ge 2 ]] || { err "Usage: $0 <port> <path> [bind]"; exit 1; }
      do_serve "$@"
    else
      err "Unknown command: $1"; echo; usage; exit 1
    fi ;;
esac

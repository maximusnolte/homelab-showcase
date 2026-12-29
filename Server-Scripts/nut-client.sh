#!/bin/bash
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "Please run this script as root." >&2
    exit 1
fi

UPSMON_CONF="/etc/nut/upsmon.conf"
NUT_CONF="/etc/nut/nut.conf"
CHECK_SCRIPT="/usr/local/sbin/nut-battery-check.sh"
CRON_FILE="/etc/cron.d/nut-battery-check"

# Read current settings (if already configured)
mapfile -t _cur < <(UPSMON_CONF="$UPSMON_CONF" python3 - <<'PY'
import os

path = os.environ["UPSMON_CONF"]
if not os.path.exists(path):
    raise SystemExit(0)

def tokenize(line: str):
    tokens, buf = [], []
    in_q, esc, started = False, False, False
    for ch in line:
        if esc:
            buf.append(ch)
            esc = False
            started = True
        elif ch == "\\":
            esc = True
            started = True
        elif ch == '"':
            in_q = not in_q
            started = True
        elif ch == "#" and not in_q:
            break
        elif ch.isspace() and not in_q:
            if started:
                tokens.append("".join(buf))
                buf, started = [], False
        else:
            buf.append(ch)
            started = True
    if started:
        tokens.append("".join(buf))
    return tokens

with open(path, "r", encoding="utf-8", errors="replace") as f:
    for raw in f:
        toks = tokenize(raw.strip())
        if len(toks) >= 6 and toks[0] == "MONITOR":
            system, user, passwd, role = toks[1], toks[3], toks[4], toks[5]
            if "@" in system:
                ups, hostpart = system.split("@", 1)
                if hostpart.startswith("[") and "]:" in hostpart:
                    host, port = hostpart.rsplit(":", 1)
                elif hostpart.startswith("["):
                    host, port = hostpart, "3493"
                elif ":" in hostpart:
                    host, port = hostpart.rsplit(":", 1)
                else:
                    host, port = hostpart, "3493"
            else:
                ups, host, port = system, "127.0.0.1", "3493"
            print(host)
            print(port)
            print(ups)
            print(user)
            print(passwd)
            print(role)
            break
PY
)

DEF_HOST="${_cur[0]:-192.168.1.24}"
DEF_PORT="${_cur[1]:-3493}"
DEF_UPS="${_cur[2]:-eaton}"
DEF_USER="${_cur[3]:-proxmox}"
CUR_PASS="${_cur[4]:-}"
DEF_ROLE="${_cur[5]:-secondary}"

DEF_THRESHOLD="50"
if [[ -f "$CHECK_SCRIPT" ]]; then
    _t=$(sed -n 's/^THRESHOLD=\([0-9][0-9]*\).*/\1/p' "$CHECK_SCRIPT" | head -n1 || true)
    [[ -n "${_t:-}" ]] && DEF_THRESHOLD="$_t"
elif [[ -f "$UPSMON_CONF" && ! -f "$CRON_FILE" ]]; then
    DEF_THRESHOLD="0"
fi

echo "=== NUT Client Setup / Update ==="
if [[ -n "$CUR_PASS" ]]; then
    echo "Existing config detected. Press Enter to keep current values."
fi
echo

# Host
while true; do
    read -r -p "NUT server IP/hostname [$DEF_HOST]: " NUT_HOST
    NUT_HOST="${NUT_HOST:-$DEF_HOST}"
    if [[ "$NUT_HOST" =~ ^[]A-Za-z0-9._:[-]+$ ]]; then
        break
    fi
    echo "Invalid host/IP. Try again."
done

# Port
while true; do
    read -r -p "NUT server port [$DEF_PORT]: " NUT_PORT
    NUT_PORT="${NUT_PORT:-$DEF_PORT}"
    if [[ "$NUT_PORT" =~ ^[0-9]+$ ]] && (( 10#$NUT_PORT >= 1 && 10#$NUT_PORT <= 65535 )); then
        NUT_PORT=$(( 10#$NUT_PORT ))
        break
    fi
    echo "Enter a valid port (1-65535)."
done

# UPS name
while true; do
    read -r -p "UPS name [$DEF_UPS]: " UPS_NAME
    UPS_NAME="${UPS_NAME:-$DEF_UPS}"
    if [[ "$UPS_NAME" =~ ^[A-Za-z0-9._-]+$ ]]; then
        break
    fi
    echo "Invalid UPS name (use letters, digits, ., _, -)."
done

# Username
while true; do
    read -r -p "NUT username [$DEF_USER]: " NUT_USER
    NUT_USER="${NUT_USER:-$DEF_USER}"
    if [[ -n "$NUT_USER" && ! "$NUT_USER" =~ [[:space:]] ]]; then
        break
    fi
    echo "Username cannot be empty or contain spaces."
done

# Password
while true; do
    if [[ -n "$CUR_PASS" ]]; then
        read -r -s -p "NUT password (Enter to keep current): " NUT_PASS
        echo
        if [[ -z "$NUT_PASS" ]]; then
            NUT_PASS="$CUR_PASS"
            break
        fi
    else
        read -r -s -p "NUT password: " NUT_PASS
        echo
        if [[ -z "$NUT_PASS" ]]; then
            echo "Password cannot be empty."
            continue
        fi
    fi
    read -r -s -p "Confirm password: " NUT_PASS_CONFIRM
    echo
    if [[ "$NUT_PASS" == "$NUT_PASS_CONFIRM" ]]; then
        break
    fi
    echo "Passwords did not match. Try again."
done

# Role
while true; do
    read -r -p "upsmon role (secondary/primary) [$DEF_ROLE]: " NUT_ROLE
    NUT_ROLE="${NUT_ROLE:-$DEF_ROLE}"
    case "$NUT_ROLE" in
        secondary|primary|slave|master) break ;;
        *) echo "Enter 'secondary' or 'primary'." ;;
    esac
done

# Battery shutdown threshold
while true; do
    read -r -p "Shutdown threshold % on battery (1-99, 0 to disable cron check) [$DEF_THRESHOLD]: " THRESHOLD
    THRESHOLD="${THRESHOLD:-$DEF_THRESHOLD}"
    if [[ "$THRESHOLD" =~ ^[0-9]+$ ]] && (( 10#$THRESHOLD >= 0 && 10#$THRESHOLD <= 99 )); then
        THRESHOLD=$(( 10#$THRESHOLD ))
        break
    fi
    echo "Enter an integer between 0 and 99."
done

# Build UPS target
if (( NUT_PORT == 3493 )); then
    UPS_TARGET="${UPS_NAME}@${NUT_HOST}"
else
    UPS_TARGET="${UPS_NAME}@${NUT_HOST}:${NUT_PORT}"
fi

# Install nut-client if missing
if ! command -v upsc >/dev/null 2>&1 || ! command -v upsmon >/dev/null 2>&1; then
    echo
    echo "Installing nut-client..."
    apt-get update && apt-get install -y nut-client
fi

# Test connection before modifying files
echo
echo "Testing connection to ${UPS_TARGET}..."
if UPS_STATUS_OUT=$(upsc "$UPS_TARGET" 2>/dev/null | grep -E '^(battery\.charge|battery\.charge\.low|ups\.status):'); then
    echo "Connected successfully:"
    echo "$UPS_STATUS_OUT"
else
    echo "WARNING: Could not reach ${UPS_TARGET}."
    read -r -p "Continue and write config anyway? [y/N]: " CONT
    if [[ ! "$CONT" =~ ^[Yy]$ ]]; then
        echo "Aborted. No files changed."
        exit 1
    fi
fi

# Summary & confirmation
echo
echo "--- Summary ---"
echo "Target    : ${UPS_TARGET}"
echo "Username  : ${NUT_USER}"
echo "Password  : ********"
echo "Role      : ${NUT_ROLE}"
if (( THRESHOLD > 0 )); then
    echo "Threshold : < ${THRESHOLD}% on battery (cron check every minute)"
else
    echo "Threshold : disabled (cron check removed; upsmon server LB still active)"
fi
echo
read -r -p "Apply these settings? [Y/n]: " APPLY
if [[ "${APPLY:-Y}" =~ ^[Nn]$ ]]; then
    echo "Aborted. No files changed."
    exit 0
fi

# 1. Update /etc/nut/nut.conf
mkdir -p /etc/nut
if [[ -f "$NUT_CONF" ]]; then
    if grep -qE '^[[:space:]]*MODE=' "$NUT_CONF"; then
        sed -i -E 's|^[[:space:]]*MODE=.*|MODE=netclient|' "$NUT_CONF"
    else
        printf '\nMODE=netclient\n' >> "$NUT_CONF"
    fi
else
    printf 'MODE=netclient\n' > "$NUT_CONF"
    chmod 644 "$NUT_CONF"
fi

# 2. Backup and update /etc/nut/upsmon.conf safely
if [[ -f "$UPSMON_CONF" ]]; then
    BACKUP="${UPSMON_CONF}.bak.$(date +%Y%m%d-%H%M%S)"
    cp "$UPSMON_CONF" "$BACKUP"
    chmod 600 "$BACKUP"
    echo "Backed up existing upsmon.conf to $BACKUP"
fi

UPSMON_CONF="$UPSMON_CONF" \
UPS_TARGET="$UPS_TARGET" \
NUT_USER="$NUT_USER" \
NUT_PASS="$NUT_PASS" \
NUT_ROLE="$NUT_ROLE" \
python3 - <<'PY'
import os, re

path = os.environ["UPSMON_CONF"]
target = os.environ["UPS_TARGET"]
user = os.environ["NUT_USER"]
passwd = os.environ["NUT_PASS"]
role = os.environ["NUT_ROLE"]

def nut_quote(val: str) -> str:
    if val == "" or any(c in val for c in ' \t#="\\'):
        esc = val.replace("\\", "\\\\").replace('"', '\\"').replace("#", "\\#")
        return f'"{esc}"'
    return val

monitor_line = f"MONITOR {nut_quote(target)} 1 {nut_quote(user)} {nut_quote(passwd)} {role}\n"

if os.path.exists(path):
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        lines = f.readlines()
    out = []
    replaced = False
    extra_monitors = 0
    has_minsup = False
    has_shutdown = False
    has_final = False
    for line in lines:
        if re.match(r"^\s*MONITOR\b", line):
            if not replaced:
                out.append(monitor_line)
                replaced = True
            else:
                extra_monitors += 1
                out.append(line)
            continue
        if re.match(r"^\s*MINSUPPLIES\b", line):
            has_minsup = True
        elif re.match(r"^\s*SHUTDOWNCMD\b", line):
            has_shutdown = True
        elif re.match(r"^\s*FINALDELAY\b", line):
            has_final = True
        out.append(line)
    if not replaced:
        out.append("\n" + monitor_line)
    if not has_minsup:
        out.append("MINSUPPLIES 1\n")
    if not has_shutdown:
        out.append('SHUTDOWNCMD "/sbin/shutdown -h now"\n')
    if not has_final:
        out.append("FINALDELAY 5\n")
    if extra_monitors:
        print(f"Note: {extra_monitors} additional MONITOR line(s) were preserved in {path}.")
else:
    out = [
        monitor_line,
        "MINSUPPLIES 1\n",
        'SHUTDOWNCMD "/sbin/shutdown -h now"\n',
        "FINALDELAY 5\n",
    ]

with open(path, "w", encoding="utf-8") as f:
    f.writelines(out)
PY

if getent group nut >/dev/null 2>&1; then
    chown root:nut "$UPSMON_CONF"
else
    chown root:root "$UPSMON_CONF"
fi
chmod 640 "$UPSMON_CONF"

# 3. Configure or remove client-side battery threshold cron job
if (( THRESHOLD > 0 )); then
    cat <<CRON_SCRIPT > "$CHECK_SCRIPT"
#!/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
UPS="${UPS_TARGET}"
THRESHOLD=${THRESHOLD}

STATUS=\$(upsc "\$UPS" ups.status 2>/dev/null)
CHARGE=\$(upsc "\$UPS" battery.charge 2>/dev/null)

# Exit safely if NUT is unreachable or returns invalid data
[[ -z "\$STATUS" || ! "\$CHARGE" =~ ^[0-9]+(\.[0-9]+)?\$ ]] && exit 0

CHARGE_INT=\${CHARGE%.*}

# Only shut down when ON BATTERY (OB) and strictly below threshold
if [[ " \$STATUS " == *" OB "* ]] && (( CHARGE_INT < THRESHOLD )); then
    logger -t nut-battery-check "UPS \$UPS on battery at \${CHARGE}% (< \${THRESHOLD}%). Shutting down."
    /sbin/shutdown -h now
fi
CRON_SCRIPT
    chmod 755 "$CHECK_SCRIPT"
    printf '* * * * * root %s\n' "$CHECK_SCRIPT" > "$CRON_FILE"
    chmod 644 "$CRON_FILE"
    if command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files cron.service >/dev/null 2>&1; then
        systemctl enable --now cron >/dev/null 2>&1 || true
    fi
else
    rm -f "$CRON_FILE"
fi

# 4. Restart and verify nut-monitor
echo
echo "Restarting nut-monitor..."
START_TS="$(date '+%Y-%m-%d %H:%M:%S')"
systemctl enable nut-monitor >/dev/null 2>&1 || true
systemctl restart nut-monitor
sleep 4

if systemctl is-active --quiet nut-monitor; then
    echo "nut-monitor is active (running)."
else
    echo "ERROR: nut-monitor failed to start. Check: systemctl status nut-monitor"
    exit 1
fi

LOGS="$(journalctl -u nut-monitor --since "$START_TS" --no-pager 2>/dev/null || true)"
if echo "$LOGS" | grep -qiE 'login failed|access denied|connection refused|ERR '; then
    echo
    echo "WARNING: Possible login/connection issue detected in nut-monitor logs:"
    echo "$LOGS" | tail -n 15
    exit 1
fi

echo "Done! NUT client configured successfully."
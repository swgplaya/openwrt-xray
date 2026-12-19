#!/bin/sh
set -eu
umask 077

CFG="/etc/xray/config.json"
BACKUP="/etc/xray/config.previous"
STAGE="/etc/xray/.config.new"
URL_FILE="/etc/xray/subscription.url"
LOCK="/tmp/xray-subscription.lock"
PRIMARY_FILE="/etc/xray/primary.address"

log() {
    echo "$*"
    logger -t xray-subscription "$*"
}

fail() {
    log "ERROR: $*"
    exit 1
}

[ -s "$PRIMARY_FILE" ] || fail "Missing primary server address"
PRIMARY=$(cat "$PRIMARY_FILE")
[ -n "$PRIMARY" ] || fail "Empty primary server address"

mkdir "$LOCK" 2>/dev/null || fail "Update already running"

PENDING=0

cleanup() {
    if [ "$PENDING" = 1 ]; then
        log "Rolling back configuration"
        if cp "$BACKUP" "$STAGE" &&
           mv "$STAGE" "$CFG" &&
           /etc/init.d/xray restart; then
            log "Rollback completed"
        else
            log "ERROR: Rollback failed"
        fi
    fi
    rm -f "$STAGE"
    rm -rf "$LOCK"
}

trap cleanup EXIT
trap 'exit 1' HUP INT TERM

log "Downloading subscription"

curl -fs --max-time 30 \
    --proto '=https' \
    --noproxy '*' \
    --max-filesize 262144 \
    -o "$LOCK/sub.json" \
    "$(cat "$URL_FILE")" ||
    fail "Subscription download failed"

jq -e -S \
    --arg primary "$PRIMARY" \
    --slurpfile sub "$LOCK/sub.json" '
    [$sub[0][] | .outbounds[] |
        select(.protocol == "vless")] as $nodes |

    [$nodes[] |
        select(.settings.address == $primary)] as $main |

    [$nodes[] |
        select(.settings.address != $primary)] as $reserve |

    if ($nodes | length) != 2 or
       ($main | length) != 1 or
       ($reserve | length) != 1
    then error("Unexpected subscription structure")
    else
        .outbounds |= map(
            if .tag == "server-2"
            then ($main[0] | .tag = "server-2")
            elif .tag == "server-1"
            then ($reserve[0] | .tag = "server-1")
            else .
            end
        )
    end
' "$CFG" > "$LOCK/new.json" ||
    fail "Invalid subscription"

jq -e -S \
    --slurpfile sub "$LOCK/sub.json" \
    -f /etc/xray/import-policy.jq \
    "$LOCK/new.json" > "$LOCK/policy.json" ||
    fail "Policy import failed"

mv "$LOCK/policy.json" "$LOCK/new.json" ||
    fail "Policy staging failed"

export XRAY_LOCATION_ASSET=/usr/share/xray

jq -S . "$CFG" > "$LOCK/current.json"

if cmp -s "$LOCK/current.json" "$LOCK/new.json"; then
    log "PASS: Configuration unchanged"
    exit 0
fi

xray run -test -config "$LOCK/new.json" >/dev/null 2>&1 ||
    fail "Xray configuration validation failed"

if [ "${1:-}" = "--check" ]; then
    log "PASS: New configuration validated"
    exit 0
fi

cp "$CFG" "$BACKUP"
cp "$LOCK/new.json" "$STAGE"
PENDING=1
mv "$STAGE" "$CFG"

/etc/init.d/xray restart ||
    fail "Xray restart failed"

sleep 5

for attempt in 1 2 3; do
    if curl -fs --max-time 15 \
        --noproxy '' \
        --proxy socks5h://127.0.0.1:1080 \
        https://api.ipify.org >/dev/null; then
        PENDING=0
        log "PASS: Subscription updated"
        exit 0
    fi
    sleep 5
done

fail "Proxy health check failed"

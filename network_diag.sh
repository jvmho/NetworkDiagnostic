#!/bin/bash

LOG_DIR="$HOME/logs/network"
mkdir -p "$LOG_DIR"
CURRENT_LOG="$LOG_DIR/$(date +'%Y-%m-%d').log"

# Calculating jitter
calculate_jitter() {
    local host="$1"
    local raw_data="$2"
    local rtts
    rtts=$(jq -rs '[.[] | select(.resp.host == "'"$host"'") | .resp.rtt]' <<< "$raw_data")
    local count
    count=$(jq 'length' <<< "$rtts")
    if [[ "$count" -lt 2 ]]; then
        echo "N/A"
        return
    fi
    jq -r '
    . as $arr |
    [range(1; length) | (($arr[.] - $arr[. - 1]) | fabs)] |
    (add / length * 100 | round) / 100
    ' <<< "$rtts"
}

# iperf3 data
DATA=""
for port in $(seq 5201 5210); do
    echo "Trying port $port..."
    DATA=$(iperf3 -c iperf3.moji.fr -p $port -J) && break
done
PING_DATA=$(fping -c 10 -J 8.8.8.8 77.88.44.242)

# Netspeed 
SPEED=$(jq -r '.end.sum_received.bits_per_second / 1048576' <<< $DATA)

# Ping data parsing
GOOGLE_PING_DATA=$(jq '.summary | select(.host == "8.8.8.8")' <<< "$PING_DATA")
YANDEX_PING_DATA=$(jq '.summary | select(.host == "77.88.44.242")' <<< "$PING_DATA")

# Timestemp
TIME=$(date -d @$(jq -r '.start.timestamp.timesecs' <<< "$DATA") +'[%Y-%m-%d | %H:%M:%S]')

# --== Google ==--
GOOGLE_MIN=$(jq '.rttMin' <<< "$GOOGLE_PING_DATA")
GOOGLE_MAX=$(jq '.rttMax' <<< "$GOOGLE_PING_DATA")
GOOGLE_JITTER=$(calculate_jitter "8.8.8.8" "$PING_DATA")

# --== Yandex ==--
YANDEX_MIN=$(jq '.rttMin' <<< "$YANDEX_PING_DATA")
YANDEX_MAX=$(jq '.rttMax' <<< "$YANDEX_PING_DATA")
YANDEX_JITTER=$(calculate_jitter "77.88.44.242" "$PING_DATA")

# --== WiFi info ==--
# WiFi info
WIFI_INFO=$(nmcli -t -f active,ssid,signal dev wifi | grep '^yes:')
WIFI_SSID=$(cut -d: -f2 <<< "$WIFI_INFO")
WIFI_SIGNAL=$(cut -d: -f3 <<< "$WIFI_INFO")

{
    printf -- "-== %s ==-\n" "$TIME"
    printf "%-12s\n" "[Ping]"
    printf "%-12s\tmin=%-8s\tmax=%-8s\tjitter=%s\n" \
        "Google" "$GOOGLE_MIN" "$GOOGLE_MAX" "$GOOGLE_JITTER"
    printf "%-12s\tmin=%-8s\tmax=%-8s\tjitter=%s\n" \
        "Yandex" "$YANDEX_MIN" "$YANDEX_MAX" "$YANDEX_JITTER"
    printf "%-12s\n" "[WiFi]"
    printf "%-12s\tssid=%-20s\tsignal=%s%%\n" \
    "Interface" "$WIFI_SSID" "$WIFI_SIGNAL"
    printf "%-12s\n" "[Stats]"
    printf "%-12s\tspeed=%.2f Mb/s\n" "Network" "$SPEED"
    printf -- "-================================-\n"

} >> "$CURRENT_LOG"

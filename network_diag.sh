#!/bin/bash

# =============================================================================
# Конфигурация
# =============================================================================

LOG_DIR="$HOME/logs/network"
mkdir -p "$LOG_DIR"
CURRENT_LOG="$LOG_DIR/$(date +'%Y-%m-%d').log"

# Хосты для пинга
HOST_GOOGLE="8.8.8.8"
HOST_YANDEX="77.88.44.242"
HOST_CLOUDFLARE="1.1.1.1"

# Шлюз (LAN) — определяем автоматически
GATEWAY=$(ip route show default | awk '/default/ {print $3; exit}')

# Первый хоп за роутером (WAN) — второй хоп в traceroute
WAN_HOP=$(traceroute -n -m 3 -w 2 -q 1 "$HOST_GOOGLE" 2>/dev/null \
    | awk 'NR==3 {print $2}')

# Сетевой интерфейс — определяем автоматически
NET_IFACE=$(ip route show default | awk '/default/ {print $5; exit}')

# iperf3 серверы (пробуем по очереди)
IPERF_HOST="iperf3.moji.fr"
IPERF_PORTS=$(seq 5201 5210)

# Пороги для аномалий (запускают mtr)
JITTER_THRESHOLD=20     # ms
LATENCY_THRESHOLD=200   # ms
LOSS_THRESHOLD=5        # %

# =============================================================================
# Утилиты
# =============================================================================

# Логирование ошибок в отдельный файл
log_error() {
    echo "[$(date +'%H:%M:%S')] ERROR: $*" >> "$LOG_DIR/errors.log"
}

# Безопасный jq — возвращает fallback если парсинг упал
safe_jq() {
    local fallback="$1"
    shift
    jq "$@" 2>/dev/null || echo "$fallback"
}

# =============================================================================
# Jitter (исправленная версия)
# =============================================================================

calculate_jitter() {
    local host="$1"
    local raw_data="$2"

    # fping -J кладёт RTT в .[] .resp[] когда хостов несколько
    local rtts
    rtts=$(jq -r --arg h "$host" '
        [.[] | select(.resp.host == $h) | .resp.rtt] |
        if length == 0 then empty else . end
    ' <<< "$raw_data" 2>/dev/null)

    local count
    count=$(jq 'length' <<< "$rtts" 2>/dev/null)

    if [[ -z "$count" || "$count" -lt 2 ]]; then
        echo "N/A"
        return
    fi

    jq -r '
        . as $arr |
        [range(1; length) | ($arr[.] - $arr[. - 1] | fabs)] |
        (add / length * 100 | round) / 100
    ' <<< "$rtts"
}

# =============================================================================
# 1. Ping — все хосты + LAN + WAN-хоп
# =============================================================================

collect_ping() {
    # Внешние хосты
    PING_DATA=$(fping \
        -c 10 \
        -J \
        "$HOST_GOOGLE" "$HOST_YANDEX" "$HOST_CLOUDFLARE" \
        2>/dev/null)

    if [[ -z "$PING_DATA" ]]; then
        log_error "fping вернул пустой результат"
        PING_DATA="[]"
    fi

    # Парсим каждый хост
    parse_host_ping() {
        local host="$1"
        local data="$2"

        local summary
        summary=$(jq --arg h "$host" \
            '.[] | select(.summary.host == $h) | .summary' \
            <<< "$data" 2>/dev/null)

        # Значения
        P_MIN=$(safe_jq "N/A" '.rttMin'  <<< "$summary")
        P_MAX=$(safe_jq "N/A" '.rttMax'  <<< "$summary")
        P_AVG=$(safe_jq "N/A" '.rttAvg'  <<< "$summary")

        # Потери пакетов: (sent - recv) / sent * 100
        local sent recv
        sent=$(safe_jq "0" '.packetsSent'     <<< "$summary")
        recv=$(safe_jq "0" '.packetsReceived' <<< "$summary")

        if [[ "$sent" -gt 0 ]]; then
            P_LOSS=$(awk "BEGIN {printf \"%.1f\", ($sent - $recv) / $sent * 100}")
        else
            P_LOSS="N/A"
        fi

        P_JITTER=$(calculate_jitter "$host" "$PING_DATA")
    }

    # Google
    parse_host_ping "$HOST_GOOGLE"
    GOOGLE_MIN="$P_MIN"; GOOGLE_MAX="$P_MAX"
    GOOGLE_AVG="$P_AVG"; GOOGLE_LOSS="$P_LOSS"; GOOGLE_JITTER="$P_JITTER"

    # Yandex
    parse_host_ping "$HOST_YANDEX"
    YANDEX_MIN="$P_MIN"; YANDEX_MAX="$P_MAX"
    YANDEX_AVG="$P_AVG"; YANDEX_LOSS="$P_LOSS"; YANDEX_JITTER="$P_JITTER"

    # Cloudflare
    parse_host_ping "$HOST_CLOUDFLARE"
    CF_MIN="$P_MIN"; CF_MAX="$P_MAX"
    CF_AVG="$P_AVG"; CF_LOSS="$P_LOSS"; CF_JITTER="$P_JITTER"
}

# =============================================================================
# 2. LAN и WAN метрики (пинг до шлюза и первого внешнего хопа)
# =============================================================================

collect_lan_wan() {
    # LAN — пинг до роутера (быстро, 10 пакетов)
    if [[ -n "$GATEWAY" ]]; then
        local lan_raw
        lan_raw=$(ping -c 10 -i 0.2 -W 1 "$GATEWAY" 2>/dev/null)

        LAN_MIN=$(awk -F'/' '/rtt min/ {print $4}' <<< "$lan_raw")
        LAN_MAX=$(awk -F'/' '/rtt min/ {print $6}' <<< "$lan_raw")
        LAN_AVG=$(awk -F'/' '/rtt min/ {print $5}' <<< "$lan_raw")

        # Потери из строки "X packets transmitted, Y received, Z% packet loss"
        LAN_LOSS=$(awk '/packet loss/ {gsub(/%/,""); print $6}' <<< "$lan_raw")
    else
        LAN_MIN="N/A"; LAN_MAX="N/A"; LAN_AVG="N/A"; LAN_LOSS="N/A"
        log_error "Не удалось определить шлюз"
    fi

    # WAN — пинг до первого хопа провайдера
    if [[ -n "$WAN_HOP" && "$WAN_HOP" != "*" ]]; then
        local wan_raw
        wan_raw=$(ping -c 10 -i 0.2 -W 2 "$WAN_HOP" 2>/dev/null)

        WAN_MIN=$(awk -F'/' '/rtt min/ {print $4}' <<< "$wan_raw")
        WAN_MAX=$(awk -F'/' '/rtt min/ {print $6}' <<< "$wan_raw")
        WAN_AVG=$(awk -F'/' '/rtt min/ {print $5}' <<< "$wan_raw")
        WAN_LOSS=$(awk '/packet loss/ {gsub(/%/,""); print $6}' <<< "$wan_raw")
    else
        WAN_MIN="N/A"; WAN_MAX="N/A"; WAN_AVG="N/A"; WAN_LOSS="N/A"
        log_error "Не удалось определить WAN-хоп (получено: '$WAN_HOP')"
    fi
}

# =============================================================================
# 3. Нагрузка на интерфейс (до и после замера — delta)
# =============================================================================

collect_bandwidth_usage() {
    # Читаем счётчики байт из sysfs — атомарно, без внешних утилит
    local rx_file="/sys/class/net/$NET_IFACE/statistics/rx_bytes"
    local tx_file="/sys/class/net/$NET_IFACE/statistics/tx_bytes"

    if [[ ! -f "$rx_file" ]]; then
        BW_RX="N/A"; BW_TX="N/A"
        log_error "Интерфейс $NET_IFACE не найден в sysfs"
        return
    fi

    local rx1 tx1 rx2 tx2
    rx1=$(cat "$rx_file"); tx1=$(cat "$tx_file")
    sleep 3
    rx2=$(cat "$rx_file"); tx2=$(cat "$tx_file")

    # Мегабит в секунду
    BW_RX=$(awk "BEGIN {printf \"%.2f\", ($rx2 - $rx1) * 8 / 3 / 1048576}")
    BW_TX=$(awk "BEGIN {printf \"%.2f\", ($tx2 - $tx1) * 8 / 3 / 1048576}")

    # Активные соединения (не требует root)
    CONN_COUNT=$(ss -tn state established 2>/dev/null | tail -n +2 | wc -l)
}

# =============================================================================
# 4. WiFi статистика (расширенная)
# =============================================================================

collect_wifi() {
    # Базовая инфа через nmcli
    local wifi_line
    wifi_line=$(nmcli -t -f active,ssid,signal dev wifi 2>/dev/null | grep '^yes:')

    WIFI_SSID=$(cut -d: -f2 <<< "$wifi_line")
    WIFI_SIGNAL_PCT=$(cut -d: -f3 <<< "$wifi_line")

    if [[ -z "$WIFI_SSID" ]]; then
        # Не WiFi интерфейс — пропускаем блок
        WIFI_ACTIVE=false
        return
    fi
    WIFI_ACTIVE=true

    # Расширенная статистика через iw (нужен iw)
    local iw_data
    iw_data=$(iw dev "$NET_IFACE" station dump 2>/dev/null | head -40)

    # signal в dBm (точнее чем %)
    WIFI_SIGNAL_DBM=$(awk '/signal:/ {print $2, $3}' <<< "$iw_data")

    # Физическая скорость линка (то, что согласовали антенны)
    WIFI_TX_BITRATE=$(awk '/tx bitrate:/ {print $3, $4}' <<< "$iw_data")
    WIFI_RX_BITRATE=$(awk '/rx bitrate:/ {print $3, $4}' <<< "$iw_data")

    # Ретрансмиты — ключевой индикатор помех на радиоканале
    local tx_retries tx_failed
    tx_retries=$(awk '/tx retries:/ {print $3}' <<< "$iw_data")
    tx_failed=$(awk '/tx failed:/ {print $3}'   <<< "$iw_data")
    WIFI_RETRIES="${tx_retries:-N/A}"
    WIFI_FAILED="${tx_failed:-N/A}"

    # Канал и ширина полосы
    local iw_info
    iw_info=$(iw dev "$NET_IFACE" info 2>/dev/null)
    WIFI_CHANNEL=$(awk '/channel/ {print $2}' <<< "$iw_info")
    WIFI_WIDTH=$(awk '/width:/ {print $6, $7}' <<< "$iw_info")

    # Шум эфира
    WIFI_NOISE=$(awk '/noise:/ {print $2, $3}' <<< "$iw_data")
}

# =============================================================================
# 5. iperf3 — скорость канала
# =============================================================================

collect_speed() {
    local iperf_data=""

    for port in $IPERF_PORTS; do
        local result
        result=$(iperf3 -c "$IPERF_HOST" -p "$port" -t 5 -J 2>/dev/null)

        # Проверяем что нет поля .error и есть .end
        if [[ -n "$result" ]] && \
           jq -e '.end' <<< "$result" > /dev/null 2>&1 && \
           ! jq -e '.error' <<< "$result" > /dev/null 2>&1; then
            iperf_data="$result"
            break
        fi
    done

    if [[ -z "$iperf_data" ]]; then
        SPEED="N/A"
        IPERF_TIMESTAMP=""
        log_error "iperf3 не смог подключиться ни к одному порту на $IPERF_HOST"
        return
    fi

    SPEED=$(jq -r '.end.sum_received.bits_per_second / 1048576' <<< "$iperf_data")
    SPEED=$(printf "%.2f" "$SPEED")

    # Берём timestamp из iperf (он точнее чем date в момент запуска скрипта)
    IPERF_TIMESTAMP=$(date -d @$(jq -r '.start.timestamp.timesecs' \
        <<< "$iperf_data") +'[%Y-%m-%d | %H:%M:%S]')
}

# =============================================================================
# 6. MTR при аномалии — запускаем асинхронно, чтобы не блокировать лог
# =============================================================================

trigger_mtr_if_needed() {
    local reason="$1"

    # Не запускаем mtr чаще раза в 10 минут
    local mtr_lock="$LOG_DIR/.mtr_lock"
    if [[ -f "$mtr_lock" ]]; then
        local lock_age=$(( $(date +%s) - $(stat -c %Y "$mtr_lock") ))
        [[ $lock_age -lt 600 ]] && return
    fi
    touch "$mtr_lock"

    local mtr_log="$LOG_DIR/mtr_$(date +'%Y-%m-%d_%H-%M-%S').log"

    # Запускаем в фоне — не задерживаем основной лог
    (
        echo "=== MTR triggered: $reason ==="
        echo "Time: $(date +'%Y-%m-%d %H:%M:%S')"
        echo "--- Google ---"
        mtr --report --report-cycles 20 --json "$HOST_GOOGLE" 2>/dev/null \
            | jq '.' 
        echo "--- Yandex ---"
        mtr --report --report-cycles 20 --json "$HOST_YANDEX" 2>/dev/null \
            | jq '.'
    ) >> "$mtr_log" &
}

check_anomalies() {
    local reasons=()

    # Проверяем jitter
    for jitter in "$GOOGLE_JITTER" "$YANDEX_JITTER"; do
        if [[ "$jitter" != "N/A" ]] && \
           awk "BEGIN {exit !($jitter > $JITTER_THRESHOLD)}"; then
            reasons+=("jitter=${jitter}ms")
            break
        fi
    done

    # Проверяем max latency
    for max in "$GOOGLE_MAX" "$YANDEX_MAX"; do
        if [[ "$max" != "N/A" ]] && \
           awk "BEGIN {exit !($max > $LATENCY_THRESHOLD)}"; then
            reasons+=("max_latency=${max}ms")
            break
        fi
    done

    # Проверяем потери
    for loss in "$GOOGLE_LOSS" "$YANDEX_LOSS"; do
        if [[ "$loss" != "N/A" ]] && \
           awk "BEGIN {exit !($loss > $LOSS_THRESHOLD)}"; then
            reasons+=("packet_loss=${loss}%")
            break
        fi
    done

    if [[ ${#reasons[@]} -gt 0 ]]; then
        trigger_mtr_if_needed "$(IFS=', '; echo "${reasons[*]}")"
    fi
}

# =============================================================================
# 7. Сборка и запись лога
# =============================================================================

write_log() {
    local time="${IPERF_TIMESTAMP:-[$(date +'%Y-%m-%d | %H:%M:%S')]}"

    {
        printf -- "-== %s ==-\n" "$time"

        # --- Ping внешних хостов ---
        printf "%-12s\n" "[Ping]"
        printf "%-12s\tmin=%-8s\tmax=%-8s\tavg=%-8s\tjitter=%-8s\tloss=%s%%\n" \
            "Google"     "$GOOGLE_MIN" "$GOOGLE_MAX" \
                         "$GOOGLE_AVG" "$GOOGLE_JITTER" "$GOOGLE_LOSS"
        printf "%-12s\tmin=%-8s\tmax=%-8s\tavg=%-8s\tjitter=%-8s\tloss=%s%%\n" \
            "Yandex"     "$YANDEX_MIN" "$YANDEX_MAX" \
                         "$YANDEX_AVG" "$YANDEX_JITTER" "$YANDEX_LOSS"
        printf "%-12s\tmin=%-8s\tmax=%-8s\tavg=%-8s\tjitter=%-8s\tloss=%s%%\n" \
            "Cloudflare" "$CF_MIN"     "$CF_MAX" \
                         "$CF_AVG"     "$CF_JITTER"     "$CF_LOSS"

        # --- LAN / WAN ---
        printf "%-12s\n" "[Hops]"
        printf "%-12s\tip=%-16s\tmin=%-8s\tmax=%-8s\tavg=%-8s\tloss=%s%%\n" \
            "LAN-GW"  "$GATEWAY"  "$LAN_MIN" "$LAN_MAX" "$LAN_AVG" "$LAN_LOSS"
        printf "%-12s\tip=%-16s\tmin=%-8s\tmax=%-8s\tavg=%-8s\tloss=%s%%\n" \
            "WAN-Hop" "$WAN_HOP"  "$WAN_MIN" "$WAN_MAX" "$WAN_AVG" "$WAN_LOSS"

        # --- WiFi ---
        if [[ "$WIFI_ACTIVE" == true ]]; then
            printf "%-12s\n" "[WiFi]"
            printf "%-12s\tssid=%-20s\tsignal_pct=%s%%\tsignal_dbm=%s\n" \
                "Interface" "$WIFI_SSID" "$WIFI_SIGNAL_PCT" "$WIFI_SIGNAL_DBM"
            printf "%-12s\tchannel=%-5s\twidth=%s\n" \
                "Radio" "$WIFI_CHANNEL" "$WIFI_WIDTH"
            printf "%-12s\ttx=%-12s\trx=%s\n" \
                "PHY-rate" "$WIFI_TX_BITRATE" "$WIFI_RX_BITRATE"
            printf "%-12s\tretries=%-8s\tfailed=%s\n" \
                "Errors" "$WIFI_RETRIES" "$WIFI_FAILED"
            printf "%-12s\tnoise=%s\n" \
                "Noise" "$WIFI_NOISE"
        fi

        # --- Нагрузка на канал ---
        printf "%-12s\n" "[Load]"
        printf "%-12s\trx=%-12s\ttx=%s Mb/s\n" \
            "Bandwidth" "$BW_RX" "$BW_TX"
        printf "%-12s\tcount=%s\n" \
            "Connections" "$CONN_COUNT"

        # --- Скорость (iperf3) ---
        printf "%-12s\n" "[Stats]"
        printf "%-12s\tspeed=%.2f Mb/s\n" "Network" "$SPEED"

        printf -- "-================================-\n"

    } | tee -a "$CURRENT_LOG"
    # tee — дублирует вывод в терминал при ручном запуске
}

# =============================================================================
# Main
# =============================================================================

main() {
    # Запускаем независимые сборщики параллельно там где можно
    collect_speed &          # iperf3 — долгий, запускаем первым
    local speed_pid=$!

    collect_ping             # fping — ~2 сек
    collect_lan_wan          # ping до шлюза и WAN-хопа
    collect_wifi             # iw + nmcli — мгновенно
    collect_bandwidth_usage  # 3 сек sleep внутри

    wait $speed_pid          # ждём iperf3

    check_anomalies          # запускает mtr в фоне если нужно
    write_log
}

main

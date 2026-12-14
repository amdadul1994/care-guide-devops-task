#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

# Default thresholds (percentage)
CPU_WARN=90
MEM_WARN=85
DISK_WARN=80

CPU_CRIT=95
MEM_CRIT=95
DISK_CRIT=90

CPU_CRIT_SET=false
MEM_CRIT_SET=false
DISK_CRIT_SET=false

LOG_FILE="health_log.txt"
MAX_LOG_BYTES=1048576
LOG_KEEP=5
OUTPUT_JSON=false

usage() {
  cat <<'EOF'
Usage: system_health.sh [OPTIONS]

Collects CPU usage, memory usage, disk usage across mounted filesystems,
load average, and the top 5 processes by memory, logs a timestamped entry,
evaluates thresholds, and returns a monitoring-friendly exit code.

Options:
  --cpu <percent>            CPU warning threshold (default: 90)
  --mem <percent>            Memory warning threshold (default: 85)
  --disk <percent>           Disk warning threshold (default: 80)
  --crit-cpu <percent>       CPU critical threshold (default: 95)
  --crit-mem <percent>       Memory critical threshold (default: 95)
  --crit-disk <percent>      Disk critical threshold (default: 90)
  --log-file <path>          Log file path (default: health_log.txt)
  --max-log-bytes <bytes>    Rotate log file at or above size in bytes (default: 1048576)
  --log-keep <count>         Number of rotated log backups to keep (default: 5)
  --json                     Output report as JSON
  -h, --help                 Show this help message and exit

Exit Codes:
  0  Healthy (all metrics below warning thresholds)
  1  Warning (at least one metric >= warning threshold and none critical)
  2  Critical (at least one metric >= critical threshold)

Examples:
  ./system_health.sh
  ./system_health.sh --disk 80 --cpu 90 --mem 85
  ./system_health.sh --json --log-file /var/log/careguide/health_log.txt
EOF
}

die() {
  printf '[ERROR] %s\n' "$1" >&2
  exit 2
}

validate_percentage() {
  local name="$1"
  local value="$2"
  if [[ ! "$value" =~ ^[0-9]+$ ]] || ((value < 1 || value > 100)); then
    die "${name} must be an integer between 1 and 100 (got '${value}')"
  fi
}

validate_positive_int() {
  local name="$1"
  local value="$2"
  if [[ ! "$value" =~ ^[0-9]+$ ]] || ((value < 1)); then
    die "${name} must be a positive integer (got '${value}')"
  fi
}

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '%s' "$s"
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      --cpu)
        (($# >= 2)) || die "--cpu requires a value"
        validate_percentage "--cpu" "$2"
        CPU_WARN="$2"
        shift 2
        ;;
      --mem)
        (($# >= 2)) || die "--mem requires a value"
        validate_percentage "--mem" "$2"
        MEM_WARN="$2"
        shift 2
        ;;
      --disk)
        (($# >= 2)) || die "--disk requires a value"
        validate_percentage "--disk" "$2"
        DISK_WARN="$2"
        shift 2
        ;;
      --crit-cpu)
        (($# >= 2)) || die "--crit-cpu requires a value"
        validate_percentage "--crit-cpu" "$2"
        CPU_CRIT="$2"
        CPU_CRIT_SET=true
        shift 2
        ;;
      --crit-mem)
        (($# >= 2)) || die "--crit-mem requires a value"
        validate_percentage "--crit-mem" "$2"
        MEM_CRIT="$2"
        MEM_CRIT_SET=true
        shift 2
        ;;
      --crit-disk)
        (($# >= 2)) || die "--crit-disk requires a value"
        validate_percentage "--crit-disk" "$2"
        DISK_CRIT="$2"
        DISK_CRIT_SET=true
        shift 2
        ;;
      --log-file)
        (($# >= 2)) || die "--log-file requires a value"
        LOG_FILE="$2"
        shift 2
        ;;
      --max-log-bytes)
        (($# >= 2)) || die "--max-log-bytes requires a value"
        validate_positive_int "--max-log-bytes" "$2"
        MAX_LOG_BYTES="$2"
        shift 2
        ;;
      --log-keep)
        (($# >= 2)) || die "--log-keep requires a value"
        validate_positive_int "--log-keep" "$2"
        LOG_KEEP="$2"
        shift 2
        ;;
      --json)
        OUTPUT_JSON=true
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        die "Unknown option: $1 (use --help for usage)"
        ;;
    esac
  done

  if [[ "$CPU_CRIT_SET" == false ]] && ((CPU_CRIT <= CPU_WARN)); then
    CPU_CRIT=$((CPU_WARN + 5))
    ((CPU_CRIT > 100)) && CPU_CRIT=100
  fi
  if [[ "$MEM_CRIT_SET" == false ]] && ((MEM_CRIT <= MEM_WARN)); then
    MEM_CRIT=$((MEM_WARN + 5))
    ((MEM_CRIT > 100)) && MEM_CRIT=100
  fi
  if [[ "$DISK_CRIT_SET" == false ]] && ((DISK_CRIT <= DISK_WARN)); then
    DISK_CRIT=$((DISK_WARN + 5))
    ((DISK_CRIT > 100)) && DISK_CRIT=100
  fi
}

rotate_logs() {
  local log_dir
  log_dir="$(dirname "$LOG_FILE")"
  mkdir -p "$log_dir"

  if [[ ! -f "$LOG_FILE" ]]; then
    return 0
  fi

  local file_size
  file_size="$(wc -c < "$LOG_FILE" | tr -d '[:space:]')"
  if ((file_size < MAX_LOG_BYTES)); then
    return 0
  fi

  local i prev
  for ((i = LOG_KEEP; i >= 2; i--)); do
    prev=$((i - 1))
    if [[ -f "${LOG_FILE}.${prev}" ]]; then
      mv -f "${LOG_FILE}.${prev}" "${LOG_FILE}.${i}"
    fi
  done

  mv -f "$LOG_FILE" "${LOG_FILE}.1"
  : > "$LOG_FILE"
}

read_cpu_stat() {
  awk '/^cpu / {
    idle = $5 + $6
    total = $2 + $3 + $4 + $5 + $6 + $7 + $8 + $9
    printf "%s %s\n", total, idle
    exit
  }' /proc/stat
}

collect_cpu_usage() {
  local sample1 sample2 total1 idle1 total2 idle2 d_total d_idle
  sample1="$(read_cpu_stat)"
  sleep 0.5
  sample2="$(read_cpu_stat)"

  read -r total1 idle1 <<< "$sample1"
  read -r total2 idle2 <<< "$sample2"

  d_total=$((total2 - total1))
  d_idle=$((idle2 - idle1))

  if ((d_total <= 0)); then
    CPU_PCT="0.0"
    CPU_INT=0
    return 0
  fi

  CPU_PCT="$(awk -v dt="$d_total" -v di="$d_idle" 'BEGIN { printf "%.1f", ((dt - di) / dt) * 100 }')"
  CPU_INT="$(awk -v pct="$CPU_PCT" 'BEGIN { printf "%d", pct + 0.5 }')"
}

collect_memory_usage() {
  local mem_info
  mem_info="$(awk '
    /^MemTotal:/     { total = $2 }
    /^MemAvailable:/ { avail = $2 }
    END {
      used = total - avail
      pct = (total > 0) ? (used / total) * 100 : 0
      printf "%.0f %.0f %.1f %d\n", used / 1024, total / 1024, pct, pct + 0.5
    }
  ' /proc/meminfo)"

  read -r MEM_USED_MB MEM_TOTAL_MB MEM_PCT MEM_INT <<< "$mem_info"
}

collect_load_average() {
  read -r LOAD_1M LOAD_5M LOAD_15M _ < /proc/loadavg
}

collect_disks() {
  DISK_LINES=()
  local line fs size_kb used_kb avail_kb pct_str pct mount
  while IFS= read -r line; do
    read -r fs size_kb used_kb avail_kb pct_str mount <<< "$line"
    pct="${pct_str%%%}"
    DISK_LINES+=("${fs}|${size_kb}|${used_kb}|${avail_kb}|${pct}|${mount}")
  done < <(df -P -k -x tmpfs -x devtmpfs -x squashfs 2>/dev/null | awk 'NR > 1 && $1 != "none" { print $1, $2, $3, $4, $5, $6 }')
}

collect_top_processes() {
  TOP_PROCS=()
  local pid mem_pct cpu_pct rss_kb comm
  while read -r pid mem_pct cpu_pct rss_kb comm; do
    [[ -n "$pid" ]] || continue
    TOP_PROCS+=("${pid}|${comm}|${mem_pct}|${cpu_pct}|${rss_kb}")
  done < <(ps -eo pid=,%mem=,%cpu=,rss=,comm= --sort=-rss | head -n 5)
}

evaluate_thresholds() {
  WARNINGS=()
  CRITICALS=()
  EXIT_CODE=0

  if ((CPU_INT >= CPU_CRIT)); then
    CRITICALS+=("CPU usage ${CPU_PCT}% >= critical threshold ${CPU_CRIT}%")
    EXIT_CODE=2
  elif ((CPU_INT >= CPU_WARN)); then
    WARNINGS+=("CPU usage ${CPU_PCT}% >= warning threshold ${CPU_WARN}%")
    ((EXIT_CODE < 1)) && EXIT_CODE=1
  fi

  if ((MEM_INT >= MEM_CRIT)); then
    CRITICALS+=("Memory usage ${MEM_PCT}% (${MEM_USED_MB}MiB/${MEM_TOTAL_MB}MiB) >= critical threshold ${MEM_CRIT}%")
    EXIT_CODE=2
  elif ((MEM_INT >= MEM_WARN)); then
    WARNINGS+=("Memory usage ${MEM_PCT}% (${MEM_USED_MB}MiB/${MEM_TOTAL_MB}MiB) >= warning threshold ${MEM_WARN}%")
    ((EXIT_CODE < 1)) && EXIT_CODE=1
  fi

  local entry fs _size _used _avail pct mount
  for entry in "${DISK_LINES[@]}"; do
    IFS='|' read -r fs _size _used _avail pct mount <<< "$entry"
    if [[ ! "$pct" =~ ^[0-9]+$ ]]; then
      continue
    fi
    if ((pct >= DISK_CRIT)); then
      CRITICALS+=("Disk usage on ${mount} (${fs}) ${pct}% >= critical threshold ${DISK_CRIT}%")
      EXIT_CODE=2
    elif ((pct >= DISK_WARN)); then
      WARNINGS+=("Disk usage on ${mount} (${fs}) ${pct}% >= warning threshold ${DISK_WARN}%")
      ((EXIT_CODE < 1)) && EXIT_CODE=1
    fi
  done

  case "$EXIT_CODE" in
    0) STATUS="healthy" ;;
    1) STATUS="warning" ;;
    2) STATUS="critical" ;;
  esac
}

build_text_report() {
  local entry fs size_kb used_kb _avail_kb pct mount
  local pid comm mem_pct cpu_pct rss_kb rss_mb
  local msg

  printf '=== System Health Report [%s] (%s) ===\n' "$TIMESTAMP" "$STATUS"
  printf 'Host:         %s\n' "$HOSTNAME_VAL"
  printf 'CPU Usage:    %s%% (warn: %s%%, crit: %s%%)\n' "$CPU_PCT" "$CPU_WARN" "$CPU_CRIT"
  printf 'Memory Usage: %s%% (%s MiB / %s MiB) (warn: %s%%, crit: %s%%)\n' "$MEM_PCT" "$MEM_USED_MB" "$MEM_TOTAL_MB" "$MEM_WARN" "$MEM_CRIT"
  printf 'Load Average: %s (1m), %s (5m), %s (15m)\n' "$LOAD_1M" "$LOAD_5M" "$LOAD_15M"
  printf 'Filesystems (warn: %s%%, crit: %s%%):\n' "$DISK_WARN" "$DISK_CRIT"
  for entry in "${DISK_LINES[@]}"; do
    IFS='|' read -r fs size_kb used_kb _avail_kb pct mount <<< "$entry"
    printf '  - %-20s %3s%% used (%s MiB / %s MiB) [%s]\n' \
      "$mount" "$pct" "$((used_kb / 1024))" "$((size_kb / 1024))" "$fs"
  done
  printf 'Top 5 Processes by Memory:\n'
  for entry in "${TOP_PROCS[@]}"; do
    IFS='|' read -r pid comm mem_pct cpu_pct rss_kb <<< "$entry"
    rss_mb=$((rss_kb / 1024))
    printf '  - PID %-7s %-20s MEM: %5s%% (%s MiB) CPU: %5s%%\n' \
      "$pid" "$comm" "$mem_pct" "$rss_mb" "$cpu_pct"
  done

  if ((${#WARNINGS[@]} > 0)); then
    for msg in "${WARNINGS[@]}"; do
      printf '[WARNING] %s\n' "$msg"
    done
  fi
  if ((${#CRITICALS[@]} > 0)); then
    for msg in "${CRITICALS[@]}"; do
      printf '[CRITICAL] %s\n' "$msg"
    done
  fi
}

build_json_report() {
  local first entry fs size_kb used_kb avail_kb pct mount
  local pid comm mem_pct cpu_pct rss_kb msg

  printf '{"timestamp":"%s","hostname":"%s","status":"%s","exit_code":%d,' \
    "$(json_escape "$TIMESTAMP")" \
    "$(json_escape "$HOSTNAME_VAL")" \
    "$(json_escape "$STATUS")" \
    "$EXIT_CODE"

  printf '"cpu":{"usage_percent":%s,"warn_threshold":%d,"critical_threshold":%d},' \
    "$CPU_PCT" "$CPU_WARN" "$CPU_CRIT"

  printf '"memory":{"used_mib":%s,"total_mib":%s,"usage_percent":%s,"warn_threshold":%d,"critical_threshold":%d},' \
    "$MEM_USED_MB" "$MEM_TOTAL_MB" "$MEM_PCT" "$MEM_WARN" "$MEM_CRIT"

  printf '"load_average":{"1m":%s,"5m":%s,"15m":%s},' \
    "$LOAD_1M" "$LOAD_5M" "$LOAD_15M"

  printf '"disks":['
  first=true
  for entry in "${DISK_LINES[@]}"; do
    IFS='|' read -r fs size_kb used_kb avail_kb pct mount <<< "$entry"
    if [[ "$first" == true ]]; then
      first=false
    else
      printf ','
    fi
    printf '{"filesystem":"%s","mountpoint":"%s","used_mib":%d,"available_mib":%d,"total_mib":%d,"usage_percent":%s}' \
      "$(json_escape "$fs")" \
      "$(json_escape "$mount")" \
      "$((used_kb / 1024))" \
      "$((avail_kb / 1024))" \
      "$((size_kb / 1024))" \
      "$pct"
  done
  printf '],'

  printf '"top_processes":['
  first=true
  for entry in "${TOP_PROCS[@]}"; do
    IFS='|' read -r pid comm mem_pct cpu_pct rss_kb <<< "$entry"
    if [[ "$first" == true ]]; then
      first=false
    else
      printf ','
    fi
    printf '{"pid":%s,"command":"%s","memory_percent":%s,"cpu_percent":%s,"rss_kib":%s}' \
      "$pid" \
      "$(json_escape "$comm")" \
      "$mem_pct" \
      "$cpu_pct" \
      "$rss_kb"
  done
  printf '],'

  printf '"warnings":['
  first=true
  if ((${#WARNINGS[@]} > 0)); then
    for msg in "${WARNINGS[@]}"; do
      if [[ "$first" == true ]]; then
        first=false
      else
        printf ','
      fi
      printf '"%s"' "$(json_escape "$msg")"
    done
  fi
  printf '],'

  printf '"criticals":['
  first=true
  if ((${#CRITICALS[@]} > 0)); then
    for msg in "${CRITICALS[@]}"; do
      if [[ "$first" == true ]]; then
        first=false
      else
        printf ','
      fi
      printf '"%s"' "$(json_escape "$msg")"
    done
  fi
  printf ']}\n'
}

main() {
  parse_args "$@"

  TIMESTAMP="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  HOSTNAME_VAL="$(hostname -f 2>/dev/null || hostname)"

  collect_cpu_usage
  collect_memory_usage
  collect_load_average
  collect_disks
  collect_top_processes
  evaluate_thresholds

  rotate_logs

  local report msg
  if [[ "$OUTPUT_JSON" == true ]]; then
    report="$(build_json_report)"
    printf '%s\n' "$report" >> "$LOG_FILE"
    printf '%s\n' "$report"
    if ((${#WARNINGS[@]} > 0)); then
      for msg in "${WARNINGS[@]}"; do
        printf '[WARNING] %s\n' "$msg" >&2
      done
    fi
    if ((${#CRITICALS[@]} > 0)); then
      for msg in "${CRITICALS[@]}"; do
        printf '[CRITICAL] %s\n' "$msg" >&2
      done
    fi
  else
    report="$(build_text_report)"
    printf '%s\n\n' "$report" >> "$LOG_FILE"
    printf '%s\n' "$report"
  fi

  exit "$EXIT_CODE"
}

main "$@"

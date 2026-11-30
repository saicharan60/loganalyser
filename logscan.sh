#!/usr/bin/env bash
# logscan.sh - scan log file(s) for errors, warnings, causes, "file not found", etc.
#
# Log files can be passed as arguments OR via the LOG_FILES variable:
#   ./logscan.sh app.log
#   ./logscan.sh /var/log/*.log other.log.gz
#   LOG_FILES="a.log b.log" ./logscan.sh
#
# Run with -h for all options.

set -u

# ---------- Configurable variables (override via environment) ----------
LOG_FILES="${LOG_FILES:-}"                 # space-separated list of log files
CONTEXT="${CONTEXT:-0}"                    # lines of context around each match
TAIL_LINES="${TAIL_LINES:-0}"              # only scan the last N lines (0 = all)
MAX_MATCHES="${MAX_MATCHES:-50}"           # max matches shown per category per file
TOP_N="${TOP_N:-10}"                       # how many repeated messages to show
SINCE_PATTERN="${SINCE_PATTERN:-}"         # only lines matching this regex onwards (e.g. "2026-11-30 16:")
CATEGORIES="${CATEGORIES:-all}"            # comma list: error,warn,cause,notfound,perm,network,resource,exception
EXTRA_PATTERN="${EXTRA_PATTERN:-}"         # extra custom regex to search for
SUMMARY_ONLY="${SUMMARY_ONLY:-0}"          # 1 = counts + top messages only
USE_COLOR="${USE_COLOR:-auto}"             # auto|1|0

# ---------- Patterns (extended regex, case-insensitive) ----------
PAT_error='\b(error|err|fatal|critical|crit|severe|failed|failure|panic|abort(ed)?|denied)\b'
PAT_warn='\b(warn|warning|deprecated|retry(ing)?|slow)\b'
PAT_cause='(caused by|root cause|reason[:=]|because|due to|underlying|failed to|unable to|cannot|can.t)'
PAT_notfound='(no such file|file not found|not found|cannot find|could not find|does not exist|missing file|ENOENT|FileNotFound|404)'
PAT_perm='(permission denied|access denied|forbidden|unauthori[sz]ed|EACCES|EPERM|401|403|operation not permitted)'
PAT_network='(connection (refused|reset|timed out|closed)|timed? ?out|timeout|unreachable|ECONNREFUSED|ECONNRESET|ETIMEDOUT|DNS|name resolution|SSL|TLS|certificate|broken pipe)'
PAT_resource='(out of memory|OOM|oom-kill|no space left|disk full|too many open files|EMFILE|ENOSPC|memory leak|stack overflow|segfault|segmentation fault|core dumped)'
PAT_exception='(exception|traceback|stack ?trace|^\s+at [A-Za-z0-9_.$]+\(|panic:|NullPointer|\bat .+:[0-9]+)'

usage() {
  cat <<EOF
Usage: $(basename "$0") [options] [logfile ...]

Scan one or more log files for errors, warnings, causes, file-not-found,
permission, network, resource and exception problems.

Log files can be given as arguments or via the LOG_FILES variable
(space-separated). Supports plain text and .gz files.

Options:
  -c N      Context lines around each match           (CONTEXT, default $CONTEXT)
  -t N      Only scan last N lines of each file       (TAIL_LINES, default all)
  -m N      Max matches shown per category per file   (MAX_MATCHES, default $MAX_MATCHES)
  -n N      Top N repeated messages                   (TOP_N, default $TOP_N)
  -k LIST   Categories, comma-separated               (CATEGORIES, default all)
            error,warn,cause,notfound,perm,network,resource,exception
  -p REGEX  Extra custom regex to search for          (EXTRA_PATTERN)
  -s REGEX  Start scanning from first line matching   (SINCE_PATTERN, e.g. "2026-11-30 16:")
  -S        Summary only (counts + top messages)      (SUMMARY_ONLY=1)
  -o FILE   Also write the report to FILE
  -h        Show this help

Examples:
  $(basename "$0") app.log
  $(basename "$0") -k error,notfound -c 2 /var/log/app/*.log
  $(basename "$0") -S -t 5000 app.log worker.log.gz
  LOG_FILES="a.log b.log" EXTRA_PATTERN="payment|order" $(basename "$0")
EOF
}

OUT_FILE=""
while getopts "c:t:m:n:k:p:s:So:h" opt; do
  case "$opt" in
    c) CONTEXT="$OPTARG" ;;
    t) TAIL_LINES="$OPTARG" ;;
    m) MAX_MATCHES="$OPTARG" ;;
    n) TOP_N="$OPTARG" ;;
    k) CATEGORIES="$OPTARG" ;;
    p) EXTRA_PATTERN="$OPTARG" ;;
    s) SINCE_PATTERN="$OPTARG" ;;
    S) SUMMARY_ONLY=1 ;;
    o) OUT_FILE="$OPTARG" ;;
    h) usage; exit 0 ;;
    *) usage; exit 2 ;;
  esac
done
shift $((OPTIND - 1))

# Collect files: args first, otherwise LOG_FILES variable
FILES=()
if [ "$#" -gt 0 ]; then
  FILES=("$@")
elif [ -n "$LOG_FILES" ]; then
  # shellcheck disable=SC2206
  FILES=($LOG_FILES)
else
  echo "Error: no log files given (pass as args or set LOG_FILES)." >&2
  usage
  exit 2
fi

# Tee to output file if requested
if [ -n "$OUT_FILE" ]; then
  exec > >(tee "$OUT_FILE") 2>&1
fi

# Colors
if [ "$USE_COLOR" = "auto" ]; then
  if [ -t 1 ] && [ -z "$OUT_FILE" ]; then USE_COLOR=1; else USE_COLOR=0; fi
fi
if [ "$USE_COLOR" = "1" ]; then
  RED=$'\033[31m'; YEL=$'\033[33m'; CYA=$'\033[36m'; BLD=$'\033[1m'; RST=$'\033[0m'
else
  RED=""; YEL=""; CYA=""; BLD=""; RST=""
fi

want() { # is category enabled?
  [ "$CATEGORIES" = "all" ] && return 0
  case ",$CATEGORIES," in *",$1,"*) return 0 ;; esac
  return 1
}

# Print file content (handles .gz, tail, since-pattern)
read_log() {
  local f="$1" cmd="cat"
  case "$f" in *.gz) cmd="gzip -dc" ;; esac
  local stream
  stream=$($cmd -- "$f" 2>/dev/null) || true
  [ "$TAIL_LINES" -gt 0 ] 2>/dev/null && stream=$(printf '%s\n' "$stream" | tail -n "$TAIL_LINES")
  if [ -n "$SINCE_PATTERN" ]; then
    printf '%s\n' "$stream" | awk -v p="$SINCE_PATTERN" '$0 ~ p {f=1} f'
  else
    printf '%s\n' "$stream"
  fi
}

# Strip timestamps / numbers / hex ids so repeated messages group together
normalize() {
  sed -E \
    -e 's/[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9:.,+Z-]+//g' \
    -e 's/[A-Z][a-z]{2} +[0-9]+ [0-9:]{8}//g' \
    -e 's/0x[0-9a-fA-F]+/0xN/g' \
    -e 's/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/UUID/g' \
    -e 's/[0-9]+/N/g' \
    -e 's/^[[:space:]]+//' | cut -c1-200
}

scan_category() { # name label color pattern tmpfile
  local name="$1" label="$2" color="$3" pat="$4" tmp="$5"
  want "$name" || return 0
  local total
  total=$(grep -Eic -- "$pat" "$tmp" 2>/dev/null || true)
  total=${total:-0}
  printf '  %s%-12s%s %s\n' "$color" "$label" "$RST" "$total"
  CATEGORY_TOTALS="$CATEGORY_TOTALS$name=$total "
  if [ "$SUMMARY_ONLY" != "1" ] && [ "$total" -gt 0 ]; then
    grep -Ein -C "$CONTEXT" -- "$pat" "$tmp" 2>/dev/null \
      | head -n $((MAX_MATCHES * (2 * CONTEXT + 1))) \
      | sed 's/^/      L/'
    [ "$total" -gt "$MAX_MATCHES" ] && echo "      ... ($((total - MAX_MATCHES)) more, raise with -m)"
  fi
}

EXIT_CODE=0
echo "${BLD}=== Log scan: $(date '+%Y-%m-%d %H:%M:%S') ===${RST}"
echo "Categories: $CATEGORIES | context: $CONTEXT | tail: $TAIL_LINES | max/cat: $MAX_MATCHES"

for f in "${FILES[@]}"; do
  if [ ! -e "$f" ]; then
    echo; echo "${RED}[!] File not found: $f${RST}"
    EXIT_CODE=1
    continue
  fi
  if [ ! -r "$f" ]; then
    echo; echo "${RED}[!] Not readable (permission): $f${RST}"
    EXIT_CODE=1
    continue
  fi

  CUR_FILE="$f"
  CATEGORY_TOTALS=""
  tmp=$(mktemp)
  read_log "$f" > "$tmp"
  lines=$(wc -l < "$tmp" | tr -d ' ')

  echo
  echo "${BLD}############ $f  ($lines lines scanned) ############${RST}"
  echo "${BLD}Summary / matches:${RST}"

  scan_category error     "ERROR"       "$RED" "$PAT_error"     "$tmp"
  scan_category warn      "WARN"        "$YEL" "$PAT_warn"      "$tmp"
  scan_category cause     "CAUSE"       "$CYA" "$PAT_cause"     "$tmp"
  scan_category notfound  "NOT-FOUND"   "$RED" "$PAT_notfound"  "$tmp"
  scan_category perm      "PERMISSION"  "$RED" "$PAT_perm"      "$tmp"
  scan_category network   "NETWORK"     "$YEL" "$PAT_network"   "$tmp"
  scan_category resource  "RESOURCE"    "$RED" "$PAT_resource"  "$tmp"
  scan_category exception "EXCEPTION"   "$RED" "$PAT_exception" "$tmp"
  if [ -n "$EXTRA_PATTERN" ]; then
    scan_category custom  "CUSTOM"      "$CYA" "$EXTRA_PATTERN" "$tmp"
  fi

  # Top repeated error/warn messages
  echo
  echo "${BLD}Top $TOP_N repeated error/warn messages:${RST}"
  grep -Ei -- "$PAT_error|$PAT_warn|$PAT_notfound|$PAT_perm|$PAT_resource" "$tmp" 2>/dev/null \
    | normalize | sort | uniq -c | sort -rn | head -n "$TOP_N" \
    | sed 's/^/  /'

  # First and last error timestamps/lines (helps find when it started)
  first=$(grep -Ein -- "$PAT_error" "$tmp" 2>/dev/null | head -n 1)
  last=$(grep -Ein -- "$PAT_error" "$tmp" 2>/dev/null | tail -n 1)
  if [ -n "$first" ]; then
    echo
    echo "${BLD}First error:${RST} $first"
    echo "${BLD}Last error: ${RST} $last"
  fi

  case "$CATEGORY_TOTALS" in *error=0*) ;; *error=*) EXIT_CODE=1 ;; esac
  rm -f "$tmp"
done

echo
echo "${BLD}=== Done ===${RST}"
exit "$EXIT_CODE"

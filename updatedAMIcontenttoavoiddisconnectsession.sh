#!/usr/bin/env bash
# AMI Cleanup Script (pretty logs, same workflow/logic)
# Usage: ./deleteami_pretty.sh <ami_list.txt>
 
# --- Safety (avoid changing original exit-on-error behavior) ---
set -uo pipefail
 
# --- Colors for console only ---
if [[ -t 1 ]]; then
  BOLD="\033[1m"; DIM="\033[2m"; RESET="\033[0m"
  BLUE="\033[34m"; CYAN="\033[36m"; YELLOW="\033[33m"; RED="\033[31m"; GREEN="\033[32m"
else
  BOLD=""; DIM=""; RESET=""; BLUE=""; CYAN=""; YELLOW=""; RED=""; GREEN=""
fi
 
# --- Args & files ---
if [[ "$#" -ne 1 || ! -f "$1" ]]; then
  echo "Usage: $0 <ami_list.txt>"
  exit 1
fi
INPUT_FILE="$1"
START_TS=$(date +%s)
RUN_ID=$(date +%Y%m%d_%H%M%S)
LOG_FILE="ami_cleanup_${RUN_ID}.log"
 
# --- Helpers: print to console (colored) AND to log (plain) ---
ts() { date +"%Y-%m-%d %H:%M:%S"; }
# $1 level, $2 message
_log() {
  local level="$1"; shift
  local msg="$*"
  local ts_now
  ts_now="$(ts)"
  # file (plain)
  printf "%s %-7s %s\n" "$ts_now" "[$level]" "$msg" >> "$LOG_FILE"
}
info()    { echo -e "${DIM}$(ts) [INFO]${RESET}  $*";    _log INFO "$*"; }
note()    { echo -e "$(ts) ${CYAN}[NOTE]${RESET}  $*";    _log NOTE "$*"; }
ok()      { echo -e "$(ts) ${GREEN}[ OK ]${RESET}  $*";   _log OK   "$*"; }
warn()    { echo -e "$(ts) ${YELLOW}[WARN]${RESET}  $*";  _log WARN "$*"; }
err()     { echo -e "$(ts) ${RED}[FAIL]${RESET}  $*";     _log FAIL "$*"; }
step()    {
  # Progress header like: [3/8] Processing: ami-xxxx
  echo -e "${BOLD}${BLUE}$*${RESET}"
  _log STEP "$*"
}
 
banner() {
  local title="$1"
  local line="────────────────────────────────────────────────────────"
  echo -e "${BOLD}${line}\n${title}\n${line}${RESET}"
  printf "%s %s %s\n" "========" "$title" "========" >> "$LOG_FILE"
}
 
# --- Read/clean AMI list (same as your logic) ---
# Keep comment stripping and blank-line removal behavior
TOTAL=$(
  grep -v '^#' "$INPUT_FILE" \
  | sed 's/#.*//' \
  | sed '/^$/d' \
  | wc -l | awk '{print $1}'
)
 
banner "AMI Cleanup – $(date)  •  Log: $LOG_FILE"
note   "Input file: $INPUT_FILE"
note   "Total AMIs detected: $TOTAL"
echo
 
# Show AMI list preview like original
echo -e "${BOLD}=== AMIs to Delete ===${RESET}"
nl -ba "$INPUT_FILE" | sed 's/^/  /'
echo -e "${BOLD}======================${RESET}"
echo
 
# Confirm once (same behavior)
read -p "Proceed? (y/N): " -n 1 -r
echo
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
  warn "Cancelled by user."
  exit 0
fi
 
note "Starting… log file: $LOG_FILE"
echo
 
# --- Counters (same names) ---
SUCCESS=0
FAILED=0
COUNT=0
 
# --- Main loop (same workflow and messages) ---
while IFS= read -r ami_id_raw; do
  # Clean AMI ID like original
  ami_id=$(echo "$ami_id_raw" | sed -e 's/#.*//' -e 's/^ *//' -e 's/ *$//')
  [[ -z "$ami_id" ]] && continue
 
  ((COUNT++))
  step "[${COUNT}/${TOTAL}] Processing: ${ami_id}"
 
  # Throttle every 2 (same cadence & text)
  if [[ $((COUNT % 2)) -eq 0 && $COUNT -ne $TOTAL ]]; then
    note "Pausing 2s..."
    sleep 2
  fi
 
  # Check existence (same semantics)
  if ! aws ec2 describe-images --image-ids "$ami_id" &>/dev/null; then
    err "✗ Not found"
    ((FAILED++))
    echo
    continue
  fi
 
  # Fetch snapshots (same query/output)
  SNAPS=$(aws ec2 describe-images --image-ids "$ami_id" \
          --query 'Images[].BlockDeviceMappings[].Ebs.SnapshotId' \
          --output text 2>/dev/null)
 
  # Deregister (same message lines)
  info "Deregistering..."
  if aws ec2 deregister-image --image-id "$ami_id" &>>"$LOG_FILE"; then
    ok "✓ Deregistered"
    ((SUCCESS++))

    # --- Minimal addition: prompt after every 100 successful cleanups ---
    if (( SUCCESS % 100 == 0 )); then
      note "Completed $SUCCESS AMI(s) successfully so far."
      read -p "Still want to continue or not (Y/N): " -n 1 -r
      echo
      if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        warn "Stopped by user after $SUCCESS successes and $FAILED failures."
        break
      fi
    fi
    # --- End of addition ---

  else
    err "✗ Failed to deregister"
    ((FAILED++))
    echo
    continue
  fi
 
  # Delete snapshots (same wording)
  for snap in $SNAPS; do
    info "Deleting snapshot: $snap"
    aws ec2 delete-snapshot --snapshot-id "$snap" &>>"$LOG_FILE"
    sleep 1
  done
 
  # Small settling delay (as before)
  sleep 2
  echo
done < "$INPUT_FILE"
 
# --- Summary (same counts) ---
banner "COMPLETED"
note   "Total:   $TOTAL"
ok     "Success: $SUCCESS"
([ "$FAILED" -eq 0 ] && ok "Failed:  $FAILED") || err "Failed:  $FAILED"
 
END_TS=$(date +%s)
DUR=$((END_TS - START_TS))
echo
note "Duration: ${DUR}s"
note "Log file: $LOG_FILE"

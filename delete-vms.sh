#!/bin/bash
set -euo pipefail

# ─── Defaults ─────────────────────────────────────────────────────────────────
TAG_PROJECT=""
TAG_ENV="uat"
DRY_RUN=false
SKIP_CONFIRM=false

# ─── Parse flags ──────────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true;      shift ;;
    --yes)     SKIP_CONFIRM=true; shift ;;
    --tag)     TAG_PROJECT="$2";  shift 2 ;;
    -h|--help)
      echo "Usage: $0 [--dry-run] [--yes] [--tag PROJECT_TAG]"
      echo "  Interactively selects region(s) and terminates tagged Redis VMs."
      echo ""
      echo "  --tag TAG   Project tag to match (e.g. mythos-a1b2c3)"
      exit 0 ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

if [[ -z "$TAG_PROJECT" ]]; then
  read -r -p "Enter the project tag (e.g. mythos-a1b2c3): " TAG_PROJECT
  if [[ -z "$TAG_PROJECT" ]]; then
    echo "ERROR: Tag is required."; exit 1
  fi
fi

# ─── Helpers ──────────────────────────────────────────────────────────────────
log()  { printf '\n\033[1;34m==>\033[0m \033[1m%s\033[0m\n' "$*"; }
info() { echo "    $*"; }
err()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; }
bold() { printf '\033[1m%s\033[0m\n' "$*"; }

check_aws_cli() {
  if ! command -v aws &>/dev/null; then
    err "AWS CLI not installed."; exit 1
  fi
  if ! aws sts get-caller-identity &>/dev/null; then
    err "AWS credentials not configured."; exit 1
  fi
}

# ─── Pre-flight ───────────────────────────────────────────────────────────────
check_aws_cli

echo ""
echo "┌──────────────────────────────────────────────────────────────┐"
echo "│          AWS EC2 VM Terminator for Redis Cluster             │"
if [ "$DRY_RUN" = true ]; then
echo "│          Mode: DRY-RUN                                       │"
fi
echo "└──────────────────────────────────────────────────────────────┘"

# ─── Interactive: Choose Regions ──────────────────────────────────────────────
echo ""
bold "Which region(s) to clean up?"
echo ""
echo "  1) Both regions   (ap-south-1 + us-east-1)"
echo "  2) ap-south-1 only (Mumbai)"
echo "  3) us-east-1 only  (N. Virginia)"
echo ""
read -r -p "Choose [1/2/3]: " region_choice

SELECTED_REGIONS=()
case "${region_choice}" in
  1) SELECTED_REGIONS=("ap-south-1" "us-east-1") ;;
  2) SELECTED_REGIONS=("ap-south-1") ;;
  3) SELECTED_REGIONS=("us-east-1") ;;
  *) err "Invalid choice."; exit 1 ;;
esac

# ─── Discover instances ──────────────────────────────────────────────────────
log "Discovering tagged instances (Project=$TAG_PROJECT, Env=$TAG_ENV)..."

# Parallel arrays for region -> instance IDs
FOUND_REGIONS=()
FOUND_IDS=()
TOTAL=0

for region in "${SELECTED_REGIONS[@]}"; do
  log "[$region] Searching..."

  instance_data=$(aws ec2 describe-instances \
    --region "$region" \
    --filters "Name=tag:Project,Values=$TAG_PROJECT" \
              "Name=tag:Environment,Values=$TAG_ENV" \
              "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query "Reservations[].Instances[].[InstanceId, Tags[?Key=='Name'].Value | [0], PrivateIpAddress, InstanceState.Name]" \
    --output text 2>/dev/null || true)

  if [[ -z "$instance_data" || "$instance_data" == "None" ]]; then
    info "No instances found."
    continue
  fi

  while IFS=$'\t' read -r iid name pip state; do
    FOUND_REGIONS+=("$region")
    FOUND_IDS+=("$iid")
    TOTAL=$(( TOTAL + 1 ))
    printf "    %-22s  %-30s  %-16s  %s\n" "$iid" "$name" "$pip" "$state"
  done <<< "$instance_data"
done

if [[ $TOTAL -eq 0 ]]; then
  echo ""
  echo "No instances found. Nothing to do."
  exit 0
fi

# ─── Confirm ──────────────────────────────────────────────────────────────────
echo ""
bold "Will TERMINATE $TOTAL instance(s) across ${#SELECTED_REGIONS[@]} region(s)."
echo ""

if [ "$DRY_RUN" = false ] && [ "$SKIP_CONFIRM" = false ]; then
  read -r -p "Are you sure? [y/N]: " confirm
  if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
  fi
fi

# ─── Terminate ────────────────────────────────────────────────────────────────
log "Terminating instances..."

for region in "${SELECTED_REGIONS[@]}"; do
  region_ids=()
  for i in "${!FOUND_IDS[@]}"; do
    if [[ "${FOUND_REGIONS[$i]}" == "$region" ]]; then
      region_ids+=("${FOUND_IDS[$i]}")
    fi
  done

  if [[ ${#region_ids[@]} -eq 0 ]]; then
    continue
  fi

  info "[$region] Terminating ${#region_ids[@]} instances..."

  if [ "$DRY_RUN" = true ]; then
    for iid in "${region_ids[@]}"; do
      echo "    [DRY-RUN] aws ec2 terminate-instances --instance-ids $iid --region $region"
    done
  else
    aws ec2 terminate-instances \
      --region "$region" \
      --instance-ids "${region_ids[@]}" \
      --query "TerminatingInstances[].InstanceId" \
      --output text >/dev/null

    info "[$region] Waiting for termination..."
    aws ec2 wait instance-terminated \
      --region "$region" \
      --instance-ids "${region_ids[@]}"
    info "[$region] Done."
  fi
done

# ─── Summary ──────────────────────────────────────────────────────────────────
echo ""
if [ "$DRY_RUN" = true ]; then
  echo "  [DRY-RUN] Would have terminated $TOTAL instance(s)."
else
  echo "  Terminated $TOTAL instance(s)."
fi
echo ""
echo "Done."

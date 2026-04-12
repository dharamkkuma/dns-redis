#!/bin/bash
set -euo pipefail

# ─── Configuration ────────────────────────────────────────────────────────────
RE_VERSION="8.0.16-33"
RE_TAR="redislabs-${RE_VERSION}-rhel9-x86_64.tar"
RE_URL="https://s3.amazonaws.com/redis-enterprise-software-downloads/8.0.16/${RE_TAR}"

TAG_PROJECT=""
TAG_ENV="uat"
DRY_RUN=false
SSH_USER="ec2-user"
SSH_OPTS="-o StrictHostKeyChecking=no -o ConnectTimeout=15 -o ServerAliveInterval=10"

# Region-specific key pairs
KEY_US_EAST_1="dharmendra"
KEY_AP_SOUTH_1="dharmendra-ec2-ap-south1"

# ─── Parse flags ──────────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true;     shift ;;
    --tag)     TAG_PROJECT="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: $0 --tag PROJECT_TAG [--dry-run]"
      echo ""
      echo "  Installs Redis Enterprise on all VMs matching the given Project tag."
      echo "  Discovers VMs from AWS by tag, SSHs into each, and runs the install."
      echo ""
      echo "  --tag TAG    Project tag from create-vms.sh (e.g. mythos-a1b2c3)"
      echo "  --dry-run    Show what would be executed without connecting"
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
ok()   { printf '    \033[1;32m✓\033[0m %s\n' "$*"; }
fail() { printf '    \033[1;31m✗\033[0m %s\n' "$*"; }

get_key_for_region() {
  case "$1" in
    us-east-1)  echo "$KEY_US_EAST_1" ;;
    ap-south-1) echo "$KEY_AP_SOUTH_1" ;;
    *)          echo "" ;;
  esac
}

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
echo "│     Redis Enterprise Installer (${RE_VERSION})              │"
echo "│     Tag: $TAG_PROJECT                                       │"
if [ "$DRY_RUN" = true ]; then
echo "│     Mode: DRY-RUN                                           │"
fi
echo "└──────────────────────────────────────────────────────────────┘"

# ─── Discover VMs ─────────────────────────────────────────────────────────────
log "Discovering VMs with Project=$TAG_PROJECT..."

REGIONS=("ap-south-1" "us-east-1")
VM_REGIONS=()
VM_NAMES=()
VM_IPS=()
VM_INSTANCE_IDS=()

for region in "${REGIONS[@]}"; do
  instance_data=$(aws ec2 describe-instances \
    --region "$region" \
    --filters "Name=tag:Project,Values=$TAG_PROJECT" \
              "Name=tag:Environment,Values=$TAG_ENV" \
              "Name=instance-state-name,Values=running" \
    --query "Reservations[].Instances[].[InstanceId, Tags[?Key=='Name'].Value | [0], PublicIpAddress]" \
    --output text 2>/dev/null || true)

  if [[ -z "$instance_data" || "$instance_data" == "None" ]]; then
    continue
  fi

  while IFS=$'\t' read -r iid name pip; do
    VM_REGIONS+=("$region")
    VM_NAMES+=("$name")
    VM_IPS+=("$pip")
    VM_INSTANCE_IDS+=("$iid")
    info "Found: $name ($pip) in $region"
  done <<< "$instance_data"
done

if [[ ${#VM_IPS[@]} -eq 0 ]]; then
  err "No running VMs found with tag Project=$TAG_PROJECT"
  exit 1
fi

echo ""
bold "Will install Redis Enterprise ${RE_VERSION} on ${#VM_IPS[@]} VM(s):"
echo ""
for i in "${!VM_IPS[@]}"; do
  printf "    %-28s  %-16s  %s\n" "${VM_NAMES[$i]}" "${VM_IPS[$i]}" "${VM_REGIONS[$i]}"
done

if [ "$DRY_RUN" = false ]; then
  echo ""
  read -r -p "Proceed? [y/N]: " confirm
  if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
  fi
fi

# ─── Remote install commands ─────────────────────────────────────────────────
REMOTE_SCRIPT=$(cat <<'REMOTE'
set -euo pipefail
echo ">>> Downloading Redis Enterprise..."
curl -fSL -O __RE_URL__
echo ">>> Extracting..."
tar -xvf __RE_TAR__
echo ">>> Installing (this may take a few minutes)..."
sudo ./install.sh -y
echo ">>> INSTALL_COMPLETE"
REMOTE
)

REMOTE_SCRIPT="${REMOTE_SCRIPT//__RE_URL__/$RE_URL}"
REMOTE_SCRIPT="${REMOTE_SCRIPT//__RE_TAR__/$RE_TAR}"

# ─── Run install on each VM ──────────────────────────────────────────────────
log "Starting installation on ${#VM_IPS[@]} VM(s)..."

SUCCESS_IPS=()
FAILED=()

for i in "${!VM_IPS[@]}"; do
  region="${VM_REGIONS[$i]}"
  name="${VM_NAMES[$i]}"
  ip="${VM_IPS[$i]}"
  key_name=$(get_key_for_region "$region")
  pem_file="$HOME/Downloads/${key_name}.pem"

  log "[$name] $ip ($region)"

  if [ "$DRY_RUN" = true ]; then
    echo "    [DRY-RUN] ssh -i $pem_file $SSH_USER@$ip"
    echo "    [DRY-RUN]   curl -O $RE_URL"
    echo "    [DRY-RUN]   tar -xvf $RE_TAR"
    echo "    [DRY-RUN]   sudo ./install.sh -y"
    continue
  fi

  if [[ ! -f "$pem_file" ]]; then
    fail "$pem_file not found in current directory. Skipping $name."
    FAILED+=("$name ($ip) — key file missing")
    continue
  fi

  info "Connecting and running install..."

  if ssh $SSH_OPTS -i "$pem_file" "${SSH_USER}@${ip}" "$REMOTE_SCRIPT" 2>&1 | \
     while IFS= read -r line; do
       echo "    [$name] $line"
       if [[ "$line" == *"INSTALL_COMPLETE"* ]]; then
         exit 0
       fi
     done; then
    ok "Redis Enterprise installed on $ip"
    SUCCESS_IPS+=("$ip")
  else
    fail "Installation failed on $name ($ip)"
    FAILED+=("$name ($ip)")
  fi
done

# ─── Summary ──────────────────────────────────────────────────────────────────
echo ""
echo "┌──────────────────────────────────────────────────────────────┐"
echo "│  INSTALLATION SUMMARY                                        │"
echo "└──────────────────────────────────────────────────────────────┘"
echo ""

if [ "$DRY_RUN" = true ]; then
  echo "  [DRY-RUN] No installations were performed."
else
  if [[ ${#SUCCESS_IPS[@]} -gt 0 ]]; then
    bold "  Successful (${#SUCCESS_IPS[@]}/${#VM_IPS[@]}):"
    echo ""
    for ip in "${SUCCESS_IPS[@]}"; do
      echo "    https://${ip}:8443"
    done
  fi

  if [[ ${#FAILED[@]} -gt 0 ]]; then
    echo ""
    bold "  Failed (${#FAILED[@]}/${#VM_IPS[@]}):"
    echo ""
    for f in "${FAILED[@]}"; do
      echo "    $f"
    done
  fi
fi

echo ""
echo "Done."

#!/bin/bash
set -euo pipefail

# ─── Defaults ─────────────────────────────────────────────────────────────────
INSTANCE_TYPE="c5a.xlarge"
VOLUME_SIZE=30
AMI_FILTER="RHEL-9*_HVM-*-x86_64-*"
AMI_OWNER="309956199498"
RUN_ID=$(head -c 100 /dev/urandom | LC_ALL=C tr -dc 'a-z0-9' | head -c 6)
TAG_PROJECT="mythos-${RUN_ID}"
TAG_ENV="uat"
DRY_RUN=false

# Region-specific key pairs
KEY_US_EAST_1="dharmendra"
KEY_AP_SOUTH_1="dharmendra-ec2-ap-south1"

# ─── Parse flags ──────────────────────────────────────────────────────────────
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=true
fi

# ─── Helpers ──────────────────────────────────────────────────────────────────
log()  { printf '\n\033[1;34m==>\033[0m \033[1m%s\033[0m\n' "$*"; }
info() { echo "    $*"; }
err()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; }
bold() { printf '\033[1m%s\033[0m\n' "$*"; }

get_key_for_region() {
  case "$1" in
    us-east-1)  echo "$KEY_US_EAST_1" ;;
    ap-south-1) echo "$KEY_AP_SOUTH_1" ;;
    *)          echo "" ;;
  esac
}

get_default_vpc() {
  aws ec2 describe-vpcs \
    --region "$1" \
    --filters "Name=isDefault,Values=true" \
    --query "Vpcs[0].VpcId" \
    --output text 2>/dev/null
}

get_default_sg() {
  aws ec2 describe-security-groups \
    --region "$1" \
    --filters "Name=group-name,Values=default" \
              "Name=vpc-id,Values=$2" \
    --query "SecurityGroups[0].GroupId" \
    --output text 2>/dev/null
}

get_subnets() {
  local region="$1" vpc_id="$2" count="$3"
  aws ec2 describe-subnets \
    --region "$region" \
    --filters "Name=vpc-id,Values=$vpc_id" \
    --query "Subnets | sort_by(@, &AvailabilityZone) | [:${count}].SubnetId" \
    --output text 2>/dev/null
}

get_latest_rhel9_ami() {
  aws ec2 describe-images \
    --region "$1" \
    --owners "$AMI_OWNER" \
    --filters "Name=name,Values=$AMI_FILTER" \
              "Name=state,Values=available" \
              "Name=architecture,Values=x86_64" \
    --query "Images | sort_by(@, &CreationDate) | [-1].[ImageId, Name]" \
    --output text 2>/dev/null
}

check_aws_cli() {
  if ! command -v aws &>/dev/null; then
    err "AWS CLI is not installed. Install from https://aws.amazon.com/cli/"
    exit 1
  fi
  if ! aws sts get-caller-identity &>/dev/null; then
    err "AWS credentials not configured. Run 'aws configure' first."
    exit 1
  fi
}

# ─── Pre-flight ───────────────────────────────────────────────────────────────
check_aws_cli
CALLER_ID=$(aws sts get-caller-identity --query "Account" --output text)

echo ""
echo "┌──────────────────────────────────────────────────────────────┐"
echo "│          AWS EC2 VM Creator for Redis Cluster                │"
echo "│          Account: $CALLER_ID                             │"
echo "│          Instance: $INSTANCE_TYPE (4 vCPU, 8 GiB)            │"
echo "│          OS: RHEL 9 (x86_64)                                 │"
echo "│          Tag: $TAG_PROJECT                                │"
if [ "$DRY_RUN" = true ]; then
echo "│          Mode: DRY-RUN                                       │"
fi
echo "└──────────────────────────────────────────────────────────────┘"

# ─── Interactive: Choose Regions ──────────────────────────────────────────────
echo ""
bold "Where do you want to create VMs?"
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
  *) err "Invalid choice. Exiting."; exit 1 ;;
esac

# ─── Interactive: Choose VM count per region ──────────────────────────────────
# Store counts in parallel arrays (bash 3.2 compatible)
VM_COUNT_LIST=()

if [[ ${#SELECTED_REGIONS[@]} -eq 2 ]]; then
  echo ""
  bold "How many VMs per region?"
  echo ""
  echo "  1) Same count in both regions"
  echo "  2) Different count per region"
  echo ""
  read -r -p "Choose [1/2]: " count_mode

  if [[ "$count_mode" == "1" ]]; then
    read -r -p "Number of VMs in each region [3]: " vm_count
    vm_count="${vm_count:-3}"
    VM_COUNT_LIST=("$vm_count" "$vm_count")
  elif [[ "$count_mode" == "2" ]]; then
    for idx in 0 1; do
      read -r -p "  VMs in ${SELECTED_REGIONS[$idx]} [3]: " vm_count
      vm_count="${vm_count:-3}"
      VM_COUNT_LIST+=("$vm_count")
    done
  else
    err "Invalid choice. Exiting."; exit 1
  fi
else
  echo ""
  read -r -p "How many VMs in ${SELECTED_REGIONS[0]}? [3]: " vm_count
  vm_count="${vm_count:-3}"
  VM_COUNT_LIST=("$vm_count")
fi

# ─── Compute total ────────────────────────────────────────────────────────────
TOTAL_VMS=0
for c in "${VM_COUNT_LIST[@]}"; do
  TOTAL_VMS=$(( TOTAL_VMS + c ))
done

# ─── Show plan ────────────────────────────────────────────────────────────────
echo ""
echo "┌──────────────────────────────────────────────────────────────┐"
echo "│  Plan                                                        │"
echo "├──────────────────────────────────────────────────────────────┤"
for idx in "${!SELECTED_REGIONS[@]}"; do
  r="${SELECTED_REGIONS[$idx]}"
  c="${VM_COUNT_LIST[$idx]}"
  k=$(get_key_for_region "$r")
  printf "│  %-13s  %s VMs  (key: %s)\n" "$r" "$c" "$k"
done
echo "├──────────────────────────────────────────────────────────────┤"
printf "│  Total: %s VMs  (%s, %sGB gp3)\n" "$TOTAL_VMS" "$INSTANCE_TYPE" "$VOLUME_SIZE"
echo "└──────────────────────────────────────────────────────────────┘"
echo ""

if [ "$DRY_RUN" = false ]; then
  read -r -p "Proceed? [y/N]: " confirm
  if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
  fi
fi

# ─── Phase 1: Discover Parameters ────────────────────────────────────────────
log "Phase 1: Discovering parameters..."

# Store discovered params in parallel arrays (same index as SELECTED_REGIONS)
DISC_VPC=()
DISC_SG=()
DISC_SUBNETS=()
DISC_AMI_ID=()
DISC_AMI_NAME=()

for idx in "${!SELECTED_REGIONS[@]}"; do
  region="${SELECTED_REGIONS[$idx]}"
  count="${VM_COUNT_LIST[$idx]}"
  key_name=$(get_key_for_region "$region")

  log "[$region] Retrieving parameters..."

  vpc_id=$(get_default_vpc "$region")
  if [[ "$vpc_id" == "None" || -z "$vpc_id" ]]; then
    err "No default VPC in $region. Create: aws ec2 create-default-vpc --region $region"
    exit 1
  fi
  DISC_VPC+=("$vpc_id")
  info "VPC:      $vpc_id (default)"

  sg_id=$(get_default_sg "$region" "$vpc_id")
  if [[ "$sg_id" == "None" || -z "$sg_id" ]]; then
    err "No default security group in $region"
    exit 1
  fi
  DISC_SG+=("$sg_id")
  info "SG:       $sg_id (default)"

  subnets=$(get_subnets "$region" "$vpc_id" "$count")
  subnet_arr=($subnets)
  if [[ ${#subnet_arr[@]} -eq 0 ]]; then
    err "No subnets in VPC $vpc_id ($region)"
    exit 1
  fi
  DISC_SUBNETS+=("$subnets")
  info "Subnets:  ${subnet_arr[*]}"

  ami_result=$(get_latest_rhel9_ami "$region")
  ami_id=$(echo "$ami_result" | awk '{print $1}')
  ami_name=$(echo "$ami_result" | cut -f2-)
  if [[ "$ami_id" == "None" || -z "$ami_id" ]]; then
    err "Could not find RHEL 9 AMI in $region"
    exit 1
  fi
  DISC_AMI_ID+=("$ami_id")
  DISC_AMI_NAME+=("$ami_name")
  info "AMI:      $ami_id ($ami_name)"

  key_exists=$(aws ec2 describe-key-pairs \
    --region "$region" \
    --key-names "$key_name" \
    --query "KeyPairs[0].KeyName" \
    --output text 2>/dev/null || echo "None")
  if [[ "$key_exists" == "None" || -z "$key_exists" ]]; then
    err "Key pair '$key_name' not found in $region"
    exit 1
  fi
  info "Key Pair: $key_name"
done

# ─── Phase 2: Launch Instances ────────────────────────────────────────────────
log "Phase 2: Launching instances..."

# Track created instances: parallel arrays
INST_REGIONS=()
INST_NAMES=()
INST_IDS=()

for idx in "${!SELECTED_REGIONS[@]}"; do
  region="${SELECTED_REGIONS[$idx]}"
  count="${VM_COUNT_LIST[$idx]}"
  ami_id="${DISC_AMI_ID[$idx]}"
  sg_id="${DISC_SG[$idx]}"
  key_name=$(get_key_for_region "$region")
  subnet_arr=(${DISC_SUBNETS[$idx]})

  log "[$region] Launching $count × $INSTANCE_TYPE..."

  for i in $(seq 1 "$count"); do
    node_name="mythos-re-${region}-${i}"
    subnet_idx=$(( (i - 1) % ${#subnet_arr[@]} ))
    subnet="${subnet_arr[$subnet_idx]}"

    info "Creating $node_name in $subnet..."

    if [ "$DRY_RUN" = true ]; then
      echo "    [DRY-RUN] aws ec2 run-instances \\"
      echo "      --region $region --image-id $ami_id \\"
      echo "      --instance-type $INSTANCE_TYPE --key-name $key_name \\"
      echo "      --security-group-ids $sg_id --subnet-id $subnet \\"
      echo "      --block-device-mappings VolumeSize=${VOLUME_SIZE},gp3 \\"
      echo "      --tag Name=$node_name,Project=$TAG_PROJECT"
    else
      instance_id=$(aws ec2 run-instances \
        --region "$region" \
        --image-id "$ami_id" \
        --instance-type "$INSTANCE_TYPE" \
        --key-name "$key_name" \
        --security-group-ids "$sg_id" \
        --subnet-id "$subnet" \
        --count 1 \
        --block-device-mappings "[{\"DeviceName\":\"/dev/sda1\",\"Ebs\":{\"VolumeSize\":$VOLUME_SIZE,\"VolumeType\":\"gp3\",\"DeleteOnTermination\":true}}]" \
        --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$node_name},{Key=Project,Value=$TAG_PROJECT},{Key=Environment,Value=$TAG_ENV},{Key=Region,Value=$region}]" \
        --query "Instances[0].InstanceId" \
        --output text)

      INST_REGIONS+=("$region")
      INST_NAMES+=("$node_name")
      INST_IDS+=("$instance_id")
      info "Launched: $instance_id"
    fi
  done
done

# ─── Phase 3: Wait for Running ───────────────────────────────────────────────
if [ "$DRY_RUN" = false ] && [ ${#INST_IDS[@]} -gt 0 ]; then
  log "Phase 3: Waiting for instances to start..."

  for region in "${SELECTED_REGIONS[@]}"; do
    region_ids=()
    for i in "${!INST_REGIONS[@]}"; do
      if [[ "${INST_REGIONS[$i]}" == "$region" ]]; then
        region_ids+=("${INST_IDS[$i]}")
      fi
    done

    if [[ ${#region_ids[@]} -gt 0 ]]; then
      info "[$region] Waiting for ${#region_ids[@]} instances..."
      aws ec2 wait instance-running \
        --region "$region" \
        --instance-ids "${region_ids[@]}"
      info "[$region] All running."
    fi
  done
fi

# ─── Summary ──────────────────────────────────────────────────────────────────
echo ""
echo "┌──────────────────────────────────────────────────────────────────────────────────────────┐"
echo "│  SUMMARY                                                                                 │"
echo "└──────────────────────────────────────────────────────────────────────────────────────────┘"
echo ""

if [ "$DRY_RUN" = true ]; then
  echo "  [DRY-RUN] No instances were created."
  echo ""
  echo "  Would have created:"
  for idx in "${!SELECTED_REGIONS[@]}"; do
    echo "    ${SELECTED_REGIONS[$idx]}: ${VM_COUNT_LIST[$idx]} × $INSTANCE_TYPE  (RHEL 9: ${DISC_AMI_ID[$idx]})"
  done
else
  OUTPUT_FILE="vm-inventory-$(date +%Y%m%d-%H%M%S).txt"

  {
    printf "%-14s %-28s %-22s %-16s %-16s %s\n" \
      "REGION" "NAME" "INSTANCE-ID" "PRIVATE-IP" "PUBLIC-IP" "KEY"
    printf "%-14s %-28s %-22s %-16s %-16s %s\n" \
      "──────────" "────────────────────────" "────────────────────" "──────────────" "──────────────" "──────────────"

    for i in "${!INST_IDS[@]}"; do
      region="${INST_REGIONS[$i]}"
      node_name="${INST_NAMES[$i]}"
      instance_id="${INST_IDS[$i]}"
      key_name=$(get_key_for_region "$region")

      private_ip=$(aws ec2 describe-instances \
        --region "$region" \
        --instance-ids "$instance_id" \
        --query "Reservations[0].Instances[0].PrivateIpAddress" \
        --output text)
      public_ip=$(aws ec2 describe-instances \
        --region "$region" \
        --instance-ids "$instance_id" \
        --query "Reservations[0].Instances[0].PublicIpAddress" \
        --output text)
      [ "$private_ip" = "None" ] || [ -z "$private_ip" ] && private_ip="N/A"
      [ "$public_ip" = "None" ] || [ -z "$public_ip" ] && public_ip="N/A"

      printf "%-14s %-28s %-22s %-16s %-16s %s\n" \
        "$region" "$node_name" "$instance_id" "$private_ip" "$public_ip" "${key_name}.pem"
    done
  } | tee "$OUTPUT_FILE"

  echo ""
  info "Inventory saved to: $OUTPUT_FILE"

  echo ""
  bold "SSH commands:"
  echo ""
  for i in "${!INST_IDS[@]}"; do
    region="${INST_REGIONS[$i]}"
    node_name="${INST_NAMES[$i]}"
    instance_id="${INST_IDS[$i]}"
    key_name=$(get_key_for_region "$region")
    public_ip=$(aws ec2 describe-instances \
      --region "$region" \
      --instance-ids "$instance_id" \
      --query "Reservations[0].Instances[0].PublicIpAddress" \
      --output text)
    [ "$public_ip" = "None" ] || [ -z "$public_ip" ] && public_ip="N/A"
    echo "  ssh -i ${key_name}.pem ec2-user@${public_ip}   # $node_name"
  done

  echo ""
  bold "DNS integration:"
  echo ""
  for region in "${SELECTED_REGIONS[@]}"; do
    dns_args=""
    node_num=1
    for i in "${!INST_IDS[@]}"; do
      if [[ "${INST_REGIONS[$i]}" == "$region" ]]; then
        ip=$(aws ec2 describe-instances \
          --region "$region" \
          --instance-ids "${INST_IDS[$i]}" \
          --query "Reservations[0].Instances[0].PublicIpAddress" \
          --output text)
        dns_args+=" node${node_num}=$ip"
        node_num=$(( node_num + 1 ))
      fi
    done
    echo "  # $region"
    echo "  ./create-dns.sh$dns_args"
  done
fi

echo ""
echo "Done."

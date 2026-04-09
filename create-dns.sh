#!/bin/bash
set -euo pipefail

ZONE="ps-redis"
SUB_DOMAIN="redisuat"

DOMAIN="${SUB_DOMAIN}.${ZONE}.com."
TTL=300
DRY_RUN=false

if [ "${1:-}" = "--dry-run" ]; then
  DRY_RUN=true
  shift
fi

if [ "$#" -eq 0 ]; then
  echo "Usage: $0 [--dry-run] node1=IP node2=IP ..."
  echo ""
  echo "Options:"
  echo "  --dry-run   Show what would be executed without making changes"
  echo ""
  echo "Example:"
  echo "  $0 node1=10.0.0.1 node2=10.0.0.2 node3=10.0.0.3"
  echo ""
  echo "This creates:"
  echo "  NS record:  ${SUB_DOMAIN}.${ZONE}.com. -> node{1,2,3}.${SUB_DOMAIN}.${ZONE}.com."
  echo "  A records:  node{1,2,3}.${SUB_DOMAIN}.${ZONE}.com. -> IPs"
  exit 1
fi

run_cmd() {
  if [ "$DRY_RUN" = true ]; then
    echo "  [DRY-RUN] $*"
  else
    "$@"
  fi
}

# Collect node FQDNs for the NS record and validate input
NS_RECORDS=()
for entry in "$@"; do
  name="${entry%%=*}"
  NS_RECORDS+=("${name}.${DOMAIN}")
done

echo "Starting DNS transaction..."
run_cmd gcloud dns record-sets transaction start --zone="$ZONE"

if [ "$DRY_RUN" = false ]; then
  trap 'rm -f transaction.yaml' ERR
fi

# Create NS record: redisuat.ps-redis.com. -> node1/node2/node3.redisuat.ps-redis.com.
echo "  Adding NS record for $DOMAIN"
for ns in "${NS_RECORDS[@]}"; do
  echo "    NS -> $ns"
done

run_cmd gcloud dns record-sets transaction add "${NS_RECORDS[@]}" \
  --name="$DOMAIN" \
  --ttl="$TTL" \
  --type=NS \
  --zone="$ZONE"

# Create A records for each node
for entry in "$@"; do
  name="${entry%%=*}"
  ip="${entry#*=}"
  fqdn="${name}.${DOMAIN}"

  echo "  Adding A record: $fqdn -> $ip"

  run_cmd gcloud dns record-sets transaction add "$ip" \
    --name="$fqdn" \
    --ttl="$TTL" \
    --type=A \
    --zone="$ZONE"
done

echo "Executing transaction..."
run_cmd gcloud dns record-sets transaction execute --zone="$ZONE"

echo ""
echo "DNS records created successfully."
echo ""
echo "Created:"
echo "  NS  $DOMAIN -> ${NS_RECORDS[*]}"
for entry in "$@"; do
  name="${entry%%=*}"
  ip="${entry#*=}"
  echo "  A   ${name}.${DOMAIN} -> $ip"
done

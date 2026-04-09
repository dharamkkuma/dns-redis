# dns-redis

Transaction-safe `gcloud` scripts to manage DNS records (NS + A) for Redis Enterprise cluster nodes in Google Cloud DNS.

## Quick Start

```bash
chmod +x create-dns.sh delete-dns.sh

# Preview what will be created
./create-dns.sh --dry-run node1=10.0.0.1 node2=10.0.0.2 node3=10.0.0.3

# Create NS + A records
./create-dns.sh node1=10.0.0.1 node2=10.0.0.2 node3=10.0.0.3

# Delete NS + A records (same name=IP pairs)
./delete-dns.sh node1=10.0.0.1 node2=10.0.0.2 node3=10.0.0.3
```

## Configuration

Edit `ZONE` and `SUB_DOMAIN` at the top of each script:

```bash
ZONE="ps-redis"
SUB_DOMAIN="redisuat"
```

This produces records under `redisuat.ps-redis.com.`

## Documentation

See [redis-enterprise-dns.md](redis-enterprise-dns.md) for detailed usage, troubleshooting, and integration examples.

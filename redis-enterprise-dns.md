# Redis Enterprise DNS Configuration

Manage Google Cloud DNS NS and A records for Redis Enterprise cluster nodes using transaction-safe `gcloud` scripts.

---

## Prerequisites

| Requirement | Details |
|---|---|
| **gcloud CLI** | Authenticated and configured (`gcloud auth login`) |
| **DNS Zone** | Must exist in your GCP project (e.g. `ps-redis`) |
| **IAM Role** | `dns.admin` or `roles/dns.resourceRecordSets.create` on the zone |

Verify your zone exists before proceeding:

```bash
gcloud dns managed-zones describe ps-redis
```

---

## What the Scripts Create / Delete

Given `ZONE=ps-redis`, `SUB_DOMAIN=redisuat`, and three nodes:

| Type | Name | TTL | Data |
|---|---|---|---|
| NS | `redisuat.ps-redis.com.` | 300 | `node1.redisuat.ps-redis.com.` `node2.redisuat.ps-redis.com.` `node3.redisuat.ps-redis.com.` |
| A | `node1.redisuat.ps-redis.com.` | 300 | `65.1.106.198` |
| A | `node2.redisuat.ps-redis.com.` | 300 | `13.201.98.209` |
| A | `node3.redisuat.ps-redis.com.` | 300 | `15.206.88.172` |

---

## Usage

### 1. Make scripts executable

```bash
chmod +x create-dns.sh delete-dns.sh
```

### 2. Create records

```bash
./create-dns.sh \
  node1=65.1.106.198 \
  node2=13.201.98.209 \
  node3=15.206.88.172
```

Use `--dry-run` to preview without making changes:

```bash
./create-dns.sh --dry-run \
  node1=65.1.106.198 \
  node2=13.201.98.209 \
  node3=15.206.88.172
```

### 3. Verify records

```bash
gcloud dns record-sets list --zone=ps-redis
```

Or resolve directly:

```bash
dig +short node1.redisuat.ps-redis.com
dig NS redisuat.ps-redis.com
```

### 4. Delete records

Pass the **same name=IP pairs** used during creation:

```bash
./delete-dns.sh \
  node1=65.1.106.198 \
  node2=13.201.98.209 \
  node3=15.206.88.172
```

> **Important:** The `remove` transaction requires the exact IP and TTL that were originally added. A mismatch will cause the transaction to fail (safely — no partial changes).

---

## How It Works

```
     create-dns.sh node1=65.1.x node2=13.2.x node3=15.2.x
                         |
               transaction start
                         |
          +--------------+--------------+
          |              |              |
       add NS         add A          add A         add A
  redisuat.ps-redis   node1           node2         node3
  -> node1,node2,     -> 65.1.x      -> 13.2.x     -> 15.2.x
     node3
          |              |              |              |
          +--------------+--------------+--------------+
                         |
                  transaction execute  <-- atomic commit
                         |
                    All-or-nothing
```

- **Transaction mode** ensures atomicity — either all records are created/deleted or none are.
- On error the `trap` removes the leftover `transaction.yaml` so you can retry cleanly.

---

## Customisation

Override defaults at the top of each script:

| Variable | Default | Purpose |
|---|---|---|
| `ZONE` | `ps-redis` | GCP Cloud DNS zone name |
| `SUB_DOMAIN` | `redisuat` | Subdomain prefix |
| `TTL` | `300` | Record TTL in seconds |

The domain is derived automatically: `${SUB_DOMAIN}.${ZONE}.com.`

### Example — different environment

For a production cluster under `redisprod.ps-redis.com`:

```bash
# In the script, change:
ZONE="ps-redis"
SUB_DOMAIN="redisprod"

# Then run:
./create-dns.sh node1=10.0.1.10 node2=10.0.1.11 node3=10.0.1.12
```

---

## Troubleshooting

| Problem | Cause | Fix |
|---|---|---|
| `transaction.yaml already exists` | Previous transaction was not executed or aborted | `rm transaction.yaml` then retry |
| `NOT_FOUND` on delete | IP does not match the existing record | Run `gcloud dns record-sets list --zone=ps-redis` to get the correct IP |
| `accessDenied` | Missing IAM permissions | Grant `roles/dns.admin` to your service account |
| Records created but not resolving | DNS propagation delay or wrong NS delegation | Wait up to TTL seconds; verify NS records with `dig NS redisuat.ps-redis.com` |

---

## Integration Notes

These scripts are designed to be called from higher-level automation:

```bash
# Terraform null_resource / local-exec example
resource "null_resource" "dns" {
  provisioner "local-exec" {
    command = "./create-dns.sh node1=${aws_instance.redis[0].private_ip} node2=${aws_instance.redis[1].private_ip} node3=${aws_instance.redis[2].private_ip}"
  }
}
```

---

## Related

- [Google Cloud DNS documentation](https://cloud.google.com/dns/docs)
- [Redis Enterprise cluster DNS requirements](https://docs.redis.com/latest/rs/networking/cluster-dns/)
- [gcloud dns record-sets transaction reference](https://cloud.google.com/sdk/gcloud/reference/dns/record-sets/transaction)

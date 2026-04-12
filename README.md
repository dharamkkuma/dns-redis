# dns-redis

Scripts to manage DNS records and AWS EC2 infrastructure for Redis Enterprise cluster nodes.

## Quick Start — DNS (Google Cloud DNS)

```bash
chmod +x create-dns.sh delete-dns.sh

# Preview what will be created
./create-dns.sh --dry-run node1=10.0.0.1 node2=10.0.0.2 node3=10.0.0.3

# Create NS + A records
./create-dns.sh node1=10.0.0.1 node2=10.0.0.2 node3=10.0.0.3

# Delete NS + A records (same name=IP pairs)
./delete-dns.sh node1=10.0.0.1 node2=10.0.0.2 node3=10.0.0.3
```

## Quick Start — AWS EC2 VMs

```bash
chmod +x create-vms.sh delete-vms.sh

# Dry run — preview what will happen
./create-vms.sh --dry-run

# Interactive — prompts for region(s) and VM count
./create-vms.sh

# Teardown — pass the Project tag shown during create
./delete-vms.sh --tag mythos-eqsgxq

# Or it will prompt you for the tag
./delete-vms.sh

# Dry run first
./delete-vms.sh --tag mythos-eqsgxq --dry-run
```

### How to delete VMs

Each `create-vms.sh` run generates a unique **Project tag** (e.g. `mythos-eqsgxq`) shown in the header:

```
│          Tag: mythos-eqsgxq                                │
```

You can also find it in the AWS Console under the **Project** tag on any instance. Pass that tag to the delete script:

```bash
./delete-vms.sh --tag mythos-eqsgxq
```

If you omit `--tag`, the script will prompt you to enter it.

### What `create-vms.sh` does

1. **Asks interactively**: which region(s) and how many VMs per region
2. **Auto-discovers** per region: default VPC, default SG, subnets, latest RHEL 9 AMI
3. **Uses preconfigured key pairs**: `dharmendra.pem` (us-east-1), `dharmendra-ec2-ap-south1.pem` (ap-south-1)
4. **Launches** `c5a.xlarge` (4 vCPU, 8 GiB) instances distributed across AZs
5. **Waits** for all instances to reach `running` state
6. **Outputs** inventory table with IPs, SSH commands, and `create-dns.sh` integration

### Supported Scenarios

| Scenario | What to choose |
|----------|---------------|
| 3 VMs in both regions (6 total) | Region: `1`, Count mode: `1`, VMs: `3` |
| 1 VM in us-east-1 only | Region: `3`, VMs: `1` |
| 2 in Mumbai + 5 in Virginia | Region: `1`, Count mode: `2`, then enter per-region |
| Single VM in ap-south-1 | Region: `2`, VMs: `1` |

### Flags

| Flag | Description |
|------|-------------|
| `--dry-run` | Preview without making changes |

## Install Redis Enterprise on VMs

After creating VMs, install Redis Enterprise on all of them in one shot:

```bash
chmod +x install-redis.sh

# Dry run — see what will happen
./install-redis.sh --tag mythos-eqsgxq --dry-run

# Install on all VMs matching the tag
./install-redis.sh --tag mythos-eqsgxq
```

The script will:
1. Discover all running VMs by their Project tag
2. SSH into each VM using the region-specific `.pem` key
3. Download Redis Enterprise 8.0.16, extract, and run `install.sh -y`
4. Print `https://<public-ip>:8443` for each successful install

**Note:** Make sure `dharmendra.pem` and `dharmendra-ec2-ap-south1.pem` are in the current directory.

## DNS Configuration

Edit `ZONE` and `SUB_DOMAIN` at the top of each DNS script:

```bash
ZONE="ps-redis"
SUB_DOMAIN="redisuat"
```

This produces records under `redisuat.ps-redis.com.`

## Documentation

See [redis-enterprise-dns.md](redis-enterprise-dns.md) for detailed usage, troubleshooting, and integration examples.

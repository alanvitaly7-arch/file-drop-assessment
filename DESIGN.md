# File Drop SaaS platform

Give each customer their own File Drop instance, database, and file storage.
Share AWS infrastructure where contracts allow it. For a two-engineer team,
the first priority is automating the 15 deployments we already run so we can
support 300 customers in 18 months.

## 1. Assumptions and open questions

**What are we assuming, and what would change if those assumptions were wrong?**

| Assumption | If it changes |
| --- | --- |
| Standard customers can share a regional cluster and RDS instance while keeping separate databases and file storage. | Use dedicated infrastructure when a contract requires it. |
| Each bank has an approved in-country AWS region with the required services. | Agree on an in-country hosting option before onboarding. Confirm that residency covers backups, logs, and keys as well as file data and metadata. |
| Most customers can tolerate a short update interruption and a restore after a zone failure. The 2 TB figure is total storage per large tenant. | Agree on acceptable downtime, data loss, file sizes, and traffic before choosing capacity or promising availability. |
| We can support the current monthly release and the two previous versions. | Test compatibility across those versions and agree on a deadline for urgent security fixes. |

## 2. Proposed design

**How can two engineers run 300 isolated customer instances across the EU and US, meet both banks’ requirements, and support customers up to two releases behind?**

Start with one shared EKS cluster in the EU and one in the US as demand
requires. Reuse the existing cluster if it meets the placement requirements.
Use one deployment template across regions and accounts.

```mermaid
flowchart LR
    Client["Customers A and B"] --> Edge["Regional HTTPS ingress"]
    subgraph EKS["Shared regional EKS cluster"]
        subgraph A["Namespace tenant-a"]
            AppA["File Drop"] --> DiskA["Customer A PVC"]
        end
        subgraph B["Namespace tenant-b"]
            AppB["File Drop"] --> DiskB["Customer B PVC"]
        end
    end
    Edge -->|"A hostname and identity"| AppA
    Edge -->|"B hostname and identity"| AppB
    AppA --> DBA["Customer A database and login"]
    AppB --> DBB["Customer B database and login"]
    Git["GitHub releases and tenant inventory"] -.-> EKS
    Git -.-> Bank["Bank-owned AWS account"]
```

### Tenant isolation and bank ownership

Each namespace has its own Service, Deployment, service account, Secret,
and persistent volume claim. Match the customer identity to its hostname
at the ingress. Block network traffic by default and allow only the app's
required paths. Apply resource limits. On shared RDS, give each customer a
separate database and role and revoke cross-database access. Test that one
tenant cannot reach another's Service, Secrets, or database.

Host one bank in a provider-operated deployment in its approved country.
Use a dedicated VPC, EKS cluster, and database in the other bank's AWS
account. Keep customer data, backups, logs, and keys in approved locations.

| Owner | Responsibility |
| --- | --- |
| AWS | Runs the underlying cloud and the managed EKS and RDS services. |
| Platform team | Configures isolation, builds and tests releases, operates standard deployments, and rehearses backups and restores. |
| Customer | Manages its users and agrees on release windows, retention, downtime, and recovery targets. |
| Bank that owns its AWS account | Controls account access, keys, change approvals, and restore access. Runs the deployment from its own runner or delegates a scoped role it can revoke. We supply the image digest, template, smoke tests, and rollback instructions. Agree who leads incidents before launch. |

### Storage and failure recovery

Use one EBS volume and one app replica for a standard customer. When a
worker fails, move the pod to a healthy worker in the same Availability
Zone and reattach the disk. If the zone or disk is lost, restore a snapshot
in a healthy zone and recover matching PostgreSQL metadata. Verify files
before resuming writes. Automate backups and alerts. During a restore, one
engineer runs recovery and the other verifies the data and updates the customer.

About 30 large tenants could account for 60 TB of file data before backups.
Benchmark realistic traffic. Give heavy tenants dedicated capacity when
they affect others. For customers who need to keep serving through a zone
outage, test regional EFS, app replicas spread across zones, and Multi-AZ
RDS together. Use that more expensive setup where recovery targets justify it.

### Deployments, versions, and migration

Keep each customer's region, tier, and pinned image digest in GitHub.
Use GitHub Actions with scoped AWS roles and encrypted, locked Terraform
state per region or isolated account. Build each monthly release once.
Smoke-test it internally, upgrade a few customers, then roll it out in
batches. Allow pins at N, N−1, or N−2. Pause on failed checks and restore
the previous image when the schema is compatible. Test schema migration
paths separately.

Automate one small deployment and rehearse its restore first. Move the
15 existing customers in waves. Freeze writes for the final copy, verify
file counts and sampled checksums, then switch traffic. Add the second
region and bank deployments as customers need them, and test the large
tier before using it broadly.

## 3. Alternatives considered

**Which options did we consider, and why did we choose a different approach?**

| Option | Why we would defer it |
| --- | --- |
| A cluster and RDS instance for every customer | Stronger isolation, with too much cost and patching for two engineers. Reserve it for contractual or measured needs. |
| Regional EFS for every customer | Easier cross-zone recovery, with a different cost and performance profile. Keep EBS where a tested restore meets the agreed downtime. |
| S3 for file contents immediately | Good candidate for future scale. It changes the application's file handling and recovery, so first benchmark the existing model. |
| Customer self-service portal | A Git-based workflow covers initial onboarding and release needs with less to maintain. |

# File Drop SaaS platform

Give each customer their own File Drop instance, database and file storage.
Share AWS infrastructure where customer contracts allow it. Automate
deployments before growing from 15 customers to 300 in 18 months.

## 1. Assumptions and open questions

| Assumption | What changes if it is wrong |
| --- | --- |
| Standard contracts allow dedicated workloads, databases and volumes on shared regional infrastructure. | Move customers requiring a dedicated cluster or account to the isolated deployment model used for the bank. |
| Each bank has an approved in-country AWS region with EKS, RDS and sufficient capacity. Residency covers file bytes, metadata, backups and logs containing customer data. | Confirm scope and approved regions before onboarding. If AWS lacks an approved in-country footprint, agree a compliant hosting option before committing. |
| Brief maintenance windows are acceptable for small tenants. Recovery objectives and upload performance targets are still open. | Agree downtime, recovery point and recovery time with customers. Tighter AZ availability would require regional storage and Multi-AZ database failover, with restore drills against the agreed objectives. |
| 2 TB refers to total tenant storage. Peak concurrency, individual file sizes and traffic distribution are unknown. | Measure upload size, concurrency, disk throughput, DB connections and node utilization on current deployments. Validate the large tier with representative concurrent uploads and downloads before migration. |
| Versions N, N−1 and N−2 can coexist, and supported sequential upgrades can be tested. | Increase compatibility testing or limit the supported upgrade paths explicitly. Agree how urgent security patches affect version holds. |

## 2. Proposed design

Use a shared EKS cluster in each region serving standard customers. Start with one region in the EU and one in the US as demand requires. Reuse the existing cluster if it meets the placement and isolation requirements. Use one deployment template across regions and customer accounts. Each tenant gets its own namespace, Deployment, Service, credentials, PostgreSQL database and file volume. Small tenants can share a regional RDS instance while keeping separate databases and login roles. Place high-load tenants on dedicated RDS instances and dedicated compute where measurements show contention or the contract requires it.

```mermaid
flowchart LR
    ClientA["Customer A"] --> Edge["Regional HTTPS ingress"]
    ClientB["Customer B"] --> Edge
    subgraph Cluster["Shared regional EKS cluster"]
        subgraph A["Namespace tenant-a"]
            AppA["File Drop Service and Deployment"]
            VolumeA["Customer A PVC"]
            AppA --> VolumeA
        end
        subgraph B["Namespace tenant-b"]
            AppB["File Drop Service and Deployment"]
            VolumeB["Customer B PVC"]
            AppB --> VolumeB
        end
    end
    Edge -->|"a.example.com"| AppA
    Edge -->|"b.example.com"| AppB
    AppA --> DBA["Customer A database and login"]
    AppB --> DBB["Customer B database and login"]
    Git["GitHub tenant inventory"] --> CI["GitHub Actions"]
    CI -.-> AppA
    CI -.-> AppB
    CI -.-> Bank["Bank-owned AWS account"]
```

### Namespace and data isolation

Create one namespace per customer, for example `tenant-a` and `tenant-b`.
Each namespace has its own Service, Deployment, service account, Secret and
PVC. The ingress maps each authenticated customer hostname to that tenant's
Service. Match the authenticated tenant to the hostname before forwarding.
Scope deployment permissions to the target namespace and give app service
accounts no Kubernetes API permissions by default.

Block network traffic by default. Allow the ingress controller to reach the
app, and allow the app to reach DNS and its own database. Use a Kubernetes
network plugin that enforces these rules. Set CPU and memory limits per tenant. On shared RDS, give
each app its own database role, revoke default cross-database connection
rights, and cap connections. Keep file storage on the tenant's own PVC.
Namespaces share the cluster's control plane and, for standard tenants, its
workers. Use dedicated infrastructure when a contract requires that boundary.

Before onboarding a customer, verify that Customer A cannot route to Customer
B's Service, read its Kubernetes Secrets or connect to its database. Confirm
that each authenticated customer can still upload and retrieve its own files.

Keep each bank's workload, databases, volumes, snapshots, encryption keys and customer-data logs in its approved country. Place the first bank in a provider-operated stack in its approved country, with dedicated workload and data resources. For the bank that owns its AWS account, deploy the same template into a dedicated VPC, cluster and database in that account. Use a narrowly scoped role trusted by the GitHub job with OIDC, subject to bank approval, or run deployment jobs under the bank's control. Keep infrastructure state and customer secrets in the approved account and region. Disable cross-region retention or replication unless the destination is approved.

### Shared responsibility

For standard tenants and the bank on provider-operated infrastructure, our
platform team owns the AWS account and day-to-day operations. For the
bank-owned deployment, agree the operating boundary before onboarding and
record who approves changes, who responds to incidents, and who can restore
the service.

| Area | AWS | File Drop platform team | Customer or bank |
| --- | --- | --- | --- |
| Infrastructure and access | Operates the underlying cloud and the managed EKS and RDS service infrastructure. | Configures networking, cluster access, workload identities, tenant isolation, encryption, and logging. Maintains worker nodes, add-ons, and app images. Schedules managed-service version upgrades. | Each customer manages its users and grants. The bank that owns its AWS account controls account access, organization policies, key administration, and any delegation to our team. |
| Releases | Provides the managed services used by the deployment. | Builds and tests each version, manages version pins and rollout waves, handles migrations, and owns rollback. | Chooses its supported release window. The account-owning bank approves or runs deployments through its own change process if it retains that authority. |
| Data, backups, and recovery | Provides storage, encryption, and backup capabilities. | Configures retention and backups for both file contents and metadata. Tests restores and checks consistency before reopening writes. | Agrees residency, retention, recovery point, and recovery time requirements. The account-owning bank approves backup locations and authorizes restore access in its account. |
| Monitoring and incidents | Helps diagnose AWS service incidents through AWS Support. | Monitors the application and tenant boundaries, leads app and platform incident response, and provides impact and recovery updates. | Reports customer-side issues and supplies an escalation contact. The account-owning bank leads account-level incidents and coordinates any customer or regulator notifications assigned to it by contract. |

For the account-owning bank, choose either a bank-run deployment workflow or
a narrowly scoped role it can revoke. Agree an escalation route and a
time-limited emergency access process. Rehearse a release and a restore
together before going live. Apply each bank's residency rules to file data,
database records, backups and logs containing customer data.

### When the bank runs the deployment

The bank provides a runner that can reach its private EKS endpoint and an
approved role for that runner. It keeps Terraform state, images, secrets,
and audit logs in its account and approved region. We supply the versioned
deployment template, image digest, upgrade notes and smoke tests.

The bank reviews and applies the Terraform plan, deploys the approved
version, and keeps the release record. We help diagnose application issues
and supply a compatible rollback version. Before the first production release,
rehearse a deployment, a rollback, and a restore with the bank. This is the
proposed production handoff. The assessment demo uses local Terraform state
and an unauthenticated File Drop API.

### Storage and scale

Start with one app replica and one EBS volume per standard customer. Grow
by adding tenant deployments and increasing regional capacity as needed. At
300 customers, roughly 30 could be large. At 2 TB each, those 30 could use
about 60 TB before backups. Check worker capacity, subnet IPs, disk
attachments, database connections and cost before each onboarding wave.
Give heavy workloads dedicated worker capacity if they crowd out other
customers.

Use regional EFS for customers that need their app to keep serving across
zone failures, or that need several app replicas to share the same files.
Benchmark upload and download performance before committing to this tier.
Give each customer on it a separate filesystem. Pair it with Multi-AZ
PostgreSQL and app replicas spread across zones if the target is to keep
serving during a zone outage. Test that setup under a simulated failure.
Before adding replicas, run schema changes once per release, limit upload
sizes, and paginate the file listing.

### When a node or zone fails

- **One worker fails.** The disk can still be attached in its original
  Availability Zone. Kubernetes replaces the pod once a healthy worker in
  that zone has room. Keep spare capacity or make sure the worker pool can
  add a node there.
- **The zone goes down or the disk is lost.** A worker in another zone cannot
  mount the original EBS disk. For standard tenants, restore a new volume from
  a snapshot in a healthy zone. Recover PostgreSQL to the matching recovery
  point if needed, verify that file IDs and bytes agree with the database,
  then reopen traffic. If the original zone comes back during recovery,
  keep writes on one instance to avoid two competing copies.
- **Two engineers can operate this with one recovery procedure.** Automate
  snapshots, database backups and alerts. During an incident, one engineer
  runs the recovery and the other verifies the data and updates the customer.
  Rehearse a restore and measure how long it takes. If the measured downtime
  or data loss misses a customer's targets, move that customer to the
  regional tier before promising those targets.

### Provisioning and releases

Keep one record per customer in GitHub. It says where the customer runs, which tier they use, which image they run, and when they can upgrade. Review changes in a pull request. GitHub Actions assumes an AWS role via OIDC, runs Terraform for regional infrastructure and tenant dependencies, then applies the rendered Kubernetes manifests. Keep remote encrypted state per region and per isolated account, with state locking and a workflow concurrency group per Terraform state. Run smoke tests on onboarding and upgrades. Pause a rollout wave when error rates or latency exceed its agreed baseline, and keep the affected tenants on their last known-good version while investigating. Store secret values in each deployment account.

Build each monthly release once. Test it internally, upgrade a few customers, then roll it out in batches. Pin tenants at N, N−1 or N−2 as agreed, and track the next required upgrade date. Use a separate migration step and compatible schema changes across supported versions. Test N−2 to N via the supported migration sequence. Revert the image on failed application checks if the schema remains compatible. Treat incompatible migrations as planned maintenance with a tested recovery procedure.

### Operate and migrate

Monitor errors and response times for upload, download and listing. Also track disk space, database connections and failed backups. Include the customer ID in alerts so either engineer can identify who is affected. Use RDS point-in-time recovery and per-volume backups. File bytes and metadata can drift across independent backup times. For a consistent recovery point, quiesce writes for a coordinated backup, record the recovery points together and verify file IDs against restored metadata before reopening traffic. On shared RDS, restore to a temporary instance and extract the affected tenant's database. Rehearse a small-tenant restore and a large-tenant transfer before agreeing recovery commitments.

1. Automate one small deployment and rehearse its restore. Get one-command deployment and rollback working before adding regions or tiers.
2. Migrate the 15 existing customers in waves. Back up files and metadata, freeze writes for the final sync, and check file counts and sampled checksums before switching traffic. Keep the old instance read-only while verifying the new one. After the new instance accepts writes, reconcile new data before any rollback.
3. Add the second region and bank placement paths as customers need them. Benchmark one representative large tenant before adopting the large-tenant storage path more widely.

## 3. Alternatives considered

| Alternative | Decision |
| --- | --- |
| Cluster and RDS instance per customer | Stronger infrastructure isolation, with 300 control planes, patch cycles and database instances for two engineers to operate. Reserve dedicated infrastructure for contractual isolation and demonstrated load. |
| Regional EFS for every tenant immediately | Eases cross-AZ operation but introduces a new performance profile and cost model. Keep the EBS path for small tenants with acceptable recovery windows and test EFS for the large tier. |
| S3 for file contents now | Removes the AZ-bound filesystem and may suit future traffic. It requires changing upload, download and recovery semantics. Revisit when measurements or availability objectives justify that work. |
| Build a customer-facing provisioning portal | Git-backed onboarding and release changes are sufficient for a two-engineer team at this stage. Revisit once onboarding volume or support requests expose a specific bottleneck. |

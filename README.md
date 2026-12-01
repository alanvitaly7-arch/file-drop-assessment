# File Drop assessment

## Deploy from scratch

Install Git, AWS CLI, Terraform, kubectl, Docker with Buildx, and Python 3.
The smoke test also uses curl and jq. Sign in to the dedicated assessment
AWS account. The deployer needs permission to provision resources, push
images, read the database secret, and deploy to Kubernetes.

```sh
git clone https://github.com/alanvitaly7-arch/file-drop-assessment.git
cd file-drop-assessment
cp terraform.tfvars.example terraform.tfvars
```

Open `terraform.tfvars` and replace all three example values:

| Input | What to set |
| --- | --- |
| `assessment_account_id` | The 12-digit ID of the account authorized for the deployment. |
| `cluster_admin_user` | The IAM role or user ARN that will administer EKS. For an assumed role, use its IAM role ARN in place of the temporary STS session ARN. |
| `operator_cidr` | The allowed outbound IPv4 range for the machine or runner that will run kubectl. Use a single-IP `/32` when appropriate. |

The default region is Stockholm (`eu-north-1`). These steps assume the fixed
resource names are free. If File Drop already exists in the account, use
its original Terraform state to manage it. Keep the state and saved plans
private and out of Git.

```sh
aws sts get-caller-identity
terraform init
terraform validate
terraform plan -out=filedrop.tfplan
```

Review the saved plan first. Apply it only when the target account and
proposed changes are correct, then deploy using a fresh image tag:

```sh
terraform apply filedrop.tfplan
bash deploy.sh "filedrop-$(git rev-parse --short HEAD)"
kubectl --context filedrop-filedrop -n filedrop port-forward svc/filedrop 8080:8080
```

The deployment script builds a Linux AMD64 image for the managed t3.medium
workers. Choose a new tag for a new build. An existing tag reuses the image
already in ECR.

## Main choices and trade-offs

| Choice | Why it fits the exercise |
| --- | --- |
| Standard EKS and a managed node group | Reuses the existing Terraform modules and lets AWS manage the control plane. The container runs as a non-root user. |
| Private RDS PostgreSQL | Keeps metadata, database maintenance, and recovery independent of app rollouts. The deploy script reads the RDS-managed secret and supplies the connection string through a Kubernetes Secret. |
| Encrypted gp3 EBS volume for file contents | Preserves the starter application's local-disk behavior. The single replica uses `Recreate` so the old pod stops before the new one mounts the volume. This causes a brief interruption during updates, and the volume binds the workload to one Availability Zone. |
| ClusterIP and port-forward | Provides a private demonstration path. The app and its request path have no authentication. IAM controls operator access to AWS and Kubernetes. The starter application source is unchanged. |
| Separate liveness and readiness probes | Liveness checks whether the process responds. Readiness also checks PostgreSQL and the data directory. When the database is unavailable, the Service stops routing new traffic to the unready pod. |

## Assessment deliverables

- [Application API](APP.md)
- [SaaS platform design](DESIGN.md)

## Live verification

We verified the deployment in the assessment AWS account in Stockholm using
a fresh GitHub checkout and empty Terraform state. These checks passed:

| Check | Pass criteria |
| --- | --- |
| Infrastructure | Terraform creates the stack from empty state. A second plan reports no changes. |
| Rollout and storage | The Deployment has one available replica, the EBS CSI add-on is active, and the 10 GiB claim is bound. |
| Health | `/healthz` and `/readyz` both return HTTP 200. |
| Upload and retrieval | Upload returns a file ID, the listing includes that ID, and the downloaded bytes match the original. |
| Persistence | After replacing the pod, the same ID is still listed and its downloaded bytes still match. |

To repeat the smoke test, keep the port-forward open and run these commands
from a second terminal:

```sh
base=http://localhost:8080
curl -fsS "$base/healthz"
curl -fsS "$base/readyz"
printf 'hello File Drop\n' > smoke-input.txt
id=$(curl -fsS -F file=@smoke-input.txt "$base/files" | jq -er .id)
curl -fsS "$base/files" | jq -e --arg id "$id" 'any(.[]; .id == $id)'
curl -fsS "$base/files/$id" -o smoke-output.txt
cmp smoke-input.txt smoke-output.txt
```

Restart the deployment with `kubectl --context filedrop-filedrop -n filedrop rollout restart deployment/filedrop`.
Wait for the rollout, reopen the port-forward, and repeat the download and
comparison using the same ID.

## Edge cases and recovery

We replaced the app pod on AWS and confirmed that the same file was still
available. We reviewed the failure scenarios below against the code and
Kubernetes configuration. We still need to simulate those failures.

| Scenario | Current behavior | Response |
| --- | --- | --- |
| Replacement pod fails to become ready | With one replica and the `Recreate` strategy, the old pod has already stopped. The Service has no ready endpoint until a pod becomes ready. | Check rollout events, probes, logs and EBS attachment. Redeploy the last working image when its schema is compatible. Keep the existing PVC. |
| The worker node fails | The EBS disk still exists. Kubernetes can start a new pod and attach the disk to a healthy worker in the same zone. | Check that the node group can supply a worker in that zone. Once the pod is ready, download a known file to confirm recovery. |
| The whole zone is unavailable, or the disk is lost | A worker in another zone cannot attach the original disk. Recovery depends on the backups. | Restore the disk snapshot to a new volume in a healthy zone. Use the matching database recovery point, verify files against their metadata, and reopen traffic once those checks pass. |
| PostgreSQL is unreachable | Readiness returns 503 while liveness can still return 200. Kubernetes stops sending new Service traffic to the unready pod. An in-flight upload can still fail after writing its bytes. | Check RDS health, database connectivity and credentials. Confirm readiness and a new upload/download after recovery, then reconcile any incomplete uploads. |
| Upload fails after writing a file, or the client times out | Bytes are written before metadata is committed. A failed commit can leave an orphan, and a retry can create a duplicate if the original commit succeeded. | Check for the original UUID in PostgreSQL before deleting bytes. Add an idempotency key and reconciliation as described below. |
| The volume fills during an upload | A write can fail and leave a partial file. App readiness only checks whether the directory is writable. | Alert on free space and expand the PVC when capacity is available. Verify the app can write again, reconcile partial files and add upload size limits for production. |

The [SaaS design](DESIGN.md#storage-and-failure-recovery) explains who handles
recovery and when a customer needs storage that can work across zones.

## Next steps

Automate versioned deployments with GitHub Actions so each release is
reproducible, traceable to a commit, and easy to roll back.

1. **Validate pull requests.** Run the app against PostgreSQL 16, exercise
   upload, listing, and download, and validate the Terraform and Kubernetes
   configuration. Catch deployment errors before publishing an image.
2. **Build once per version.** On a version tag such as `v1.2.0`, build the
   Linux AMD64 image and push it to ECR with an immutable tag. Record its
   digest and promote that same digest through every environment and tenant.
3. **Deploy and verify.** Deploy the digest to staging first. Use GitHub OIDC
   to assume a scoped AWS role and run the deployment from a runner that can
   reach the restricted EKS endpoint. Wait for Kubernetes readiness and run
   an upload/download smoke test. Require approval before deploying to
   production, then roll out in batches while keeping each tenant pinned
   to its chosen version. Gate promotion on the checks above. Run the
   pod-replacement test in staging, and run health and file round-trip checks
   after each production batch. Stop promotion on a failed check and retain
   rollout events and application logs for diagnosis.
4. **Roll back safely.** Record the last working digest for each environment
   or tenant. If a rollout fails, pause promotion and redeploy that digest
   when the database schema is still compatible. Test schema migrations
   separately across the supported versions.
5. **Keep infrastructure changes separate.** For Terraform changes, save a
   plan for review and apply it through a protected workflow. Use encrypted
   remote state with locking so infrastructure changes are reviewable and
   app releases can run independently.


### Rehearse a zone outage

With two engineers, start by automating EBS snapshots and recording the
matching PostgreSQL recovery point. Rehearse restoring both in a healthy
zone, verify a sample of uploaded files against the restored database, and
measure downtime and data loss. Use those results to set recovery expectations
with customers.

Keeping the service online through a zone outage costs more. It requires
regional file storage, app replicas in more than one zone, and Multi-AZ
PostgreSQL. Use that setup for customers whose availability requirements
justify the extra AWS spend and operational work. Keep the simpler
backup-and-restore approach where a recovery window is acceptable. See the
[SaaS recovery plan](DESIGN.md#storage-and-failure-recovery).

### Upload reliability

The current app writes file bytes under a generated UUID before committing
metadata to PostgreSQL. A database error at that point can leave an orphaned
file. If a commit result is ambiguous, check PostgreSQL for that UUID before
cleaning up the bytes. A retry currently creates a new UUID and can duplicate
a completed upload.

With more time, add an idempotency key and a persisted upload state so retries
can return the original file ID. Write to a temporary path and publish complete
bytes atomically, then reconcile stale uploads by comparing filesystem entries
with database records. Validate the recovery path with a deliberately
interrupted upload and a retry using the same key.

### Security Validation and Penetration Testing

- Conduct OWASP-based penetration testing of the upload and download endpoints.
- Assess risks related to malicious file uploads, path traversal, and resource exhaustion.
- Validate tenant isolation through Kubernetes NetworkPolicies and IAM least-privilege permissions.
- Integrate container image vulnerability scanning into the CI/CD pipeline.
- Automate security regression tests to prevent previously identified vulnerabilities from being reintroduced in subsequent releases.

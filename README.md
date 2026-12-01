# File Drop assessment

## Deploy from scratch

Use AWS CLI, Terraform, kubectl, Docker with Buildx, and Python 3. Use the
dedicated assessment AWS account and an identity that can provision resources,
push images, read the database secret, and get Kubernetes access. The machine
running kubectl must be able to reach the restricted EKS endpoint.

From the repository root, copy `terraform.tfvars.example` to `terraform.tfvars`.
Set the assessment account ID, the IAM principal ARN for EKS administration,
and the operator IPv4 CIDR. Use the outbound IPv4 address of the machine
running kubectl with a `/32` when appropriate. Keep the local Terraform state
in a persistent, private location.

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

The clean-room test started from the GitHub checkout and fresh Terraform state
in Stockholm. The test stack used distinct AWS resource names so it could run
alongside the original. The following checks passed in AWS.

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

The pod-replacement test passed on AWS. The failure scenarios below were
reviewed against the application and manifests and still need fault-injection
tests.

| Scenario | Current behavior | Response |
| --- | --- | --- |
| Replacement pod fails to become ready | With one replica and the `Recreate` strategy, the old pod has already stopped. The Service has no ready endpoint until a pod becomes ready. | Check rollout events, probes, logs and EBS attachment. Redeploy the last working image when its schema is compatible. Keep the existing PVC. |
| A node fails or its Availability Zone is unavailable | A replacement pod can remount the EBS volume on a suitable node in the same AZ. An AZ outage can make the files unavailable even if another AZ has healthy workers. | For a node failure, verify replacement capacity in the same AZ. For a sustained AZ outage, restore files and matching metadata from a coordinated recovery point. Use regional storage when the customer's recovery objectives require cross-AZ access. |
| PostgreSQL is unreachable | Readiness returns 503 while liveness can still return 200. Kubernetes stops sending new Service traffic to the unready pod. An in-flight upload can still fail after writing its bytes. | Check RDS health, database connectivity and credentials. Confirm readiness and a new upload/download after recovery, then reconcile any incomplete uploads. |
| Upload fails after writing a file, or the client times out | Bytes are written before metadata is committed. A failed commit can leave an orphan, and a retry can create a duplicate if the original commit succeeded. | Check for the original UUID in PostgreSQL before deleting bytes. Add an idempotency key and reconciliation as described below. |
| The volume fills during an upload | A write can fail and leave a partial file. App readiness only checks whether the directory is writable. | Alert on free space and expand the PVC when capacity is available. Verify the app can write again, reconcile partial files and add upload size limits for production. |

For shared-cluster scenarios such as noisy neighbors, a cross-tenant access
attempt, or a customer-specific restore, see the [SaaS design](DESIGN.md).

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

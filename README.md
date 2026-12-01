# File Drop assessment

This checkout targets a fresh standard EKS cluster in Stockholm. Run Terraform
from the repository root using the assessment AWS identity. Copy the example
inputs to terraform.tfvars and replace all three values with the approved
account, durable IAM principal ARN, and operator IPv4 CIDR. Keep the local
state in a persistent, private location.

```sh
terraform init
terraform validate
terraform plan -out=filedrop.tfplan
```

Review the saved plan before approving any apply. After an approved apply,
run `bash deploy.sh <unique-image-tag>` from a machine with Docker Buildx,
kubectl, AWS CLI, and access to the Kubernetes API. The script builds a Linux
AMD64 image for the managed t3.medium workers. The service is reachable
through `kubectl --context filedrop-filedrop -n filedrop port-forward svc/filedrop 8080:8080`.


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

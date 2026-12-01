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

File Drop ran on standard EKS in Stockholm with two managed workers, private
RDS PostgreSQL, ECR and an encrypted 10 GiB EBS gp3 volume. The health and
readiness endpoints passed. An uploaded file appeared in the listing and
downloaded byte-for-byte before and after a pod restart.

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

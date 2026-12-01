#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

tag=${1:?Usage: ./deploy.sh IMAGE_TAG}
region=$(terraform output -raw region)
cluster=$(terraform output -raw cluster)
repository=$(terraform output -raw repository_url)
db_host=$(terraform output -raw db_host)
secret_arn=$(terraform output -raw db_secret_arn)
image="$repository:$tag"

aws eks update-kubeconfig --region "$region" --name "$cluster" --alias "filedrop-$cluster"
kube=(kubectl --context "filedrop-$cluster")

if ! aws ecr describe-images --region "$region" --repository-name "${repository#*/}" \
    --image-ids "imageTag=$tag" >/dev/null 2>&1; then
    aws ecr get-login-password --region "$region" | docker login --username AWS --password-stdin "${repository%%/*}"
    docker buildx build --platform linux/amd64,linux/arm64 --tag "$image" --push .
fi

"${kube[@]}" create namespace filedrop --dry-run=client -o yaml | "${kube[@]}" apply -f -
aws secretsmanager get-secret-value --region "$region" --secret-id "$secret_arn" \
    --query SecretString --output text |
    python3 -c '
import json
import sys
from urllib.parse import quote

credentials = json.load(sys.stdin)
username = quote(credentials["username"], safe="")
password = quote(credentials["password"], safe="")
host = sys.argv[1]
url = f"postgresql://{username}:{password}@{host}:5432/filedrop?sslmode=require&connect_timeout=2"
print(json.dumps({
    "apiVersion": "v1",
    "kind": "Secret",
    "metadata": {"name": "filedrop-db", "namespace": "filedrop"},
    "type": "Opaque",
    "stringData": {"DATABASE_URL": url},
}))
' "$db_host" | "${kube[@]}" apply --server-side -f -
"${kube[@]}" apply -f k8s/storage.yaml -f k8s/service.yaml
"${kube[@]}" set image --local -f k8s/deployment.yaml "filedrop=$image" -o yaml |
    "${kube[@]}" apply -f -
"${kube[@]}" -n filedrop rollout status deployment/filedrop --timeout=15m

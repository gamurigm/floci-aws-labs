#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/kube-env.sh
bash scripts/harbor-network.sh

id=$(docker compose ps -q floci)
endpoint="http://$(docker inspect --format '{{(index .NetworkSettings.Networks "floci-aws-labs_default").IPAddress}}' "$id"):4566"
queue_url=$(terraform -chdir=infra output -raw orders_queue_url)
queue_path=${queue_url#*://}
queue_path=${queue_path#*/}
registry=localhost:5000/orders/floci-lab-orders

docker build -t "$registry:v1" app
docker push "$registry:v1"

kubectl apply -f k8s/rbac.yaml
kubectl create namespace identity --dry-run=client -o yaml | kubectl apply -f -
kubectl -n orders create configmap orders-endpoints \
  --from-literal=AWS_ENDPOINT_URL="$endpoint" \
  --from-literal=AWS_ENDPOINT_URL_STS="$endpoint" \
  --from-literal=ORDERS_QUEUE_URL="$endpoint/$queue_path" \
  --from-literal=ORDERS_BUCKET=floci-lab-orders \
  --dry-run=client -o yaml | kubectl apply -f -
if [[ -z $(kubectl -n identity get secret keycloak-admin --ignore-not-found -o name) ]]; then
  python3 -c 'import secrets, sys; sys.stdout.write(secrets.token_urlsafe(24))' |
    kubectl -n identity create secret generic keycloak-admin --from-file=password=/dev/stdin
fi
kubectl apply -f gitops/workloads.yaml

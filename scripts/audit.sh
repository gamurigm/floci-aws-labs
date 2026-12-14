#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lab-env.sh
umask 077

aws_local() {
  aws --endpoint-url "$AWS_ENDPOINT_URL" "$@"
}

scratch=$(mktemp -d)
key_id=
cleanup() {
  if [[ -n $key_id ]]; then
    aws_local iam delete-access-key --user-name floci-lab-reader --access-key-id "$key_id"
  fi
  rm -f -- "$scratch/payload" "$scratch/result" "$scratch/error" "$scratch/records"
  rmdir -- "$scratch"
}
trap cleanup EXIT

object="audit-demo/$(date -u +%s)-$$.txt"
printf 'pedido de prueba\n' > "$scratch/payload"
aws_local s3api put-object --bucket floci-lab-orders --key "$object" --body "$scratch/payload" >/dev/null

read -r key_id secret < <(
  aws_local iam create-access-key --user-name floci-lab-reader \
    --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text
)
as_reader() {
  AWS_ACCESS_KEY_ID="$key_id" AWS_SECRET_ACCESS_KEY="$secret" aws_local "$@"
}
as_reader s3api get-object --bucket floci-lab-orders --key "$object" "$scratch/result" >/dev/null
cmp "$scratch/payload" "$scratch/result"
if as_reader s3api delete-object --bucket floci-lab-orders --key "$object" 2>"$scratch/error"; then
  echo 'Error: el lector pudo borrar el objeto' >&2
  exit 1
fi
if ! grep -q 'AccessDenied' "$scratch/error"; then
  cat "$scratch/error" >&2
  exit 1
fi

for attempt in {1..40}; do
  : > "$scratch/records"
  while IFS= read -r log; do
    [[ -n $log && $log != None ]] || continue
    aws_local s3 cp "s3://floci-lab-audit/$log" - --only-show-errors | gzip -dc |
      python3 -c 'import json, sys; print(json.dumps(json.load(sys.stdin)))' >> "$scratch/records"
  done < <(aws_local s3api list-objects-v2 --bucket floci-lab-audit --prefix AWSLogs/ \
    --query 'Contents[].Key' --output text | tr '\t' '\n')
  if python3 - "$scratch/records" "$object" "$key_id" <<'PY'
import json
import sys

path, key, access_key = sys.argv[1:]
events = {}
with open(path, encoding="utf-8") as stream:
    for line in stream:
        for event in json.loads(line)["Records"]:
            if event.get("requestParameters", {}).get("key") == key and event.get("userIdentity", {}).get("accessKeyId") == access_key:
                events[event["eventName"]] = event
if events.get("GetObject", {}).get("errorCode") or "GetObject" not in events:
    sys.exit(1)
if events.get("DeleteObject", {}).get("errorCode") != "AccessDenied":
    sys.exit(1)
for name in ("GetObject", "DeleteObject"):
    event = events[name]
    print(event["eventTime"], event["userIdentity"].get("arn"), name, event.get("errorCode", "OK"))
PY
  then
    exit 0
  fi
  sleep 2
done
echo 'CloudTrail todavía no contiene ambos eventos esperados' >&2
exit 1

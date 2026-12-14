# Cargar en Bash desde la raíz después de aplicar Terraform con enable_eks=true.
source scripts/lab-env.sh
floci_kube_login() {
  local dir="$HOME/.local/state/floci-aws-labs" key secret
  (umask 077; mkdir -p "$dir") || return
  if [[ ! -s "$dir/eks-key" ]]; then
    local fields
    fields=$(aws --endpoint-url "$AWS_ENDPOINT_URL" iam create-access-key \
      --user-name floci-lab-kubectl --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text) || return
    (umask 077; printf '%s\n' "$fields" > "$dir/eks-key") || return
  fi
  read -r key secret < "$dir/eks-key" || return
  export AWS_ACCESS_KEY_ID="$key" AWS_SECRET_ACCESS_KEY="$secret"
  export KUBECONFIG="$dir/kubeconfig"
  aws --endpoint-url "$AWS_ENDPOINT_URL" eks update-kubeconfig --name floci-lab
}
floci_kube_login

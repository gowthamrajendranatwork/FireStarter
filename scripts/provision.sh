#!/usr/bin/env bash
# Creates or updates one Azure environment, then tells GitHub how to deploy to it.
#   scripts/provision.sh staging
#   scripts/provision.sh production
# Run it from your own computer, signed in with `az login` (Owner on the subscription) and `gh auth login`.
set -euo pipefail
cd "$(dirname "$0")/.."

environment=${1:-}
[[ $environment == staging || $environment == production ]] || { echo "Usage: $0 staging|production" >&2; exit 1; }
[[ -f infra/settings.env ]] || { echo "Copy infra/settings.env.example to infra/settings.env first." >&2; exit 1; }
set -a
# shellcheck source=/dev/null
. infra/settings.env
set +a
[[ $PREFIX =~ ^[a-z][a-z0-9]{2,9}$ ]] || { echo "PREFIX must be 3 to 10 lowercase letters or digits, starting with a letter." >&2; exit 1; }

[[ -z ${SUBSCRIPTION:-} ]] || az account set --subscription "$SUBSCRIPTION"
subscription=$(az account show --query id -o tsv)

shared=rg-$PREFIX-shared
group=rg-$PREFIX-$environment
repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
echo "This will create or update $group and $shared in subscription:"
az account show --query '{name:name, id:id}' -o table
read -r -p "These resources cost money every month. Continue? [y/N] " answer
[[ $answer == [yY] ]] || exit 1

for provider in App ContainerRegistry DBforPostgreSQL Insights ManagedIdentity Network OperationalInsights; do
  az provider register --namespace "Microsoft.$provider" --wait -o none
done
az group create -n "$shared" -l "$LOCATION" -o none
az group create -n "$group" -l "$LOCATION" -o none

echo "Container registry"
REGISTRY=$(az deployment group create -g "$shared" -n registry -f infra/registry.bicep -p prefix="$PREFIX" --query properties.outputs.name.value -o tsv)
REGISTRY_GROUP=$shared

# GitHub puts these permanent IDs in its tokens, so a renamed or re-created repository cannot inherit access.
GITHUB_SUBJECT=$(gh api "repos/$repo" --jq "\"repo:\(.owner.login)@\(.owner.id)/\(.name)@\(.id):environment:$environment\"")

# A budget's start date cannot change, so keep the first one.
BUDGET_START=$(az resource show -g "$group" --resource-type Microsoft.Consumption/budgets -n "budget-$PREFIX-$environment" \
  --api-version 2023-11-01 --query properties.timePeriod.startDate -o tsv 2>/dev/null || true)
BUDGET_START=${BUDGET_START:0:10}
BUDGET_START=${BUDGET_START:-$(date -u +%Y-%m-01)}
export REGISTRY REGISTRY_GROUP GITHUB_SUBJECT BUDGET_START

echo "Network, database and monitoring. The first run takes 10 to 20 minutes."
deploy_client=$(az deployment group create -g "$group" -n platform -p "infra/$environment.bicepparam" --query properties.outputs.deployClientId.value -o tsv)

echo "Sign-in registration"
name=$PREFIX-$environment
auth_client=$(az ad app list --display-name "$name" --query "[?displayName=='$name'].appId | [0]" -o tsv)
if [[ -z $auth_client ]]; then
  auth_client=$(az ad app create --display-name "$name" --sign-in-audience AzureADMyOrg --query appId -o tsv)
fi
az ad app update --id "$auth_client" --identifier-uris "api://$auth_client" --set api.requestedAccessTokenVersion=2
az ad sp show --id "$auth_client" -o none 2>/dev/null || az ad sp create --id "$auth_client" -o none

# Where Entra may send people after they sign in. Addresses you added yourself, such as your own domain, stay.
domain=$(az containerapp env show -g "$group" -n "cae-$name" --query properties.defaultDomain -o tsv)
callback=https://ca-api.$domain/auth/callback
mapfile -t callbacks < <(az ad app show --id "$auth_client" --query 'web.redirectUris[]' -o tsv)
[[ " ${callbacks[*]} " == *" $callback "* ]] || callbacks+=("$callback")
az ad app update --id "$auth_client" --web-redirect-uris "${callbacks[@]}"

# Lets the API prove to Entra that it is this app, using its managed identity instead of a stored password.
if [[ -z $(az ad app federated-credential list --id "$auth_client" --query "[?name=='api-identity'].id" -o tsv) ]]; then
  tenant=$(az account show --query tenantId -o tsv)
  identity=$(az identity show -g "$group" -n "id-api-$name" --query principalId -o tsv)
  az ad app federated-credential create --id "$auth_client" -o none --parameters @- <<JSON
{
  "name": "api-identity",
  "issuer": "https://login.microsoftonline.com/$tenant/v2.0",
  "subject": "$identity",
  "audiences": ["api://AzureADTokenExchange"]
}
JSON
fi

echo "GitHub environment. Only the main branch may use it."
gh api -X PUT "repos/$repo/environments/$environment" --input - >/dev/null <<'JSON'
{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
JSON
branches=$(gh api "repos/$repo/environments/$environment/deployment-branch-policies" --jq '.branch_policies[].name')
grep -qx main <<<"$branches" ||
  gh api -X POST "repos/$repo/environments/$environment/deployment-branch-policies" -f name=main >/dev/null
set_variable() { gh variable set "$1" --env "$environment" --body "$2"; }
# Not passwords, but stored as secrets so that GitHub hides them in public logs.
set_secret() { gh secret set "$1" --env "$environment" --body "$2"; }
set_secret AZURE_CLIENT_ID "$deploy_client"
set_secret AZURE_TENANT_ID "$(az account show --query tenantId -o tsv)"
set_secret AZURE_SUBSCRIPTION_ID "$subscription"
set_variable RESOURCE_GROUP "$group"
set_variable PREFIX "$PREFIX"
set_variable REGISTRY "$REGISTRY"
set_variable AUTH_CLIENT_ID "$auth_client"
gh variable set "DEPLOY_${environment^^}" --body true

echo "Done. The next merge to main deploys to $environment."

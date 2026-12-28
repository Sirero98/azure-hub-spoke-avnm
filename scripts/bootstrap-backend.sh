#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------
# Terraform remote backend bootstrap
# Creates the resource group, storage account and container that
# hold the Terraform state. Idempotent: safe to run more than once.
#
# Optional overrides:
#   TF_STATE_RESOURCE_GROUP   (default: rg-tfstate)
#   TF_STATE_LOCATION         (default: westeurope)
#   TF_STATE_STORAGE_ACCOUNT  (default: sttfstateavnm<8-char-sub-hash>)
#   TF_STATE_CONTAINER        (default: tfstate)
# ------------------------------------------------------------------

SUBSCRIPTION_ID="$(az account show --query id --output tsv)"
SUB_HASH="$(printf '%s' "${SUBSCRIPTION_ID}" | tr -d '-' | tr '[:upper:]' '[:lower:]' | cut -c1-8)"

RESOURCE_GROUP="${TF_STATE_RESOURCE_GROUP:-rg-tfstate}"
LOCATION="${TF_STATE_LOCATION:-westeurope}"
STORAGE_ACCOUNT_NAME="${TF_STATE_STORAGE_ACCOUNT:-sttfstateavnm${SUB_HASH}}"
SKU="Standard_LRS"
CONTAINER_NAME="${TF_STATE_CONTAINER:-tfstate}"
RETENTION_DAYS=30

# 1. Resource group
echo "==> Creating resource group '${RESOURCE_GROUP}' (${LOCATION})..."
az group create \
  --name "${RESOURCE_GROUP}" \
  --location "${LOCATION}" \
  --output none

# 2. Storage account (reused if it already exists in this resource group)
echo "==> Checking storage account '${STORAGE_ACCOUNT_NAME}'..."
if az storage account show \
     --name "${STORAGE_ACCOUNT_NAME}" \
     --resource-group "${RESOURCE_GROUP}" &>/dev/null; then
  echo "    Already exists in ${RESOURCE_GROUP}. Reusing it."
else
  AVAILABLE="$(az storage account check-name \
    --name "${STORAGE_ACCOUNT_NAME}" \
    --query nameAvailable \
    --output tsv)"

  if [[ "${AVAILABLE}" != "true" ]]; then
    echo "    ERROR: the name '${STORAGE_ACCOUNT_NAME}' is already taken in Azure." >&2
    echo "    Override it with: TF_STATE_STORAGE_ACCOUNT=<unique-name> ./scripts/bootstrap-backend.sh" >&2
    exit 1
  fi

  echo "    Creating storage account..."
  az storage account create \
    --name "${STORAGE_ACCOUNT_NAME}" \
    --resource-group "${RESOURCE_GROUP}" \
    --location "${LOCATION}" \
    --sku "${SKU}" \
    --min-tls-version TLS1_2 \
    --https-only true \
    --allow-blob-public-access false \
    --allow-shared-key-access false \
    --output none
fi

# 3. Blob versioning and soft delete
echo "==> Enabling versioning and soft delete (${RETENTION_DAYS} days)..."
az storage account blob-service-properties update \
  --account-name "${STORAGE_ACCOUNT_NAME}" \
  --resource-group "${RESOURCE_GROUP}" \
  --enable-versioning true \
  --enable-delete-retention true \
  --delete-retention-days "${RETENTION_DAYS}" \
  --output none

# 4. Data-plane role for the signed-in principal (required for Entra ID access)
echo "==> Checking 'Storage Blob Data Contributor' assignment..."
STORAGE_ACCOUNT_ID="$(az storage account show \
  --name "${STORAGE_ACCOUNT_NAME}" \
  --resource-group "${RESOURCE_GROUP}" \
  --query id \
  --output tsv)"

if USER_ID="$(az ad signed-in-user show --query id --output tsv 2>/dev/null)" && [[ -n "${USER_ID}" ]]; then
  EXISTING_ROLE="$(az role assignment list \
    --assignee "${USER_ID}" \
    --role "Storage Blob Data Contributor" \
    --scope "${STORAGE_ACCOUNT_ID}" \
    --query "length(@)" \
    --output tsv)"

  if [[ "${EXISTING_ROLE}" == "0" ]]; then
    az role assignment create \
      --assignee-object-id "${USER_ID}" \
      --assignee-principal-type User \
      --role "Storage Blob Data Contributor" \
      --scope "${STORAGE_ACCOUNT_ID}" \
      --output none
    echo "    Role assigned. Waiting 60 s for RBAC propagation..."
    sleep 60
  else
    echo "    Role already assigned. Skipping propagation wait."
  fi
else
  echo "    Non-user principal detected; assuming data-plane RBAC is pre-assigned."
fi

# 5. State container
echo "==> Ensuring container '${CONTAINER_NAME}' exists..."
az storage container create \
  --name "${CONTAINER_NAME}" \
  --account-name "${STORAGE_ACCOUNT_NAME}" \
  --auth-mode login \
  --output none

echo ""
echo "Backend ready. Suggested config/backend.hcl:"
echo "  resource_group_name  = \"${RESOURCE_GROUP}\""
echo "  storage_account_name = \"${STORAGE_ACCOUNT_NAME}\""
echo "  container_name       = \"${CONTAINER_NAME}\""
echo "  use_azuread_auth     = true"
echo "  subscription_id      = \"${SUBSCRIPTION_ID}\""

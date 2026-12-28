#!/usr/bin/env bash
# Terraform wrapper for the project stacks.
# Usage:   ./scripts/tf.sh <stack> <command> [args...]
# Example: ./scripts/tf.sh 10-hub plan
#          ./scripts/tf.sh 40-avnm apply -auto-approve
#          ./scripts/tf.sh 10-hub init -backend=false
set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 <stack> <command> [extra args...]" >&2
  echo "Example: $0 10-hub plan" >&2
  exit 1
fi

STACK="$1"
COMMAND="$2"
shift 2

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STACK_DIR="${ROOT_DIR}/stacks/${STACK}"

if [[ ! -d "${STACK_DIR}" ]]; then
  shopt -s nullglob
  STACK_PATHS=("${ROOT_DIR}"/stacks/*/)
  STACK_NAMES=("${STACK_PATHS[@]%/}")
  STACK_NAMES=("${STACK_NAMES[@]##*/}")
  echo "Error: stack '${STACK}' does not exist." >&2
  echo "Available stacks: ${STACK_NAMES[*]}" >&2
  exit 1
fi

cd "${STACK_DIR}"

CONFIG_DIR="${ROOT_DIR}/config"
BACKEND_HCL="${CONFIG_DIR}/backend.hcl"
COMMON_VARS="${CONFIG_DIR}/common.tfvars"
BACKEND_KEY="${TF_STATE_KEY_PREFIX:-hubspoke}/${STACK}.tfstate"

case "${COMMAND}" in
  init)
    if [[ " $* " == *" -backend=false "* ]]; then
      echo ">> terraform init on ${STACK} (backend disabled)"
      terraform init "$@"
    else
      if [[ ! -f "${BACKEND_HCL}" ]]; then
        echo "Error: missing ${BACKEND_HCL}. Copy config/backend.hcl.example first." >&2
        exit 1
      fi
      echo ">> terraform init on ${STACK} (key=${BACKEND_KEY})"
      terraform init \
        -backend-config="${BACKEND_HCL}" \
        -backend-config="key=${BACKEND_KEY}" \
        "$@"
    fi
    ;;
  plan|apply|destroy|console|import|refresh)
    if [[ ! -f "${COMMON_VARS}" ]]; then
      echo "Error: missing ${COMMON_VARS}. Copy config/common.tfvars.example first." >&2
      exit 1
    fi
    VAR_ARGS=(-var-file="${COMMON_VARS}")
    if [[ ! -f "${STACK_DIR}/terraform.tfvars" && -f "${STACK_DIR}/terraform.tfvars.example" ]]; then
      echo ">> terraform ${COMMAND} on ${STACK} (using defaults from terraform.tfvars.example)"
      VAR_ARGS+=(-var-file="${STACK_DIR}/terraform.tfvars.example")
    else
      echo ">> terraform ${COMMAND} on ${STACK}"
    fi
    terraform "${COMMAND}" "${VAR_ARGS[@]}" "$@"
    ;;
  *)
    terraform "${COMMAND}" "$@"
    ;;
esac

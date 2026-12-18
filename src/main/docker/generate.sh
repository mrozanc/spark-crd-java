#!/usr/bin/env bash
set -euo pipefail

# Copyright 2020 The Kubernetes Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# This script orchestrates the code generation procedure. It is executed inside a crdgen
# container in order to minimize the environment dependencies on the host, being Docker only.

CRD_URLS=()
OUTPUT_DIR=${OUTPUT_DIR:-}
KUBERNETES_CRD_GROUP_PREFIX=${KUBERNETES_CRD_GROUP_PREFIX:-}
PACKAGE_NAME=${PACKAGE_NAME:-}
CLUSTER_NAME=${CLUSTER_NAME:-"crd-model-gen"}
APPLY_ARGS=()
KIND_NODE_IMAGE=${KIND_NODE_IMAGE:-}
HOST_UID=${HOST_UID:-}
HOST_GID=${HOST_GID:-}

print_usage() {
  echo "Usage: generate Java model classes from CRDs" >& 2
  echo " -n: the prefix of the target CRD's api group to generate." >& 2
  echo " -p: the base package name of the generated java project. " >& 2
  echo " -o: output directory of the generated java project. " >& 2
  echo " -u: url location of the YAML manifest to install CRDs to a Kubernetes cluster. " >& 2
  echo " -a: arguments to pass to kubectl when the CRDs are applied. " >& 2
  echo " -c: cluster name of kind. " >& 2
}

while getopts 'u:n:p:o:c:a:' flag; do
  case "${flag}" in
    u) CRD_URLS+=("${OPTARG}") ;;
    n) KUBERNETES_CRD_GROUP_PREFIX="${OPTARG}" ;;
    p) PACKAGE_NAME="${OPTARG}" ;;
    o) OUTPUT_DIR="${OPTARG}" ;;
    c) CLUSTER_NAME="${OPTARG}" ;;
    a) read -r -a APPLY_ARGS <<< "${OPTARG}" ;;
    *) print_usage
       exit 1 ;;
  esac
done

if ((${#CRD_URLS[@]} == 0)); then
  echo 'At least one CRD source must be provided with -u.' >&2
  print_usage
  exit 2
fi
if [[ -z "$OUTPUT_DIR" || -z "$PACKAGE_NAME" ]]; then
  echo 'Both an output directory (-o) and package name (-p) are required.' >&2
  print_usage
  exit 2
fi
if [[ -n "$HOST_UID" || -n "$HOST_GID" ]]; then
  if [[ ! "$HOST_UID" =~ ^[0-9]+$ || ! "$HOST_GID" =~ ^[0-9]+$ ]]; then
    echo 'Both HOST_UID and HOST_GID must be non-negative integers.' >&2
    exit 2
  fi
fi

CLUSTER_CREATED=0
SWAGGER_FILE=$(mktemp)
cleanup_cluster() {
  status=$?
  if [[ "${CLUSTER_CREATED}" == 1 ]]; then
    kind delete cluster --name "${CLUSTER_NAME}" >/dev/null 2>&1 || true
  fi
  if ! rm -f -- "$SWAGGER_FILE"; then
    [[ "$status" -ne 0 ]] || status=1
  fi
  if [[ -n "$HOST_UID" && -d "$OUTPUT_DIR" ]]; then
    if ! chown -R "$HOST_UID:$HOST_GID" "$OUTPUT_DIR"; then
      echo "Failed to restore ownership of $OUTPUT_DIR to $HOST_UID:$HOST_GID." >&2
      [[ "$status" -ne 0 ]] || status=1
    fi
  fi
  exit "$status"
}
trap cleanup_cluster EXIT

# create a KinD cluster on the host
KIND_CREATE_ARGS=()
if [[ -n "${KIND_NODE_IMAGE}" ]]; then
  KIND_CREATE_ARGS+=(--image "${KIND_NODE_IMAGE}")
fi
kind create cluster --name "${CLUSTER_NAME}" "${KIND_CREATE_ARGS[@]}"
CLUSTER_CREATED=1

# install CRDs to the KinD cluster and dump the swagger spec
for url in "${CRD_URLS[@]}"; do
  kubectl create "${APPLY_ARGS[@]}" -f "$url"
done

sleep 5
kubectl get --raw="/openapi/v2" > "$SWAGGER_FILE"

echo "Verifying CRD installation.."
CRD_NAMES=$(kubectl get crd -o name)
while IFS= read -r crd_name; do
  [[ -n "$crd_name" ]] || continue
  if [[ $(kubectl get "$crd_name" -o jsonpath='{.status.conditions[?(@.type=="NonStructuralSchema")].status}') == "True" ]]; then
    echo "$crd_name failed publishing openapi schema because it's attached non-structural-schema condition." >&2
    exit 1
  fi
  if [[ $(kubectl get "$crd_name" -o jsonpath='{.spec.preserveUnknownFields}') == "true" ]]; then
    echo "$crd_name failed publishing openapi schema because it explicitly disabled unknown fields pruning." >&2
    exit 1
  fi
  echo "$crd_name successfully installed"
done <<< "$CRD_NAMES"

# destroy the KinD cluster
kind delete cluster --name "${CLUSTER_NAME}"
CLUSTER_CREATED=0

# execute the generation script
bash java-crd-cmd.sh -n "${KUBERNETES_CRD_GROUP_PREFIX}" -p "${PACKAGE_NAME}" -l 2 -o "${OUTPUT_DIR}/gen" < "$SWAGGER_FILE"

# only keep the model classes
mkdir -p "${OUTPUT_DIR}/src/main/java/${PACKAGE_NAME//.//}"
cp -r "${OUTPUT_DIR}/gen/src/main/java/${PACKAGE_NAME//.//}/models" "${OUTPUT_DIR}/src/main/java/${PACKAGE_NAME//.//}"
rm -f "${OUTPUT_DIR}/src/main/java/${PACKAGE_NAME//.//}/models/AbstractOpenApiSchema.java" # probably caused by https://github.com/OpenAPITools/openapi-generator/issues/16257
rm -rf "${OUTPUT_DIR}/gen"

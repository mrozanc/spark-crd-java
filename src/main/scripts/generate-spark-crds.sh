#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
PROJECT_ROOT=$(cd "$SCRIPT_DIR/../../.." && pwd -P)
SPARK_OPERATOR_VERSION=${1:-}
OUTPUT_DIR=${2:-"$PROJECT_ROOT/target/generated-sources/spark-operator"}

if [[ -z "$SPARK_OPERATOR_VERSION" ]]; then
  printf 'Usage: %s <Spark Operator version> [output directory]\n' "$(basename "$0")" >&2
  exit 2
fi

if ! command -v git >/dev/null 2>&1; then
  printf 'Git is required but was not found in PATH.\n' >&2
  exit 127
fi

OUTPUT_PARENT=$(dirname "$OUTPUT_DIR")
OUTPUT_NAME=$(basename "$OUTPUT_DIR")
mkdir -p -- "$OUTPUT_PARENT"
OUTPUT_PARENT=$(cd "$OUTPUT_PARENT" && pwd -P)
OUTPUT_DIR="$OUTPUT_PARENT/$OUTPUT_NAME"

WORK_DIR=$(mktemp -d)
STAGING_DIR=$(mktemp -d "$OUTPUT_PARENT/.spark-operator-crd-generation.XXXXXX")
OUTPUT_REPLACED=0

cleanup() {
  status=$?
  if [[ -d "$STAGING_DIR/previous" ]]; then
    if ((OUTPUT_REPLACED)); then
      rm -rf -- "$STAGING_DIR/previous"
    else
      if [[ -e "$OUTPUT_DIR" ]]; then rm -rf -- "$OUTPUT_DIR"; fi
      mv -- "$STAGING_DIR/previous" "$OUTPUT_DIR" || status=1
    fi
  fi
  rm -rf -- "$WORK_DIR" "$STAGING_DIR"
  exit "$status"
}
trap cleanup EXIT

git clone --depth 1 --single-branch --branch "v$SPARK_OPERATOR_VERSION" \
  https://github.com/kubeflow/spark-operator.git "$WORK_DIR/spark-operator"

CRD_DIRECTORY="$WORK_DIR/spark-operator/config/crd/bases"
if [[ ! -d "$CRD_DIRECTORY" ]]; then
  printf 'Spark Operator CRD directory was not found: %s\n' "$CRD_DIRECTORY" >&2
  exit 1
fi

CRD_LIST="$WORK_DIR/crd-files.list"
find "$CRD_DIRECTORY" -type f \( -name '*.yaml' -o -name '*.yml' \) -print0 > "$CRD_LIST"
CRD_FILES=()
mapfile -d '' -t CRD_FILES < "$CRD_LIST"
if ((${#CRD_FILES[@]} == 0)); then
  printf 'No CRD YAML files were found in %s.\n' "$CRD_DIRECTORY" >&2
  exit 1
fi

GENERATOR_OUTPUT="$STAGING_DIR/generator-output"
GENERATOR_ARGS=(-p io.kubernetes.client.spark -n io.k8s.sparkoperator -o "$GENERATOR_OUTPUT")
for crd_file in "${CRD_FILES[@]}"; do
  GENERATOR_ARGS+=(-u "$crd_file")
done
"$SCRIPT_DIR/generate-crd.sh" "${GENERATOR_ARGS[@]}"

MODEL_DIRECTORY="$GENERATOR_OUTPUT/src/main/java/io/kubernetes/client/spark/models"
if [[ ! -d "$MODEL_DIRECTORY" ]] || ! find "$MODEL_DIRECTORY" -type f -name '*.java' -print -quit | grep -q .; then
  printf 'CRD generation did not produce Java model sources.\n' >&2
  exit 1
fi

CANDIDATE_DIRECTORY="$STAGING_DIR/install"
MODEL_TARGET="$CANDIDATE_DIRECTORY/src/main/java/io/kubernetes/client/spark/models"
mkdir -p -- "$MODEL_TARGET"
cp -R -- "$MODEL_DIRECTORY/." "$MODEL_TARGET/"

if [[ -e "$OUTPUT_DIR" ]]; then
  if [[ ! -d "$OUTPUT_DIR" ]]; then
    printf 'Generated source output exists but is not a directory: %s\n' "$OUTPUT_DIR" >&2
    exit 1
  fi
  mv -- "$OUTPUT_DIR" "$STAGING_DIR/previous"
fi
mv -- "$CANDIDATE_DIRECTORY" "$OUTPUT_DIR"
OUTPUT_REPLACED=1

printf 'Generated Spark Operator models for v%s in %s\n' "$SPARK_OPERATOR_VERSION" "$OUTPUT_DIR"

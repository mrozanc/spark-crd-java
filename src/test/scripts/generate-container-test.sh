#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
PROJECT_ROOT=$(cd "$SCRIPT_DIR/../../.." && pwd -P)
SCRIPT="$PROJECT_ROOT/src/main/docker/generate.sh"
TEMP_DIR=$(mktemp -d)
trap 'rm -rf -- "$TEMP_DIR"' EXIT

mkdir -p "$TEMP_DIR/bin"
cat > "$TEMP_DIR/bin/kind" <<'MOCK_KIND'
#!/usr/bin/env bash
printf 'kind %s\n' "$*" >> "$COMMAND_LOG"
MOCK_KIND
cat > "$TEMP_DIR/bin/kubectl" <<'MOCK_KUBECTL'
#!/usr/bin/env bash
set -euo pipefail
printf 'kubectl %s\n' "$*" >> "$COMMAND_LOG"
if [[ ${1:-} == create ]]; then
  count=$(grep -c '^kubectl create ' "$COMMAND_LOG")
  [[ ${MOCK_KUBECTL_FAIL_CREATE:-0} != "$count" ]] || exit 23
elif [[ ${1:-} == get && ${2:-} == --raw=/openapi/v2 ]]; then
  printf '{"swagger":"2.0"}\n'
elif [[ ${1:-} == get && ${2:-} == crd && ${3:-} == -o ]]; then
  printf 'sparkapplications.sparkoperator.k8s.io\n'
fi
MOCK_KUBECTL
cat > "$TEMP_DIR/bin/sleep" <<'MOCK_SLEEP'
#!/usr/bin/env bash
exit 0
MOCK_SLEEP
cat > "$TEMP_DIR/java-crd-cmd.sh" <<'MOCK_GENERATOR'
#!/usr/bin/env bash
set -euo pipefail
printf 'generator %s\n' "$*" >> "$COMMAND_LOG"
output_dir=
previous=
for argument in "$@"; do
  if [[ $previous == -o ]]; then output_dir=$argument; fi
  previous=$argument
done
mkdir -p "$output_dir/src/main/java/io/kubernetes/client/spark/models"
printf 'package io.kubernetes.client.spark.models;\n' > "$output_dir/src/main/java/io/kubernetes/client/spark/models/Generated.java"
MOCK_GENERATOR
chmod +x "$TEMP_DIR/bin/kind" "$TEMP_DIR/bin/kubectl" "$TEMP_DIR/bin/sleep"

export PATH="$TEMP_DIR/bin:$PATH"
export COMMAND_LOG="$TEMP_DIR/commands.log"
OUTPUT_DIR="$TEMP_DIR/generated output"
touch "$TEMP_DIR/one.yaml" "$TEMP_DIR/two.yaml"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

(
  cd "$TEMP_DIR"
  bash "$SCRIPT" -u "$TEMP_DIR/one.yaml" -u "$TEMP_DIR/two.yaml" -n io.kubernetes.sparkoperator -p io.kubernetes.client.spark -o "$OUTPUT_DIR" -a --validate=false
)
[[ $(grep -c '^kubectl create ' "$COMMAND_LOG") == 2 ]] || fail 'both CRD manifests were not applied'
grep -Fq "$TEMP_DIR/one.yaml" "$COMMAND_LOG" || fail 'first CRD manifest was not applied'
grep -Fq "$TEMP_DIR/two.yaml" "$COMMAND_LOG" || fail 'second CRD manifest was not applied'
[[ -f "$OUTPUT_DIR/src/main/java/io/kubernetes/client/spark/models/Generated.java" ]] || fail 'generated model was not copied to the output'
grep -Fq 'kind delete cluster --name crd-model-gen' "$COMMAND_LOG" || fail 'KinD cluster was not cleaned up after success'

: > "$COMMAND_LOG"
export MOCK_KUBECTL_FAIL_CREATE=2
if (
  cd "$TEMP_DIR"
  bash "$SCRIPT" -u "$TEMP_DIR/one.yaml" -u "$TEMP_DIR/two.yaml" -n io.kubernetes.sparkoperator -p io.kubernetes.client.spark -o "$OUTPUT_DIR" -a --validate=false
); then
  fail 'kubectl failure was not propagated'
fi
grep -Fq 'kind delete cluster --name crd-model-gen' "$COMMAND_LOG" || fail 'KinD cluster was not cleaned up after failure'
if grep -Fq 'generator ' "$COMMAND_LOG"; then fail 'generation continued after CRD installation failed'; fi

printf 'generate-container tests passed\n'

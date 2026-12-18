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
[[ ${MOCK_GENERATOR_FAIL:-0} != 1 ]] || exit 19
MOCK_GENERATOR
cat > "$TEMP_DIR/bin/chown" <<'MOCK_CHOWN'
#!/usr/bin/env bash
set -euo pipefail
printf 'chown %s\n' "$*" >> "$COMMAND_LOG"
[[ ${MOCK_CHOWN_FAIL:-0} != 1 ]] || exit 29
if [[ ${MOCK_REAL_CHOWN:-0} == 1 ]]; then exec /bin/chown "$@"; fi
MOCK_CHOWN
chmod +x "$TEMP_DIR/bin/kind" "$TEMP_DIR/bin/kubectl" "$TEMP_DIR/bin/sleep"
chmod +x "$TEMP_DIR/bin/chown"

export PATH="$TEMP_DIR/bin:$PATH"
export COMMAND_LOG="$TEMP_DIR/commands.log"
export HOST_UID=1234
export HOST_GID=5678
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
grep -Fq "chown -R 1234:5678 $OUTPUT_DIR" "$COMMAND_LOG" || fail 'generated output ownership was not handed back to the host user'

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
grep -Fq "chown -R 1234:5678 $OUTPUT_DIR" "$COMMAND_LOG" || fail 'output ownership was not restored after CRD installation failed'
unset MOCK_KUBECTL_FAIL_CREATE

: > "$COMMAND_LOG"
export MOCK_GENERATOR_FAIL=1
if (
  cd "$TEMP_DIR"
  bash "$SCRIPT" -u "$TEMP_DIR/one.yaml" -u "$TEMP_DIR/two.yaml" -n io.kubernetes.sparkoperator -p io.kubernetes.client.spark -o "$OUTPUT_DIR" -a --validate=false
); then
  fail 'generator failure was not propagated'
else
  status=$?
fi
[[ "$status" == 19 ]] || fail "generator exit status was not preserved (got $status)"
grep -Fq "chown -R 1234:5678 $OUTPUT_DIR" "$COMMAND_LOG" || fail 'output ownership was not restored after generator failure'
unset MOCK_GENERATOR_FAIL

: > "$COMMAND_LOG"
export MOCK_CHOWN_FAIL=1
if (
  cd "$TEMP_DIR"
  bash "$SCRIPT" -u "$TEMP_DIR/one.yaml" -u "$TEMP_DIR/two.yaml" -n io.kubernetes.sparkoperator -p io.kubernetes.client.spark -o "$OUTPUT_DIR" -a --validate=false
); then
  fail 'ownership handoff failure was not propagated'
fi
export MOCK_GENERATOR_FAIL=1
if (
  cd "$TEMP_DIR"
  bash "$SCRIPT" -u "$TEMP_DIR/one.yaml" -p io.kubernetes.client.spark -o "$OUTPUT_DIR"
); then
  fail 'combined generator and ownership failures were not propagated'
else
  status=$?
fi
[[ "$status" == 19 ]] || fail "ownership failure replaced the generator exit status (got $status)"
unset MOCK_GENERATOR_FAIL
unset MOCK_CHOWN_FAIL

: > "$COMMAND_LOG"
(
  unset HOST_UID HOST_GID
  cd "$TEMP_DIR"
  bash "$SCRIPT" -u "$TEMP_DIR/one.yaml" -u "$TEMP_DIR/two.yaml" -n io.kubernetes.sparkoperator -p io.kubernetes.client.spark -o "$OUTPUT_DIR" -a --validate=false
)
if grep -q '^chown ' "$COMMAND_LOG"; then fail 'standalone generation attempted ownership handoff without host IDs'; fi

if (
  unset HOST_GID
  cd "$TEMP_DIR"
  bash "$SCRIPT" -u "$TEMP_DIR/one.yaml" -p io.kubernetes.client.spark -o "$OUTPUT_DIR"
); then
  fail 'incomplete host ownership IDs were accepted'
fi

if [[ ${TEST_REAL_CHOWN:-0} == 1 ]]; then
  export MOCK_REAL_CHOWN=1
  REAL_OUTPUT_DIR="$TEMP_DIR/real ownership output"
  (
    cd "$TEMP_DIR"
    bash "$SCRIPT" -u "$TEMP_DIR/one.yaml" -p io.kubernetes.client.spark -o "$REAL_OUTPUT_DIR"
  )
  MODEL="$REAL_OUTPUT_DIR/src/main/java/io/kubernetes/client/spark/models/Generated.java"
  [[ $(stat -c '%u:%g' "$MODEL") == 1234:5678 ]] || fail 'generated model has the wrong ownership'
  [[ $(stat -c '%u:%g' "$REAL_OUTPUT_DIR/src/main/java") == 1234:5678 ]] || fail 'generated directory has the wrong ownership'

  export MOCK_GENERATOR_FAIL=1
  if (
    cd "$TEMP_DIR"
    bash "$SCRIPT" -u "$TEMP_DIR/one.yaml" -p io.kubernetes.client.spark -o "$REAL_OUTPUT_DIR"
  ); then
    fail 'real ownership test did not propagate generator failure'
  fi
  PARTIAL_MODEL="$REAL_OUTPUT_DIR/gen/src/main/java/io/kubernetes/client/spark/models/Generated.java"
  [[ $(stat -c '%u:%g' "$PARTIAL_MODEL") == 1234:5678 ]] || fail 'partial output has the wrong ownership'
  unset MOCK_REAL_CHOWN MOCK_GENERATOR_FAIL
fi

printf 'generate-container tests passed\n'

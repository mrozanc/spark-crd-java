#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
PROJECT_ROOT=$(cd "$SCRIPT_DIR/../../.." && pwd -P)
SCRIPT="$PROJECT_ROOT/src/main/scripts/generate-spark-crds.sh"
TEMP_DIR=$(mktemp -d)
trap 'rm -rf -- "$TEMP_DIR"' EXIT

mkdir -p "$TEMP_DIR/bin"
cat > "$TEMP_DIR/bin/git" <<'MOCK_GIT'
#!/usr/bin/env bash
set -euo pipefail
[[ ${1:-} == clone ]] || exit 2
destination=${@: -1}
printf '%s\n' "$*" >> "$GIT_LOG"
printf '%s\n' "$destination" >> "$GIT_DESTINATIONS"
[[ ${MOCK_GIT_MODE:-} != fail ]] || exit 1
mkdir -p "$destination/config/crd/bases"
if [[ ${MOCK_GIT_MODE:-} != empty ]]; then
  printf 'kind: CustomResourceDefinition\n' > "$destination/config/crd/bases/one.yaml"
  printf 'kind: CustomResourceDefinition\n' > "$destination/config/crd/bases/two.yml"
fi
MOCK_GIT
cat > "$TEMP_DIR/bin/docker" <<'MOCK_DOCKER'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$DOCKER_LOG"
if [[ ${1:-} == image && ${2:-} == inspect ]]; then
  [[ ${MOCK_DOCKER_MODE:-} != build ]]
  exit $?
fi
if [[ ${1:-} == run ]]; then
  [[ ${MOCK_DOCKER_MODE:-} != fail ]] || exit 7
  output_dir=
  input_count=0
  in_generator=0
  previous=
  for argument in "$@"; do
    if [[ $previous == -o ]]; then output_dir=$argument; fi
    if [[ $previous == -u && $in_generator == 1 ]]; then
      [[ -r $argument ]] || exit 8
      input_count=$((input_count + 1))
    fi
    [[ $argument != /generate.sh ]] || in_generator=1
    previous=$argument
  done
  printf '%s\n' "$input_count" > "$DOCKER_INPUT_COUNT"
  [[ -n $output_dir ]] || exit 9
  model_dir="$output_dir/src/main/java/io/kubernetes/client/spark/models"
  mkdir -p "$model_dir"
  printf 'package io.kubernetes.client.spark.models;\n' > "$model_dir/Generated.java"
fi
MOCK_DOCKER
chmod +x "$TEMP_DIR/bin/git" "$TEMP_DIR/bin/docker"

export PATH="$TEMP_DIR/bin:$PATH"
export GIT_LOG="$TEMP_DIR/git.log"
export GIT_DESTINATIONS="$TEMP_DIR/git-destinations.log"
export DOCKER_LOG="$TEMP_DIR/docker.log"
export DOCKER_INPUT_COUNT="$TEMP_DIR/docker-input-count"
OUTPUT_DIR="$TEMP_DIR/output with spaces"
export MOCK_DOCKER_MODE=build

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_checkouts_cleaned() {
  while IFS= read -r destination; do
    [[ ! -e $destination ]] || fail "temporary checkout remains: $destination"
  done < "$GIT_DESTINATIONS"
}

"$SCRIPT" 2.6.1 "$OUTPUT_DIR"
grep -Fq -- '--branch v2.6.1' "$GIT_LOG" || fail 'the configured Spark Operator tag was not checked out'
[[ $(<"$DOCKER_INPUT_COUNT") == 2 ]] || fail 'both CRD manifests were not forwarded to the generator'
grep -Fq -- "-e HOST_UID=$(id -u)" "$DOCKER_LOG" || fail 'the host UID was not passed to the generator container'
grep -Fq -- "-e HOST_GID=$(id -g)" "$DOCKER_LOG" || fail 'the host GID was not passed to the generator container'
[[ -f "$OUTPUT_DIR/src/main/java/io/kubernetes/client/spark/models/Generated.java" ]] || fail 'generated models were not installed'
grep -Fq -- "$PROJECT_ROOT/src/main/docker" "$DOCKER_LOG" || fail 'Docker build used the wrong context'
assert_checkouts_cleaned
unset MOCK_DOCKER_MODE

mkdir -p "$OUTPUT_DIR/src/main/java/io/kubernetes/client/spark/models"
printf 'sentinel\n' > "$OUTPUT_DIR/src/main/java/io/kubernetes/client/spark/models/Sentinel.java"
export MOCK_DOCKER_MODE=fail
if "$SCRIPT" 2.6.1 "$OUTPUT_DIR"; then fail 'generator failure was not propagated'; fi
[[ -f "$OUTPUT_DIR/src/main/java/io/kubernetes/client/spark/models/Sentinel.java" ]] || fail 'failed generation replaced existing output'
assert_checkouts_cleaned
unset MOCK_DOCKER_MODE

export MOCK_GIT_MODE=empty
if "$SCRIPT" 2.6.1 "$OUTPUT_DIR"; then fail 'an empty CRD checkout was accepted'; fi
[[ -f "$OUTPUT_DIR/src/main/java/io/kubernetes/client/spark/models/Sentinel.java" ]] || fail 'empty checkout changed existing output'
assert_checkouts_cleaned

export MOCK_GIT_MODE=fail
if "$SCRIPT" 2.6.1 "$OUTPUT_DIR"; then fail 'checkout failure was not propagated'; fi
assert_checkouts_cleaned

printf 'generate-spark-crds tests passed\n'

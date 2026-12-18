#!/usr/bin/env bash
set -euo pipefail

IMAGE_NAME=crd-model-gen
IMAGE_TAG=local
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
DOCKER_DIR=$(cd "$SCRIPT_DIR/../docker" && pwd -P)
PACKAGE_NAME=
OUTPUT_DIR=./crd-gen
CRD_GROUP_PREFIX=
CRD_SOURCES=()

print_usage() {
  cat <<'USAGE'
Usage: generate-crd.sh -u <CRD file or URL>... -p <Java package> [-n <CRD group prefix>] [-o <output directory>]

Options:
  -u  Local CRD YAML file or HTTP(S) URL; may be supplied multiple times
  -n  CRD API group prefix in reverse-DNS order (optional)
  -p  Base Java package name for generated classes (required)
  -o  Output directory (default: ./crd-gen)
  -h  Show this help
USAGE
}

while getopts ':u:n:p:o:h' flag; do
  case "$flag" in
    u) CRD_SOURCES+=("$OPTARG") ;;
    n) CRD_GROUP_PREFIX=$OPTARG ;;
    p) PACKAGE_NAME=$OPTARG ;;
    o) OUTPUT_DIR=$OPTARG ;;
    h)
      print_usage
      exit 0
      ;;
    :)
      printf 'Option -%s requires an argument.\n' "$OPTARG" >&2
      print_usage >&2
      exit 2
      ;;
    \?)
      printf 'Unknown option: -%s\n' "$OPTARG" >&2
      print_usage >&2
      exit 2
      ;;
  esac
done
shift "$((OPTIND - 1))"

if (($# > 0)); then
  printf 'Unexpected argument: %s\n' "$1" >&2
  print_usage >&2
  exit 2
fi

if ((${#CRD_SOURCES[@]} == 0)); then
  printf 'At least one CRD source must be provided with -u.\n' >&2
  print_usage >&2
  exit 2
fi

if [[ -z "$PACKAGE_NAME" ]]; then
  printf 'A Java package name is required with -p.\n' >&2
  print_usage >&2
  exit 2
fi

if ! command -v docker >/dev/null 2>&1; then
  printf 'Docker is required but was not found in PATH.\n' >&2
  exit 127
fi

SOURCE_ARGS=()
HOST_UID=$(id -u)
HOST_GID=$(id -g)
DOCKER_ARGS=(
  run --rm
  -v /var/run/docker.sock:/var/run/docker.sock
  --network host
  -e "HOST_UID=$HOST_UID"
  -e "HOST_GID=$HOST_GID"
  -v "$DOCKER_DIR/generate.sh:/generate.sh:ro"
  -e KIND_NODE_IMAGE=kindest/node:v1.25.0
)
TEMP_DIR=$(mktemp -d)
trap 'rm -rf -- "$TEMP_DIR"' EXIT
source_index=0
for source in "${CRD_SOURCES[@]}"; do
  if [[ "$source" =~ ^https?:// ]]; then
    SOURCE_ARGS+=(-u "$source")
  elif [[ -f "$source" && -r "$source" ]]; then
    source_path=$(realpath -e -- "$source")
    source_index=$((source_index + 1))
    sanitized_path="$TEMP_DIR/crd-$source_index.yaml"
    awk '
      function indent(line, first_non_space) {
        first_non_space = match(line, /[^ ]/)
        return first_non_space == 0 ? length(line) : first_non_space - 1
      }
      {
        if (dropping_validation) {
          if ($0 ~ /^[ ]*$/) next
          current_indent = indent($0)
          if (current_indent > validation_indent) next
          if (current_indent == validation_indent && $0 ~ /^[ ]*-/) next
          dropping_validation = 0
        }
        if ($0 ~ /^[ ]*x-kubernetes-validations:[[:space:]]*$/) {
          validation_indent = indent($0)
          dropping_validation = 1
          next
        }
        print
      }
    ' "$source_path" > "$sanitized_path"
    DOCKER_ARGS+=(-v "$sanitized_path:$sanitized_path:ro")
    SOURCE_ARGS+=(-u "$sanitized_path")
  else
    printf 'CRD source is neither an HTTP(S) URL nor a readable local file: %s\n' "$source" >&2
    exit 2
  fi
done

if ! docker image inspect "$IMAGE_NAME:$IMAGE_TAG" >/dev/null 2>&1; then
  docker build \
    --tag "$IMAGE_NAME:$IMAGE_TAG" \
    --file "$DOCKER_DIR/Dockerfile" \
    "$DOCKER_DIR"
fi

mkdir -p -- "$OUTPUT_DIR"
OUTPUT_PATH=$(cd -- "$OUTPUT_DIR" && pwd -P)
DOCKER_ARGS+=(-v "$OUTPUT_PATH:$OUTPUT_PATH")

GENERATOR_ARGS=("${SOURCE_ARGS[@]}" -p "$PACKAGE_NAME" -o "$OUTPUT_PATH" -a --validate=false)
if [[ -n "$CRD_GROUP_PREFIX" ]]; then
  GENERATOR_ARGS+=(-n "$CRD_GROUP_PREFIX")
fi

docker "${DOCKER_ARGS[@]}" "$IMAGE_NAME:$IMAGE_TAG" bash /generate.sh "${GENERATOR_ARGS[@]}"
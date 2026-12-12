#!/usr/bin/env bash
set -euo pipefail

# Optional local fallbacks. Uncomment and edit these for a project without a
# complete .env. The selected env file is loaded after this block.
# DEFAULT_APP_NAME=example-image
# DEFAULT_CONTEXT=.
DEFAULT_DOCKERFILE=${DEFAULT_DOCKERFILE:-dockerfiles/cryptotracker.Dockerfile}
# API_DIR=backend
# WUI_DIR=frontend
# COMPONENT_DIRS=(backend frontend)
# PACKAGE_FILE=package.json
# VERSION_PREFIX=v
# DEFAULT_USERNAME=example-user
# DEFAULT_REGISTRY=docker.io
# DEFAULT_MIRROR_DOMAIN=registry.example.org
# LATEST_TAG=latest
# DEFAULT_PUSH_TAGS=latest
# DEFAULT_BUILD_ENV=.env
# DEFAULT_BUILDER=podman
# DEFAULT_MODE=build-and-push
# HASH_LENGTH=12
# TAG_PATTERN='^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$'
# STABLE_VERSION_PATTERN='^[0-9]+\.[0-9]+\.[0-9]+$'
# OCI_LABEL_PREFIX=org.opencontainers.image
# OCI_DATE_FORMAT='+%Y-%m-%dT%H:%M:%SZ'
# INSPECT_FORMAT='{{.Id}} {{index .Config.Labels "org.opencontainers.image.revision"}} {{index .Config.Labels "org.opencontainers.image.version"}}'

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

usage() {
  printf 'Usage: %s [--build-only|--push-only|--build-and-push|--verify-only] [--version TAG] [BUILD_ENV] [MIRROR_DOMAIN]\n' "$0"
  printf '       %s --default-image-name [BUILD_ENV]\n' "$0"
  printf 'A release requires --version TAG or BUILD_VERSION. The command-line value takes precedence.\n'
  printf 'Use - for BUILD_ENV to skip the env file. An empty mirror disables it.\n'
}

read_build_options() {
  local name_key=$1 requested_mode='' requested_version='' caller_dir=$PWD repo_dir
  local environment_version=${BUILD_VERSION:-}
  local -a positional=()
  shift
  while (( $# )); do
    case $1 in
      --build-only|--push-only|--build-and-push|--verify-only|--default-image-name)
        requested_mode=${1#--} ;;
      --version)
        [[ -n ${2:-} && $2 != -* ]] || fail '--version requires a release tag'
        requested_version=$2
        shift ;;
      --version=*)
        requested_version=${1#*=}
        [[ -n $requested_version ]] || fail '--version requires a release tag' ;;
      -h|--help) usage; exit 0 ;;
      --) shift; positional+=("$@"); break ;;
      -?*) usage >&2; exit 2 ;;
      *) positional+=("$1") ;;
    esac
    shift
  done
  set -- "${positional[@]}"
  if (( $# > 2 )); then
    usage >&2
    exit 2
  fi

  cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
  repo_dir=$(git rev-parse --show-toplevel 2>/dev/null) || repo_dir=$PWD
  config_file=${1:-${BUILD_ENV:-}}
  if [[ -z $config_file ]]; then
    config_file=${DEFAULT_BUILD_ENV:-.env}
    [[ $config_file == /* ]] || config_file="$repo_dir/$config_file"
    [[ -e $config_file ]] || config_file=-
  elif [[ $config_file != - && $config_file != /* ]]; then
    config_file="$caller_dir/$config_file"
  fi
  if [[ $config_file != - ]]; then
    [[ -f $config_file && -r $config_file ]] || fail "Build env file is missing or unreadable: $config_file"
    # The same .env holds application secrets and JSON5. Only source build settings.
    local build_keys='BUILD_[A-Z0-9_]+|BUILDER_BIN|DEFAULT_[A-Z0-9_]+|MIRROR_DOMAIN|PUSH_TAGS|HASH_LENGTH'
    build_keys+='|VERSION_PREFIX|LATEST_TAG|PACKAGE_FILE|COMPONENT_DIRS|API_DIR|WUI_DIR'
    build_keys+='|TAG_PATTERN|STABLE_VERSION_PATTERN|OCI_LABEL_PREFIX|OCI_DATE_FORMAT|INSPECT_FORMAT'
    # shellcheck disable=SC1090
    source <(grep -E "^[[:space:]]*(export[[:space:]]+)?($build_keys)=" "$config_file")
  fi
  export -n MIRROR_DOMAIN BUILD_DOMAIN
  publish_summary_fd=
  if [[ ${BUILD_COMPONENT_RELEASE:-} == 1 ]]; then
    publish_summary_fd=${BUILD_PUBLISH_SUMMARY_FD:-}
  fi

  default_name=${!name_key:-${DEFAULT_APP_NAME:-${PWD##*/}}}
  if [[ $requested_mode == default-image-name ]]; then
    printf '%s\n' "$default_name"
    exit 0
  fi
  mode=${requested_mode:-${BUILD_MODE:-${DEFAULT_MODE:-build-only}}}
  builder=${BUILDER_BIN:-${BUILD_BUILDER:-${DEFAULT_BUILDER:-podman}}}
  username=${BUILD_USERNAME:-${DEFAULT_USERNAME:-}}
  registry=${BUILD_REGISTRY:-${DEFAULT_REGISTRY:-}}
  mirror_domain=${2-${MIRROR_DOMAIN-${BUILD_DOMAIN-${DEFAULT_MIRROR_DOMAIN-}}}}
  mirror_args=()
  if (( $# == 2 )) || [[ -v MIRROR_DOMAIN || -v BUILD_DOMAIN || -v DEFAULT_MIRROR_DOMAIN ]]; then
    mirror_args=("$mirror_domain")
  fi
  push_tags=${PUSH_TAGS-${DEFAULT_PUSH_TAGS-}}
  build_version=${requested_version:-${environment_version:-${BUILD_VERSION:-}}}
  [[ -n $build_version ]] || fail 'Set BUILD_VERSION or pass --version TAG.'
  if [[ $mode == push-only || $mode == build-and-push ]]; then
    [[ -n $username && -n $registry ]] || fail 'Publishing requires BUILD_USERNAME and BUILD_REGISTRY or their script fallbacks.'
  fi

  # Standard Git tag and OCI label formats also work in an unconfigured copy.
  VERSION_PREFIX=${VERSION_PREFIX-v}
  HASH_LENGTH=${HASH_LENGTH:-12}
  LATEST_TAG=${LATEST_TAG:-latest}
  TAG_PATTERN=${TAG_PATTERN:-'^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$'}
  STABLE_VERSION_PATTERN=${STABLE_VERSION_PATTERN:-'^[0-9]+\.[0-9]+\.[0-9]+$'}
  OCI_LABEL_PREFIX=${OCI_LABEL_PREFIX:-org.opencontainers.image}
  OCI_DATE_FORMAT=${OCI_DATE_FORMAT:-'+%Y-%m-%dT%H:%M:%SZ'}
  if [[ -z ${INSPECT_FORMAT:-} ]]; then
    INSPECT_FORMAT="{{.Id}} {{index .Config.Labels \"$OCI_LABEL_PREFIX.revision\"}} {{index .Config.Labels \"$OCI_LABEL_PREFIX.version\"}}"
  fi

  if [[ $builder == */* && $builder != /* ]]; then
    if [[ $config_file == - ]]; then
      builder="$PWD/$builder"
    else
      builder="$repo_dir/$builder"
    fi
  fi
  command -v "$builder" >/dev/null || fail "Build command not found: $builder"
}

prepare_release() {
  local release_ref tag_sha tag
  local -a custom_tags
  [[ $build_version != "$LATEST_TAG" && $build_version =~ $TAG_PATTERN ]] ||
    fail "Invalid release version: $build_version"

  git_sha=$(git rev-parse --verify HEAD)
  release_ref="refs/tags/$build_version"
  if git show-ref --verify --quiet "$release_ref"; then
    tag_sha=$(git rev-parse --verify "$release_ref^{commit}")
    [[ $tag_sha == "$git_sha" ]] || fail "Release tag $build_version points to a different commit"
  fi
  build_hash=$(git rev-parse --short="$HASH_LENGTH" "$git_sha")
  commit_tag="$build_version-$build_hash"
  [[ $commit_tag =~ $TAG_PATTERN ]] || fail "Invalid commit tag: $commit_tag"

  read -r -a custom_tags <<< "$push_tags"
  for tag in "${custom_tags[@]}"; do
    [[ $tag =~ $TAG_PATTERN ]] || fail "Invalid push tag: $tag"
    if [[ $mode != build-only && $tag == "$LATEST_TAG" && ! ${build_version#"$VERSION_PREFIX"} =~ $STABLE_VERSION_PATTERN ]]; then
      fail "Publishing $LATEST_TAG requires a stable release version"
    fi
  done
  tags=("$commit_tag" "$build_version" "${custom_tags[@]}")
}

verified_image_id() {
  local image=$1 metadata image_id revision version
  metadata=$("$builder" image inspect --format "$INSPECT_FORMAT" "$image") || return
  read -r image_id revision version <<< "$metadata"
  [[ -n $image_id && $revision == "$git_sha" && $version == "$build_version" ]] ||
    fail "The local image $image does not match revision $git_sha and version $build_version"
  printf '%s\n' "$image_id"
}

start_publish_summary() {
  if [[ -n $publish_summary_fd ]]; then
    return 0
  fi

  # Children append confirmed pushes. A separate descriptor reads the report from the start.
  local report
  report=$(mktemp)
  exec {publish_summary_reader}<"$report" {publish_summary_fd}>>"$report"
  rm -f -- "$report"
  trap print_publish_summary EXIT
}

print_publish_summary() {
  local -a refs
  mapfile -t refs < <(LC_ALL=C sort -u <&"$publish_summary_reader")
  if (( ${#refs[@]} )); then
    printf '\nPublished image tags\n'
    printf '  %s\n' "${refs[@]}"
  else
    printf '\nNo image tags were published.\n'
  fi
}

record_publish_failure() {
  local status=$1 message=$2
  printf '%s (exit %d)\n' "$message" "$status" >&2
  if (( publish_status == 0 )); then
    publish_status=$status
  fi
}

release_image() {
  local phase=$1 app_name=$2 context=$3 dockerfile=$4
  local image="$app_name:$commit_tag" image_id
  case $phase in
    verify-only)
      verified_image_id "$image" >/dev/null || return
      printf 'Verified %s\n' "$image"
      return 0
      ;;
    build-only|push-only|build-and-push) ;;
    *) fail "Unknown build mode: $phase" ;;
  esac
  if [[ $phase != push-only ]]; then
    [[ $dockerfile == /* ]] || dockerfile="$context/$dockerfile"
    "$builder" build -f "$dockerfile" \
      --build-arg "BUILD_HASH=$build_hash" \
      --label "$OCI_LABEL_PREFIX.title=$app_name" \
      --label "$OCI_LABEL_PREFIX.version=$build_version" \
      --label "$OCI_LABEL_PREFIX.revision=$git_sha" \
      --label "$OCI_LABEL_PREFIX.created=$(date -u "$OCI_DATE_FORMAT")" \
      -t "$image" "$context"
  fi

  image_id=$(verified_image_id "$image")
  if [[ $phase == build-only ]]; then
    printf 'Built %s (%s)\n' "$image" "$image_id"
    return 0
  fi

  local primary="$registry/$username/$app_name" destination tag ref
  local -a destinations=("$primary")
  if [[ -n $mirror_domain && $mirror_domain != "$registry" ]]; then
    destinations+=("$mirror_domain/$username/$app_name")
  fi

  local publish_status=0
  start_publish_summary
  for destination in "${destinations[@]}"; do
    for tag in "${tags[@]}"; do
      ref="$destination:$tag"
      "$builder" tag "$image_id" "$ref" || {
        record_publish_failure "$?" "Failed to tag $ref"
        continue
      }
      if "$builder" push "$ref"; then
        printf '%s\n' "$ref" 1>&"$publish_summary_fd"
      else
        record_publish_failure "$?" "Failed to push $ref"
      fi
      if [[ $destination != "$primary" ]]; then
        "$builder" image rm "$ref" >/dev/null || record_publish_failure "$?" "Failed to remove temporary mirror tag $ref"
      fi
    done
  done
  return "$publish_status"
}

configure_components() {
  local child directory
  if [[ -v BUILD_COMPONENT_DIRS ]]; then
    read -r -a COMPONENT_DIRS <<< "$BUILD_COMPONENT_DIRS"
  elif ! declare -p COMPONENT_DIRS >/dev/null 2>&1; then
    COMPONENT_DIRS=()
    if [[ -n ${API_DIR:-} || -n ${WUI_DIR:-} ]]; then
      [[ -z ${API_DIR:-} ]] || COMPONENT_DIRS+=("$API_DIR")
      [[ -z ${WUI_DIR:-} ]] || COMPONENT_DIRS+=("$WUI_DIR")
    else
      for child in */build.sh; do
        directory=${child%/*}
        if [[ -x $child && -f $directory/${PACKAGE_FILE:-package.json} ]]; then
          COMPONENT_DIRS+=("$directory")
        fi
      done
    fi
  fi
}

run_component() (
  local component=$1 phase=$2
  export BUILD_COMPONENT_RELEASE=1
  export BUILD_PUBLISH_SUMMARY_FD="$publish_summary_fd"
  export BUILDER_BIN="$builder" BUILD_USERNAME="$username" BUILD_REGISTRY="$registry"
  if [[ -v PUSH_TAGS || -v DEFAULT_PUSH_TAGS ]]; then
    export PUSH_TAGS="$push_tags"
  fi
  unset BUILD_APP_NAME
  export BUILD_CONTEXT="${3:-}" BUILD_DOCKERFILE="${4:-}"
  if [[ -n $BUILD_CONTEXT && $BUILD_CONTEXT != /* ]]; then
    BUILD_CONTEXT="$PWD/$BUILD_CONTEXT"
  fi
  exec "./$component/build.sh" "--$phase" --version "$build_version" "$config_file" "${mirror_args[@]}"
)

release_all() {
  read_build_options BUILD_MONOLITH_APP_NAME "$@"
  configure_components
  local name=${BUILD_APP_NAME:-$default_name} component component_name phase
  if [[ $name != "$default_name" ]]; then
    for component in "${COMPONENT_DIRS[@]}"; do
      component_name=$("./$component/build.sh" --default-image-name "$config_file")
      if [[ $name == "$component_name" ]]; then
        run_component "$component" "$mode" "${BUILD_CONTEXT:-}" "${BUILD_DOCKERFILE:-}"
        return
      fi
    done
  fi

  prepare_release
  local -a phases=("$mode")
  case $mode in
    build-and-push) phases=(build-only push-only) ;;
    push-only) phases=(verify-only push-only) ;;
  esac
  for phase in "${phases[@]}"; do
    if [[ $phase == push-only ]]; then
      start_publish_summary
    fi
    for component in "${COMPONENT_DIRS[@]}"; do
      run_component "$component" "$phase"
    done
    release_image "$phase" "$name" "${BUILD_CONTEXT:-${DEFAULT_CONTEXT:-.}}" "${BUILD_DOCKERFILE:-${DEFAULT_DOCKERFILE:-Dockerfile}}"
  done
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  release_all "$@"
fi

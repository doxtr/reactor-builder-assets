#!/usr/bin/env bash
# Detect optional local Homelab services (HTTP proxy, APT mirror/proxy, Harbor/Docker registry)
# with automatic fallback to internet / DockerHub when unreachable.
set -euo pipefail

DEFAULT_HTTP_PROXY="proxy.ba23.eu"
DEFAULT_APT_MIRROR="apt.ba23.eu"
DEFAULT_DOCKER_REGISTRY="registry.ba23.eu"

PROBE_CONNECT_TIMEOUT="${LOCAL_SERVICE_CONNECT_TIMEOUT:-3}"
PROBE_MAX_TIME="${LOCAL_SERVICE_MAX_TIME:-5}"

HTTP_PROXY_TEST_HTTPS_URL="${LOCAL_HTTP_PROXY_TEST_HTTPS_URL:-https://github.com}"
HTTP_PROXY_TEST_HTTP_URL="${LOCAL_HTTP_PROXY_TEST_HTTP_URL:-http://archive.ubuntu.com/ubuntu/}"
APT_PROXY_TEST_AMD64_URL="${LOCAL_APT_PROXY_TEST_AMD64_URL:-http://archive.ubuntu.com/ubuntu}"
APT_PROXY_TEST_ARM64_URL="${LOCAL_APT_PROXY_TEST_ARM64_URL:-http://ports.ubuntu.com/ubuntu-ports}"

MODE=""
IMAGE_NAME=""
TARGET_ARCH=""
DOCKERFILE="Dockerfile"
GITHUB_OUTPUT_FILE=""

TMP_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

log() {
  printf '[local-services] %s\n' "$*" >&2
}

die() {
  log "ERROR: $*"
  exit 1
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

tolower() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

is_disabled_sentinel() {
  local v
  v="$(tolower "$(trim "$1")")"
  case "$v" in
    none|off|false|disabled) return 0 ;;
    *) return 1 ;;
  esac
}

# Precedence: workflow_dispatch input > runner env > GitHub var > default
pick_first() {
  local v
  for v in "$@"; do
    v="$(trim "$v")"
    if [[ -n "$v" ]]; then
      printf '%s' "$v"
      return 0
    fi
  done
  printf ''
}

resolve_setting() {
  local val
  val="$(pick_first "$@")"
  if [[ -n "$val" ]] && is_disabled_sentinel "$val"; then
    printf ''
    return 0
  fi
  printf '%s' "$val"
}

redact_url() {
  printf '%s' "$1" | sed -E 's#(://)[^/@]+@#\1***@#g'
}

mask_secret_if_gha() {
  local val="$1"
  if [[ -n "$val" && "${GITHUB_ACTIONS:-}" == "true" ]]; then
    printf '::add-mask::%s\n' "$val"
  fi
}

extract_host() {
  local val
  val="$(trim "$1")"
  val="${val#*://}"
  val="${val%%/*}"
  if [[ "$val" == *@* ]]; then
    val="${val##*@}"
  fi
  if [[ "$val" == \[* ]]; then
    val="${val#\[}"
    val="${val%%\]*}"
  elif [[ "$val" == *:* ]]; then
    local after_last_colon="${val##*:}"
    local before_last_colon="${val%:*}"
    if [[ "$before_last_colon" != *:* && "$after_last_colon" =~ ^[0-9]*$ ]]; then
      val="$before_last_colon"
    fi
  fi
  printf '%s' "$val"
}

has_explicit_port() {
  local val
  val="$(trim "$1")"
  val="${val#*://}"
  val="${val%%/*}"
  if [[ "$val" == *@* ]]; then
    val="${val##*@}"
  fi
  if [[ "$val" =~ ^\[.*\]:[0-9]+$ ]]; then
    return 0
  fi
  if [[ "$val" != \[* && "$val" =~ ^[^:]+:[0-9]+$ ]]; then
    return 0
  fi
  return 1
}

format_host_for_url() {
  local val
  val="$(trim "$1")"
  if [[ "$val" == *:* && "$val" != \[* && ! "$val" =~ ^[^:]+:[0-9]+$ ]]; then
    printf '[%s]' "$val"
  else
    printf '%s' "$val"
  fi
}

is_loopback_host() {
  local host
  host="$(tolower "$(trim "$1")")"
  host="${host#\[}"
  host="${host%\]}"
  [[ "$host" == "localhost" || "$host" == 127.* || "$host" == "::1" || "$host" == "0:0:0:0:0:0:0:1" ]]
}

host_resolves() {
  local host
  host="$(trim "$1")"
  [[ -z "$host" ]] && return 1
  if [[ "$host" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    return 0
  fi
  if [[ "$host" == *:* ]]; then
    return 0
  fi
  if command -v getent >/dev/null 2>&1; then
    getent ahosts "$host" >/dev/null 2>&1 && return 0
    getent hosts "$host" >/dev/null 2>&1 && return 0
    return 1
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import socket, sys; socket.getaddrinfo(sys.argv[1], None)' "$host" >/dev/null 2>&1
    return $?
  fi
  return 0
}

usage() {
  cat >&2 <<'EOF'
Usage: detect-local-services.sh --mode <build|merge> --image-name <name> [options]

Options:
  --mode <build|merge>    Execution mode (required)
  --image-name <name>     Target image name without registry prefix (required)
  --arch <amd64|arm64>    Target architecture (required in build mode)
  --dockerfile <path>     Dockerfile path (default: Dockerfile)
  --github-output <path>  File to append key=value outputs (default: stdout)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      [[ $# -ge 2 ]] || die "Missing value for --mode"
      MODE="$2"
      shift 2
      ;;
    --image-name)
      [[ $# -ge 2 ]] || die "Missing value for --image-name"
      IMAGE_NAME="$2"
      shift 2
      ;;
    --arch)
      [[ $# -ge 2 ]] || die "Missing value for --arch"
      TARGET_ARCH="$2"
      shift 2
      ;;
    --dockerfile)
      [[ $# -ge 2 ]] || die "Missing value for --dockerfile"
      DOCKERFILE="$2"
      shift 2
      ;;
    --github-output)
      [[ $# -ge 2 ]] || die "Missing value for --github-output"
      GITHUB_OUTPUT_FILE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

[[ "$MODE" == "build" || "$MODE" == "merge" ]] || die "--mode must be 'build' or 'merge'"
[[ -n "$IMAGE_NAME" ]] || die "--image-name is required"
if [[ "$MODE" == "build" ]]; then
  [[ -n "$TARGET_ARCH" ]] || die "--arch is required in build mode"
  [[ -f "$DOCKERFILE" ]] || die "Dockerfile not found: $DOCKERFILE"
fi

# ---------------------------------------------------------------------------
# Dockerfile parsing (build mode)
# ---------------------------------------------------------------------------
ORIG_BASE_IMAGE=""
ORIG_BUILDER_IMAGE=""
ORIG_FONTS_IMAGE=""
HAS_BUILDER_ARG="false"
HAS_FONTS_ARG="false"
UBUNTU_SUITE="resolute"

parse_dockerfile_arg() {
  local arg_name="$1"
  local line val
  line="$(grep -E "^[[:space:]]*ARG[[:space:]]+${arg_name}[[:space:]]*=" "$DOCKERFILE" | head -n 1 || true)"
  [[ -z "$line" ]] && return 1
  val="${line#*=}"
  val="$(trim "$val")"
  if [[ "$val" == \"*\" ]]; then
    val="${val#\"}"
    val="${val%%\"*}"
  elif [[ "$val" == \'*\' ]]; then
    val="${val#\'}"
    val="${val%%\'*}"
  else
    val="${val%%#*}"
    val="$(trim "$val")"
  fi
  printf '%s' "$val"
}

derive_ubuntu_suite() {
  local img="$1"
  if [[ -n "${LOCAL_APT_SUITE:-}" ]]; then
    printf '%s' "${LOCAL_APT_SUITE}"
    return 0
  fi
  case "$img" in
    *:26.04*) printf 'resolute' ;;
    *:24.04*) printf 'noble' ;;
    *:22.04*) printf 'jammy' ;;
    *:20.04*) printf 'focal' ;;
    *) printf 'resolute' ;;
  esac
}

if [[ "$MODE" == "build" ]]; then
  ORIG_BASE_IMAGE="$(parse_dockerfile_arg BASE_IMAGE || true)"
  if [[ -z "$ORIG_BASE_IMAGE" ]]; then
    ORIG_BASE_IMAGE="$(grep -iE '^[[:space:]]*FROM[[:space:]]+' "$DOCKERFILE" | tail -n 1 | awk '{print $2}' || true)"
  fi
  [[ -n "$ORIG_BASE_IMAGE" ]] || ORIG_BASE_IMAGE="ubuntu:26.04"

  if ORIG_BUILDER_IMAGE="$(parse_dockerfile_arg BUILDER_IMAGE)"; then
    HAS_BUILDER_ARG="true"
  fi
  if ORIG_FONTS_IMAGE="$(parse_dockerfile_arg FONTS_IMAGE)"; then
    HAS_FONTS_ARG="true"
  fi
  UBUNTU_SUITE="$(derive_ubuntu_suite "$ORIG_BASE_IMAGE")"
  log "Parsed Dockerfile ($DOCKERFILE): base=${ORIG_BASE_IMAGE}, suite=${UBUNTU_SUITE}, arch=${TARGET_ARCH}"
fi

# ---------------------------------------------------------------------------
# Service 1: Local Docker Registry (Harbor / Registry v2)
# ---------------------------------------------------------------------------
LOCAL_REGISTRY_AVAILABLE="false"
LOCAL_REGISTRY=""
LOCAL_REGISTRY_SCHEME=""
LOCAL_REGISTRY_INSECURE="false"
TARGET_IMAGE="$IMAGE_NAME"
TARGET_REGISTRY_IS_LOCAL="false"
LOCAL_REGISTRY_HOST=""

is_registry_v2_response() {
  local code="$1"
  local hdr_file="$2"
  if [[ "$code" == "200" ]]; then
    return 0
  fi
  if [[ "$code" == "401" ]] && grep -qiE '^(Docker-Distribution-Api-Version|Www-Authenticate):' "$hdr_file"; then
    return 0
  fi
  return 1
}

docker_config_has_auth() {
  local reg_ref="$1"
  local cfg="${DOCKER_CONFIG:-$HOME/.docker}/config.json"
  [[ -f "$cfg" && -r "$cfg" ]] || return 1

  if command -v jq >/dev/null 2>&1; then
    jq -e --arg reg "$reg_ref" '
      ((.credsStore // "") != "")
      or ((.credHelpers[$reg] // "") != "")
      or (
        [
          $reg,
          ("https://" + $reg),
          ("http://" + $reg),
          ("https://" + $reg + "/v2/"),
          ("http://" + $reg + "/v2/")
        ] | any(
          . as $k
          | (.auths[$k] // null)
          | (type == "object") and ((.auth // "") != "" or (.identitytoken // "") != "")
        )
      )
    ' "$cfg" >/dev/null 2>&1
    return $?
  elif command -v python3 >/dev/null 2>&1; then
    python3 - "$cfg" "$reg_ref" <<'PY' >/dev/null 2>&1
import json, sys
cfg_path, reg = sys.argv[1], sys.argv[2]
with open(cfg_path, "r", encoding="utf-8") as f:
    data = json.load(f)
if data.get("credsStore"):
    sys.exit(0)
helpers = data.get("credHelpers") or {}
if isinstance(helpers, dict) and helpers.get(reg):
    sys.exit(0)
auths = data.get("auths") or {}
candidates = [
    reg,
    f"https://{reg}",
    f"http://{reg}",
    f"https://{reg}/v2/",
    f"http://{reg}/v2/",
]
if isinstance(auths, dict):
    for key in candidates:
        entry = auths.get(key)
        if isinstance(entry, dict) and (entry.get("auth") or entry.get("identitytoken")):
            sys.exit(0)
sys.exit(1)
PY
    return $?
  fi
  return 1
}

manifest_supports_arch() {
  local json_file="$1"
  local arch="$2"

  if command -v jq >/dev/null 2>&1; then
    jq -e --arg arch "$arch" '
      (if type == "array" then . else [.] end)
      | any(
          if (.Descriptor.platform // null) | (type == "object" and ((.architecture // "") != "")) then
            (((.Descriptor.platform.os // "linux") == "" or (.Descriptor.platform.os // "linux") == "linux")
             and .Descriptor.platform.architecture == $arch)
          elif (.SchemaV2Manifest != null or .OCIManifest != null) then
            (((.SchemaV2Manifest.architecture // .OCIManifest.architecture // $arch) == $arch))
          else
            false
          end
        )
    ' "$json_file" >/dev/null 2>&1
    return $?
  elif command -v python3 >/dev/null 2>&1; then
    python3 - "$json_file" "$arch" <<'PY' >/dev/null 2>&1
import json, sys
path, target_arch = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)
items = data if isinstance(data, list) else [data] if isinstance(data, dict) else []
for item in items:
    if not isinstance(item, dict):
        continue
    desc = item.get("Descriptor")
    plat = desc.get("platform") if isinstance(desc, dict) else None
    if isinstance(plat, dict) and plat.get("architecture"):
        os_val = plat.get("os")
        if (os_val in (None, "", "linux")) and plat.get("architecture") == target_arch:
            sys.exit(0)
    elif item.get("SchemaV2Manifest") or item.get("OCIManifest"):
        m = item.get("SchemaV2Manifest") or item.get("OCIManifest")
        m_arch = m.get("architecture") if isinstance(m, dict) else None
        if not m_arch or m_arch == target_arch:
            sys.exit(0)
sys.exit(1)
PY
    return $?
  fi
  return 1
}

detect_docker_registry() {
  local reg_setting proxy_project insecure_override
  reg_setting="$(resolve_setting "${GH_INPUT_LOCAL_DOCKER_REGISTRY:-}" "${LOCAL_DOCKER_REGISTRY:-}" "${GH_VAR_LOCAL_DOCKER_REGISTRY:-}" "$DEFAULT_DOCKER_REGISTRY")"
  proxy_project="$(resolve_setting "" "${LOCAL_DOCKER_PROXY_PROJECT:-}" "${GH_VAR_LOCAL_DOCKER_PROXY_PROJECT:-}" "")"
  insecure_override="$(tolower "$(pick_first "${LOCAL_DOCKER_REGISTRY_INSECURE:-}" "${GH_VAR_LOCAL_DOCKER_REGISTRY_INSECURE:-}" "")")"

  if [[ -z "$reg_setting" ]]; then
    log "Local Docker registry disabled; using DockerHub"
    return 0
  fi

  local explicit_scheme=""
  local reg_ref="$reg_setting"
  if [[ "$reg_ref" == https://* ]]; then
    explicit_scheme="https"
    reg_ref="${reg_ref#https://}"
  elif [[ "$reg_ref" == http://* ]]; then
    explicit_scheme="http"
    reg_ref="${reg_ref#http://}"
  fi
  reg_ref="${reg_ref%%/*}"
  LOCAL_REGISTRY_HOST="$(extract_host "$reg_ref")"

  if ! host_resolves "$LOCAL_REGISTRY_HOST"; then
    log "Local Docker registry host '${LOCAL_REGISTRY_HOST}' does not resolve; falling back to DockerHub"
    return 0
  fi

  local hdr_file="$TMP_DIR/registry_hdr.txt"
  local matched=0
  local probe_scheme=""
  local probe_insecure="false"
  local v2_code=""
  local rc=0

  if [[ "$explicit_scheme" != "http" ]]; then
    : > "$hdr_file"
    set +e
    v2_code="$(curl -sS --noproxy "*" --connect-timeout "$PROBE_CONNECT_TIMEOUT" --max-time "$PROBE_MAX_TIME" \
      -D "$hdr_file" -o /dev/null -w '%{http_code}' "https://${reg_ref}/v2/" 2>/dev/null)"
    rc=$?
    set -e
    if [[ $rc -eq 0 ]] && is_registry_v2_response "$v2_code" "$hdr_file"; then
      matched=1
      probe_scheme="https"
      probe_insecure="false"
    elif [[ $rc -eq 60 || $rc -eq 51 || $rc -eq 77 ]] && [[ "$insecure_override" != "false" ]]; then
      : > "$hdr_file"
      set +e
      v2_code="$(curl -sS -k --noproxy "*" --connect-timeout "$PROBE_CONNECT_TIMEOUT" --max-time "$PROBE_MAX_TIME" \
        -D "$hdr_file" -o /dev/null -w '%{http_code}' "https://${reg_ref}/v2/" 2>/dev/null)"
      rc=$?
      set -e
      if [[ $rc -eq 0 ]] && is_registry_v2_response "$v2_code" "$hdr_file"; then
        matched=1
        probe_scheme="https"
        probe_insecure="true"
      fi
    fi
  fi

  if [[ $matched -eq 0 && "$explicit_scheme" != "https" && "$insecure_override" != "false" ]]; then
    : > "$hdr_file"
    set +e
    v2_code="$(curl -sS --noproxy "*" --connect-timeout "$PROBE_CONNECT_TIMEOUT" --max-time "$PROBE_MAX_TIME" \
      -D "$hdr_file" -o /dev/null -w '%{http_code}' "http://${reg_ref}/v2/" 2>/dev/null)"
    rc=$?
    set -e
    if [[ $rc -eq 0 ]] && is_registry_v2_response "$v2_code" "$hdr_file"; then
      matched=1
      probe_scheme="http"
      probe_insecure="true"
    fi
  fi

  if [[ $matched -eq 0 ]]; then
    log "Local Docker registry '${reg_ref}' is unreachable or not a Registry v2 endpoint; falling back to DockerHub"
    return 0
  fi

  if [[ "$insecure_override" == "true" ]]; then
    probe_insecure="true"
  fi

  local reg_user reg_pass
  reg_user="$(pick_first "${LOCAL_DOCKER_REGISTRY_USERNAME:-}" "${GH_SECRET_LOCAL_DOCKER_REGISTRY_USERNAME:-}" "")"
  reg_pass="$(pick_first "${LOCAL_DOCKER_REGISTRY_PASSWORD:-}" "${GH_SECRET_LOCAL_DOCKER_REGISTRY_PASSWORD:-}" "")"
  if [[ -n "${LOCAL_DOCKER_REGISTRY_PASSWORD:-}" ]]; then
    mask_secret_if_gha "${LOCAL_DOCKER_REGISTRY_PASSWORD}"
  fi

  if [[ -n "$reg_user" && -n "$reg_pass" ]]; then
    if [[ "${LOCAL_SERVICES_SKIP_DOCKER_LOGIN:-0}" == "1" ]]; then
      log "Local registry ${reg_ref} (${probe_scheme}) detected; skipping docker login due to LOCAL_SERVICES_SKIP_DOCKER_LOGIN=1"
      LOCAL_REGISTRY_AVAILABLE="true"
    else
      if printf '%s\n' "$reg_pass" | docker login "$reg_ref" -u "$reg_user" --password-stdin >/dev/null 2>&1; then
        log "Authenticated to local registry ${reg_ref} (${probe_scheme})"
        LOCAL_REGISTRY_AVAILABLE="true"
      else
        log "WARNING: docker login to local registry ${reg_ref} failed; falling back to DockerHub"
        return 0
      fi
    fi
  elif [[ "$v2_code" == "401" ]]; then
    if docker_config_has_auth "$reg_ref"; then
      log "Local registry ${reg_ref} (${probe_scheme}) requires auth; using existing Docker config credentials"
      LOCAL_REGISTRY_AVAILABLE="true"
    else
      log "Local registry ${reg_ref} requires authentication (HTTP 401) and no credentials were found; falling back to DockerHub"
      return 0
    fi
  else
    log "Local registry ${reg_ref} (${probe_scheme}) reachable (anonymous HTTP 200)"
    LOCAL_REGISTRY_AVAILABLE="true"
  fi

  LOCAL_REGISTRY="$reg_ref"
  LOCAL_REGISTRY_SCHEME="$probe_scheme"
  LOCAL_REGISTRY_INSECURE="$probe_insecure"
  LOCAL_DOCKER_PROXY_PROJECT_RESOLVED="$proxy_project"
}

LOCAL_DOCKER_PROXY_PROJECT_RESOLVED=""
detect_docker_registry

if [[ "$MODE" == "merge" ]]; then
  prev_avail="${PREV_LOCAL_REGISTRY_AVAILABLE:-}"
  prev_target="${PREV_TARGET_IMAGE:-}"
  if [[ "$prev_avail" == "true" ]]; then
    if [[ "$LOCAL_REGISTRY_AVAILABLE" != "true" ]]; then
      die "build-and-push pushed images to local registry (${prev_target}), but local registry is unreachable or unauthenticated in merge job."
    fi
    TARGET_IMAGE="${prev_target:-${LOCAL_REGISTRY}/${IMAGE_NAME}}"
    TARGET_REGISTRY_IS_LOCAL="true"
  elif [[ "$prev_avail" == "false" ]]; then
    if [[ "$LOCAL_REGISTRY_AVAILABLE" == "true" ]]; then
      log "Note: build-and-push fell back to DockerHub; merge will honor DockerHub (${IMAGE_NAME})"
    fi
    TARGET_IMAGE="$IMAGE_NAME"
    TARGET_REGISTRY_IS_LOCAL="false"
  else
    if [[ "$LOCAL_REGISTRY_AVAILABLE" == "true" ]]; then
      TARGET_IMAGE="${LOCAL_REGISTRY}/${IMAGE_NAME}"
      TARGET_REGISTRY_IS_LOCAL="true"
    else
      TARGET_IMAGE="$IMAGE_NAME"
      TARGET_REGISTRY_IS_LOCAL="false"
    fi
  fi
else
  if [[ "$LOCAL_REGISTRY_AVAILABLE" == "true" ]]; then
    TARGET_IMAGE="${LOCAL_REGISTRY}/${IMAGE_NAME}"
    TARGET_REGISTRY_IS_LOCAL="true"
  else
    TARGET_IMAGE="$IMAGE_NAME"
    TARGET_REGISTRY_IS_LOCAL="false"
  fi
fi

# Per-image resolution against local Harbor/registry
resolve_local_image() {
  local orig_ref="$1"
  if [[ "$LOCAL_REGISTRY_AVAILABLE" != "true" || -z "$LOCAL_REGISTRY" ]]; then
    printf '%s' "$orig_ref"
    return 0
  fi

  local repo_part="${orig_ref%%[:@]*}"
  local -a candidates=()
  if [[ "$repo_part" != */* ]]; then
    if [[ -n "$LOCAL_DOCKER_PROXY_PROJECT_RESOLVED" ]]; then
      candidates+=(
        "${LOCAL_REGISTRY}/${LOCAL_DOCKER_PROXY_PROJECT_RESOLVED}/library/${orig_ref}"
        "${LOCAL_REGISTRY}/${LOCAL_DOCKER_PROXY_PROJECT_RESOLVED}/${orig_ref}"
      )
    fi
    candidates+=(
      "${LOCAL_REGISTRY}/library/${orig_ref}"
      "${LOCAL_REGISTRY}/dockerhub/library/${orig_ref}"
      "${LOCAL_REGISTRY}/docker.io/library/${orig_ref}"
      "${LOCAL_REGISTRY}/${orig_ref}"
    )
  else
    candidates+=("${LOCAL_REGISTRY}/${orig_ref}")
    if [[ -n "$LOCAL_DOCKER_PROXY_PROJECT_RESOLVED" ]]; then
      candidates+=("${LOCAL_REGISTRY}/${LOCAL_DOCKER_PROXY_PROJECT_RESOLVED}/${orig_ref}")
    fi
  fi

  local manifest_file="$TMP_DIR/manifest.json"
  local -a inspect_flags=()
  if [[ "$LOCAL_REGISTRY_INSECURE" == "true" ]]; then
    inspect_flags+=(--insecure)
  fi

  local cand
  for cand in "${candidates[@]}"; do
    : > "$manifest_file"
    if docker manifest inspect "${inspect_flags[@]}" --verbose "$cand" >"$manifest_file" 2>/dev/null; then
      if manifest_supports_arch "$manifest_file" "$TARGET_ARCH"; then
        log "Resolved image '${orig_ref}' -> '${cand}' (${TARGET_ARCH})"
        printf '%s' "$cand"
        return 0
      fi
    fi
  done

  log "Image '${orig_ref}' (${TARGET_ARCH}) not found in local registry '${LOCAL_REGISTRY}'; falling back to '${orig_ref}'"
  printf '%s' "$orig_ref"
}

RESOLVED_BASE_IMAGE="$ORIG_BASE_IMAGE"
RESOLVED_BUILDER_IMAGE="$ORIG_BUILDER_IMAGE"
RESOLVED_FONTS_IMAGE="$ORIG_FONTS_IMAGE"

if [[ "$MODE" == "build" ]]; then
  RESOLVED_BASE_IMAGE="$(resolve_local_image "$ORIG_BASE_IMAGE")"
  if [[ "$HAS_BUILDER_ARG" == "true" && -n "$ORIG_BUILDER_IMAGE" ]]; then
    RESOLVED_BUILDER_IMAGE="$(resolve_local_image "$ORIG_BUILDER_IMAGE")"
  fi
  if [[ "$HAS_FONTS_ARG" == "true" && -n "$ORIG_FONTS_IMAGE" ]]; then
    RESOLVED_FONTS_IMAGE="$(resolve_local_image "$ORIG_FONTS_IMAGE")"
  fi
fi

# ---------------------------------------------------------------------------
# Service 2: Local APT Mirror / Caching Proxy (build mode)
# ---------------------------------------------------------------------------
APT_MODE=""
APT_MIRROR=""
APT_SECURITY_MIRROR=""
APT_PROXY=""

probe_apt_release() {
  local base_url="${1%/}"
  local suite="$2"
  local proxy_url="$3"
  local allow_insecure="$4"
  local body_file="$TMP_DIR/apt_release.txt"
  local meta rc code eff_url release_name
  local -a curl_args=(
    -sS
    --connect-timeout "$PROBE_CONNECT_TIMEOUT"
    --max-time "$PROBE_MAX_TIME"
    -L
    -o "$body_file"
    -w '%{http_code}\n%{url_effective}'
  )

  if [[ -n "$proxy_url" ]]; then
    curl_args+=(--noproxy "" --proxy "$proxy_url")
  else
    curl_args+=(--noproxy "*")
  fi
  if [[ "$allow_insecure" == "1" ]]; then
    curl_args+=(-k)
  fi

  for release_name in InRelease Release; do
    : > "$body_file"
    set +e
    meta="$(curl "${curl_args[@]}" "${base_url}/dists/${suite}/${release_name}" 2>/dev/null)"
    rc=$?
    set -e
    [[ $rc -eq 0 ]] || continue

    code="${meta%%$'\n'*}"
    eff_url="${meta#*$'\n'}"
    [[ "$code" == "200" ]] || continue

    if grep -qE "^(Codename|Suite):[[:space:]]*${suite}([[:space:]]|\$)" "$body_file" \
       && grep -E '^Architectures:' "$body_file" | grep -qE "(^|[[:space:]])${TARGET_ARCH}([[:space:]]|\$)"; then
      eff_url="$(printf '%s' "$eff_url" | sed -E "s#/dists/${suite}/(In)?Release/?\$##")"
      printf '%s' "${eff_url:-$base_url}"
      return 0
    fi
  done
  return 1
}

append_unique() {
  local item="$1"
  shift
  local existing
  for existing in "$@"; do
    [[ "$existing" == "$item" ]] && return 1
  done
  return 0
}

detect_apt() {
  local apt_setting=""
  if [[ "$TARGET_ARCH" == "arm64" ]]; then
    if [[ -n "$(trim "${GH_INPUT_LOCAL_APT_MIRROR:-}")" ]]; then
      apt_setting="$(resolve_setting "${GH_INPUT_LOCAL_APT_MIRROR:-}" "" "" "")"
    else
      local ports_raw
      ports_raw="$(pick_first "${LOCAL_APT_PORTS_MIRROR:-}" "${GH_VAR_LOCAL_APT_PORTS_MIRROR:-}" "")"
      if [[ -n "$ports_raw" ]]; then
        if is_disabled_sentinel "$ports_raw"; then
          apt_setting=""
        else
          apt_setting="$ports_raw"
        fi
      else
        apt_setting="$(resolve_setting "" "${LOCAL_APT_MIRROR:-}" "${GH_VAR_LOCAL_APT_MIRROR:-}" "$DEFAULT_APT_MIRROR")"
      fi
    fi
  else
    apt_setting="$(resolve_setting "${GH_INPUT_LOCAL_APT_MIRROR:-}" "${LOCAL_APT_MIRROR:-}" "${GH_VAR_LOCAL_APT_MIRROR:-}" "$DEFAULT_APT_MIRROR")"
  fi

  if [[ -z "$apt_setting" ]]; then
    log "Local APT mirror/proxy disabled; using upstream Ubuntu mirrors"
    return 0
  fi

  local apt_host
  apt_host="$(extract_host "$apt_setting")"
  if ! host_resolves "$apt_host"; then
    log "Local APT host '${apt_host}' does not resolve; falling back to upstream Ubuntu mirrors"
    return 0
  fi

  local -a base_candidates=()
  local clean_setting="${apt_setting%/}"
  if [[ "$clean_setting" == http://* || "$clean_setting" == https://* ]]; then
    base_candidates=("$clean_setting")
  elif has_explicit_port "$clean_setting"; then
    base_candidates=("http://${clean_setting}" "https://${clean_setting}")
  else
    local host_url
    host_url="$(format_host_for_url "$clean_setting")"
    base_candidates=(
      "http://${host_url}"
      "http://${host_url}:3142"
      "https://${host_url}"
      "http://${host_url}:8080"
      "http://${host_url}:8000"
    )
  fi

  local upstream_proxy_test="$APT_PROXY_TEST_AMD64_URL"
  if [[ "$TARGET_ARCH" == "arm64" ]]; then
    upstream_proxy_test="$APT_PROXY_TEST_ARM64_URL"
  fi

  local cand path_cand eff_mirror eff_sec
  for cand in "${base_candidates[@]}"; do
    local -a mirror_paths=("$cand")
    if [[ "$TARGET_ARCH" == "arm64" ]]; then
      for p in "${cand}/ubuntu-ports" "${cand}/ports.ubuntu.com/ubuntu-ports"; do
        if append_unique "$p" "${mirror_paths[@]}"; then
          mirror_paths+=("$p")
        fi
      done
    else
      for p in "${cand}/ubuntu" "${cand}/archive.ubuntu.com/ubuntu"; do
        if append_unique "$p" "${mirror_paths[@]}"; then
          mirror_paths+=("$p")
        fi
      done
    fi

    for path_cand in "${mirror_paths[@]}"; do
      if eff_mirror="$(probe_apt_release "$path_cand" "$UBUNTU_SUITE" "" 1)"; then
        APT_MODE="mirror"
        APT_MIRROR="$eff_mirror"
        if eff_sec="$(probe_apt_release "$eff_mirror" "${UBUNTU_SUITE}-security" "" 1)"; then
          APT_SECURITY_MIRROR="$eff_sec"
        elif [[ "$TARGET_ARCH" == "amd64" ]]; then
          if eff_sec="$(probe_apt_release "${cand%/}/security.ubuntu.com/ubuntu" "${UBUNTU_SUITE}-security" "" 1)"; then
            APT_SECURITY_MIRROR="$eff_sec"
          fi
        fi
        log "Detected local APT mirror: ${APT_MIRROR} (security: ${APT_SECURITY_MIRROR:-upstream})"
        return 0
      fi
    done

    if probe_apt_release "$upstream_proxy_test" "$UBUNTU_SUITE" "$cand" 0 >/dev/null; then
      APT_MODE="proxy"
      APT_PROXY="$cand"
      log "Detected local APT caching proxy: $(redact_url "$APT_PROXY")"
      if [[ "$APT_PROXY" == *@* ]]; then
        mask_secret_if_gha "$APT_PROXY"
      fi
      return 0
    fi
  done

  log "Local APT mirror/proxy '${apt_host}' unreachable or lacks ${UBUNTU_SUITE}/${TARGET_ARCH}; falling back to upstream Ubuntu mirrors"
}

if [[ "$MODE" == "build" ]]; then
  detect_apt
fi

# ---------------------------------------------------------------------------
# Service 3: Local HTTP Proxy (build mode)
# ---------------------------------------------------------------------------
HTTP_PROXY_VAL=""
HTTPS_PROXY_VAL=""
NO_PROXY_VAL=""

detect_http_proxy() {
  local proxy_setting
  proxy_setting="$(resolve_setting "${GH_INPUT_LOCAL_HTTP_PROXY:-}" "${LOCAL_HTTP_PROXY:-}" "${GH_VAR_LOCAL_HTTP_PROXY:-}" "$DEFAULT_HTTP_PROXY")"
  if [[ -z "$proxy_setting" ]]; then
    log "Local HTTP proxy disabled; connecting directly to internet"
    return 0
  fi

  local proxy_host
  proxy_host="$(extract_host "$proxy_setting")"
  if ! host_resolves "$proxy_host"; then
    log "Local HTTP proxy host '${proxy_host}' does not resolve; falling back to direct internet"
    return 0
  fi

  local -a candidates=()
  local clean_setting="${proxy_setting%/}"
  if [[ "$clean_setting" == *://* ]]; then
    candidates=("$clean_setting")
  elif has_explicit_port "$clean_setting"; then
    candidates=("http://${clean_setting}")
  else
    local host_url
    host_url="$(format_host_for_url "$clean_setting")"
    candidates=(
      "http://${host_url}:3128"
      "http://${host_url}:8080"
      "http://${host_url}:8888"
      "http://${host_url}:80"
    )
  fi

  local cand rc code
  for cand in "${candidates[@]}"; do
    set +e
    code="$(curl -sS --connect-timeout "$PROBE_CONNECT_TIMEOUT" --max-time "$PROBE_MAX_TIME" \
      --noproxy "" --proxy "$cand" -I -o /dev/null -w '%{http_code}' "$HTTP_PROXY_TEST_HTTPS_URL" 2>/dev/null)"
    rc=$?
    set -e
    if [[ $rc -eq 0 && "$code" =~ ^[0-9]{3}$ ]] && (( 10#$code >= 200 && 10#$code <= 499 )) && [[ "$code" != "403" && "$code" != "407" ]]; then
      HTTP_PROXY_VAL="$cand"
      HTTPS_PROXY_VAL="$cand"
      log "Detected local HTTP/HTTPS proxy: $(redact_url "$cand")"
      break
    fi

    set +e
    code="$(curl -sS --connect-timeout "$PROBE_CONNECT_TIMEOUT" --max-time "$PROBE_MAX_TIME" \
      --noproxy "" --proxy "$cand" -I -o /dev/null -w '%{http_code}' "$HTTP_PROXY_TEST_HTTP_URL" 2>/dev/null)"
    rc=$?
    set -e
    if [[ $rc -eq 0 && "$code" =~ ^[0-9]{3}$ ]] && (( 10#$code >= 200 && 10#$code <= 399 )); then
      HTTP_PROXY_VAL="$cand"
      HTTPS_PROXY_VAL=""
      log "Detected local HTTP-only proxy: $(redact_url "$cand")"
      break
    fi
  done

  if [[ -z "$HTTP_PROXY_VAL" ]]; then
    log "Local HTTP proxy '${proxy_host}' unreachable or rejected probe; falling back to direct internet"
    return 0
  fi

  if [[ "$HTTP_PROXY_VAL" == *@* ]]; then
    mask_secret_if_gha "$HTTP_PROXY_VAL"
  fi

  local -a no_proxy_items=("localhost" "127.0.0.1" "::1")
  local h
  for url in "$APT_MIRROR" "$APT_SECURITY_MIRROR" "$APT_PROXY"; do
    if [[ -n "$url" ]]; then
      h="$(extract_host "$url")"
      if [[ -n "$h" ]] && append_unique "$h" "${no_proxy_items[@]}"; then
        no_proxy_items+=("$h")
      fi
    fi
  done
  if [[ "$LOCAL_REGISTRY_AVAILABLE" == "true" && -n "$LOCAL_REGISTRY_HOST" ]]; then
    if append_unique "$LOCAL_REGISTRY_HOST" "${no_proxy_items[@]}"; then
      no_proxy_items+=("$LOCAL_REGISTRY_HOST")
    fi
  fi

  local extra_no_proxy
  extra_no_proxy="$(resolve_setting "" "${LOCAL_NO_PROXY:-}" "${GH_VAR_LOCAL_NO_PROXY:-}" "")"
  if [[ -n "$extra_no_proxy" ]]; then
    local IFS=','
    local entry
    for entry in $extra_no_proxy; do
      entry="$(trim "$entry")"
      if [[ -n "$entry" ]] && append_unique "$entry" "${no_proxy_items[@]}"; then
        no_proxy_items+=("$entry")
      fi
    done
  fi

  local joined=""
  for entry in "${no_proxy_items[@]}"; do
    if [[ -n "$joined" ]]; then
      joined="${joined},${entry}"
    else
      joined="$entry"
    fi
  done
  NO_PROXY_VAL="$joined"
}

if [[ "$MODE" == "build" ]]; then
  detect_http_proxy
fi

# ---------------------------------------------------------------------------
# Compute needs_host_network & emit outputs
# ---------------------------------------------------------------------------
NEEDS_HOST_NETWORK="false"
if [[ "$MODE" == "build" ]]; then
  for svc in "$HTTP_PROXY_VAL" "$HTTPS_PROXY_VAL" "$APT_MIRROR" "$APT_SECURITY_MIRROR" "$APT_PROXY"; do
    if [[ -n "$svc" ]]; then
      if is_loopback_host "$(extract_host "$svc")"; then
        NEEDS_HOST_NETWORK="true"
        break
      fi
    fi
  done
fi

emit_kv() {
  local key="$1"
  local val="$2"
  if [[ -n "$GITHUB_OUTPUT_FILE" ]]; then
    printf '%s=%s\n' "$key" "$val" >> "$GITHUB_OUTPUT_FILE"
  else
    printf '%s=%s\n' "$key" "$val"
  fi
}

emit_kv "http_proxy" "$HTTP_PROXY_VAL"
emit_kv "https_proxy" "$HTTPS_PROXY_VAL"
emit_kv "no_proxy" "$NO_PROXY_VAL"
emit_kv "apt_mode" "$APT_MODE"
emit_kv "apt_mirror" "$APT_MIRROR"
emit_kv "apt_security_mirror" "$APT_SECURITY_MIRROR"
emit_kv "apt_proxy" "$APT_PROXY"
emit_kv "local_registry_available" "$LOCAL_REGISTRY_AVAILABLE"
emit_kv "local_registry" "$LOCAL_REGISTRY"
emit_kv "local_registry_scheme" "$LOCAL_REGISTRY_SCHEME"
emit_kv "local_registry_insecure" "$LOCAL_REGISTRY_INSECURE"
emit_kv "target_image" "$TARGET_IMAGE"
emit_kv "target_registry_is_local" "$TARGET_REGISTRY_IS_LOCAL"
emit_kv "needs_host_network" "$NEEDS_HOST_NETWORK"
if [[ "$MODE" == "build" ]]; then
  emit_kv "base_image" "$RESOLVED_BASE_IMAGE"
  if [[ "$HAS_BUILDER_ARG" == "true" ]]; then
    emit_kv "builder_image" "$RESOLVED_BUILDER_IMAGE"
  fi
  if [[ "$HAS_FONTS_ARG" == "true" ]]; then
    emit_kv "fonts_image" "$RESOLVED_FONTS_IMAGE"
  fi
fi

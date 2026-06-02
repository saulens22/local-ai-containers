#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$ROOT_DIR/.env"
BASE_COMPOSE_FILE="$ROOT_DIR/compose.yml"

log() {
  printf '[stack] %s\n' "$*"
}

warn() {
  printf '[stack] warn: %s\n' "$*" >&2
}

die() {
  printf '[stack] error: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Usage: ./stack.sh <command> [compose-args...]

Commands:
  up         Start the stack in detached mode
  down       Stop and remove the stack
  start      Start existing containers
  stop       Stop running containers
  restart    Restart services
  init       Bootstrap missing images/assets locally and wait until ready
  models     Download or resume env-configured Ollama and ComfyUI models
  status     Show container state, URLs, models, and cache stats
  pull       Update the Odysseus checkout, then pull compose images
  rebuild    Update the Odysseus checkout, then rebuild and restart
  update     Update checkout, pull images, rebuild, and restart
  ps         Show container status
  logs       Show compose logs
  config     Render the final compose config
  sync       Clone or fast-forward the Odysseus checkout only
  mcp        Manage the persistent MCP hub and installed MCP servers
  help       Show this help

Examples:
  ./stack.sh init
  ./stack.sh models
  ./stack.sh up
  ./stack.sh logs odysseus
  ./stack.sh rebuild odysseus
  ./stack.sh pull
  ./stack.sh mcp list
  ./stack.sh mcp install-node filesystem @modelcontextprotocol/server-filesystem mcp-server-filesystem -- /data/shared
EOF
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

load_env() {
  [[ -f "$ENV_FILE" ]] || die "Missing $ENV_FILE"

  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  set +a

  unset COMPOSE_FILE

  : "${ODYSSEUS_REPO:=pewdiepie-archdaemon/odysseus}"
  : "${ODYSSEUS_REF:=main}"
  : "${ODYSSEUS_DIR:=./odysseus}"
  : "${ODYSSEUS_AUTO_UPDATE:=true}"
  : "${GPU_OVERLAY:=auto}"

  ODYSSEUS_DIR_ABS="$ROOT_DIR/${ODYSSEUS_DIR#./}"
}

prepare_directories() {
  local rel_path

  for rel_path in \
    "${ODYSSEUS_DATA_DIR:-./data/odysseus/app}" \
    "${ODYSSEUS_LOG_DIR:-./data/odysseus/logs}" \
    "${ODYSSEUS_SSH_DIR:-./data/odysseus/ssh}" \
    "${ODYSSEUS_HF_CACHE_DIR:-./data/odysseus/huggingface}" \
    "${ODYSSEUS_LOCAL_DIR:-./data/odysseus/local}" \
    "${OPEN_WEBUI_DATA_DIR:-./data/open-webui}" \
    "${OLLAMA_DATA_DIR:-./data/ollama}" \
    "${QDRANT_DATA_DIR:-./data/qdrant}" \
    "${MCP_DATA_DIR:-./data/mcp}" \
    "${MCP_DATA_DIR:-./data/mcp}/cache" \
    "${MCP_DATA_DIR:-./data/mcp}/config" \
    "${MCP_DATA_DIR:-./data/mcp}/node" \
    "${MCP_DATA_DIR:-./data/mcp}/registry" \
    "${MCP_DATA_DIR:-./data/mcp}/venvs" \
    "${AUDIO_DATA_DIR:-./data/magnet-audio}" \
    "${AUDIO_DATA_DIR:-./data/magnet-audio}/outputs" \
    "${AUDIO_DATA_DIR:-./data/magnet-audio}/cache" \
    "${COMFYUI_DATA_DIR:-./data/comfyui}" \
    "${COMFYUI_RUN_DIR:-./data/comfyui/run}" \
    "${COMFYUI_HF_CACHE_DIR:-./data/comfyui/hf-cache}" \
    "${COMFYUI_DATA_DIR:-./data/comfyui}/custom_nodes" \
    "${COMFYUI_DATA_DIR:-./data/comfyui}/input" \
    "${COMFYUI_DATA_DIR:-./data/comfyui}/models" \
    "${COMFYUI_DATA_DIR:-./data/comfyui}/models/checkpoints" \
    "${COMFYUI_DATA_DIR:-./data/comfyui}/output" \
    "${COMFYUI_DATA_DIR:-./data/comfyui}/user" \
    "${COMFYUI_RUN_DIR:-./data/comfyui/run}/ComfyUI/models/checkpoints" \
    "./config/searxng"; do
    mkdir -p "$ROOT_DIR/${rel_path#./}"
  done

  if [[ -n "${PGID:-}" ]]; then
    chgrp -R "$PGID" "$ROOT_DIR/${COMFYUI_DATA_DIR:-./data/comfyui}" 2>/dev/null || true
  fi
}

ensure_checkout_exists() {
  if [[ -d "$ODYSSEUS_DIR_ABS/.git" ]]; then
    return
  fi

  require_command gh
  log "Cloning ${ODYSSEUS_REPO} into ${ODYSSEUS_DIR}"
  gh repo clone "$ODYSSEUS_REPO" "$ODYSSEUS_DIR_ABS" -- --branch "$ODYSSEUS_REF" --single-branch
}

sync_checkout() {
  ensure_checkout_exists

  if [[ -n "$(git -C "$ODYSSEUS_DIR_ABS" status --porcelain)" ]]; then
    warn "Skipping upstream update because ${ODYSSEUS_DIR} has local changes"
    return
  fi

  log "Updating ${ODYSSEUS_REPO} (${ODYSSEUS_REF})"
  if ! git -C "$ODYSSEUS_DIR_ABS" pull --ff-only origin "$ODYSSEUS_REF"; then
    warn "Upstream update failed; continuing with the existing checkout"
  fi
}

compose_args=()
resolved_gpu_overlay=""

resolve_gpu_overlay() {
  local requested="${GPU_OVERLAY,,}"

  case "$requested" in
    ""|auto)
      if command -v nvidia-smi >/dev/null 2>&1; then
        resolved_gpu_overlay="nvidia"
      elif [[ -e /dev/kfd && -d /dev/dri ]]; then
        resolved_gpu_overlay="amd"
      else
        resolved_gpu_overlay="none"
      fi
      ;;
    none|nvidia|amd)
      resolved_gpu_overlay="$requested"
      ;;
    *)
      die "Unsupported GPU_OVERLAY=${GPU_OVERLAY} (expected auto, none, nvidia, or amd)"
      ;;
  esac
}

set_compose_args() {
  compose_args=(--env-file "$ENV_FILE" -f "$BASE_COMPOSE_FILE")
  resolve_gpu_overlay

  case "$resolved_gpu_overlay" in
    none)
      ;;
    nvidia)
      compose_args+=(-f "$ROOT_DIR/docker/gpu.nvidia.yml")
      ;;
    amd)
      compose_args+=(-f "$ROOT_DIR/docker/gpu.amd.yml")
      ;;
  esac
}

compose() {
  docker compose "${compose_args[@]}" "$@"
}

ensure_gpu_support() {
  case "$resolved_gpu_overlay" in
    nvidia)
      if ! command -v nvidia-smi >/dev/null 2>&1; then
        die "NVIDIA overlay selected, but nvidia-smi is not available on the host"
      fi
      if docker info --format '{{json .Runtimes}}' | grep -q '"nvidia"'; then
        return
      fi
      if [[ -e /etc/cdi/nvidia.yaml || -e /var/run/cdi/nvidia.yaml ]]; then
        return
      fi
      if command -v nvidia-ctk >/dev/null 2>&1; then
        die "Docker GPU support is not configured. Run 'sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker', then rerun ./stack.sh init"
      fi
      die "Docker GPU support is not configured. Install nvidia-container-toolkit, run 'sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker', then rerun ./stack.sh init"
      ;;
    amd)
      [[ -e /dev/kfd && -d /dev/dri ]] || die "AMD overlay selected, but /dev/kfd and /dev/dri are not both available"
      ;;
  esac
}

wait_for_url() {
  local name="$1"
  local url="$2"
  local attempts="${3:-60}"
  local sleep_seconds="${4:-2}"
  local i

  for ((i = 1; i <= attempts; i++)); do
    if curl -fsS --max-time 5 "$url" >/dev/null 2>&1; then
      log "$name is ready"
      return 0
    fi
    sleep "$sleep_seconds"
  done

  die "$name did not become ready at $url"
}

service_url() {
  case "$1" in
    magnet-audio) printf 'http://127.0.0.1:%s/health\n' "${AUDIO_PORT:-30007}" ;;
    mcp-hub) printf 'http://127.0.0.1:%s/status\n' "${MCP_PORT:-30008}" ;;
    chromadb) printf 'http://127.0.0.1:%s/api/v2/heartbeat\n' "${CHROMADB_PORT:-30009}" ;;
    comfyui) printf 'http://127.0.0.1:%s/system_stats\n' "${COMFYUI_PORT:-8188}" ;;
    ntfy) printf 'http://127.0.0.1:%s/\n' "${NTFY_PORT:-8091}" ;;
    odysseus) printf 'http://127.0.0.1:%s/\n' "${APP_PORT:-7000}" ;;
    ollama) printf 'http://127.0.0.1:%s/api/tags\n' "${OLLAMA_PORT:-11434}" ;;
    open-webui) printf '%s\n' "${OPEN_WEBUI_PUBLIC_URL:-http://127.0.0.1:3000}" ;;
    qdrant) printf 'http://127.0.0.1:%s/collections\n' "${QDRANT_PORT:-6333}" ;;
    searxng) printf '%s\n' "${SEARXNG_PUBLIC_URL:-http://127.0.0.1:8080/}" ;;
    *) return 1 ;;
  esac
}

wait_for_named_services() {
  local service
  local url

  for service in "$@"; do
    case "$service" in
      magnet-audio)
        url="$(service_url magnet-audio)"
        wait_for_url "MAGNeT Audio" "$url" "${AUDIO_READY_ATTEMPTS:-120}" "${AUDIO_READY_SLEEP:-5}"
        ;;
      chromadb)
        url="$(service_url chromadb)"
        wait_for_url "ChromaDB" "$url" "${CHROMADB_READY_ATTEMPTS:-60}" "${CHROMADB_READY_SLEEP:-2}"
        ;;
      mcp-hub)
        url="$(service_url mcp-hub)"
        wait_for_url "MCP hub" "$url" "${MCP_READY_ATTEMPTS:-60}" "${MCP_READY_SLEEP:-2}"
        ;;
      comfyui)
        url="$(service_url comfyui)"
        wait_for_url "ComfyUI" "$url" "${COMFYUI_READY_ATTEMPTS:-240}" "${COMFYUI_READY_SLEEP:-5}"
        ;;
      ntfy)
        url="$(service_url ntfy)"
        wait_for_url "ntfy" "$url" "${NTFY_READY_ATTEMPTS:-60}" "${NTFY_READY_SLEEP:-2}"
        ;;
      odysseus)
        url="$(service_url odysseus)"
        wait_for_url "Odysseus" "$url" "${ODYSSEUS_READY_ATTEMPTS:-90}" "${ODYSSEUS_READY_SLEEP:-2}"
        ;;
      ollama)
        url="$(service_url ollama)"
        wait_for_url "Ollama" "$url" "${OLLAMA_READY_ATTEMPTS:-60}" "${OLLAMA_READY_SLEEP:-2}"
        ;;
      open-webui)
        url="$(service_url open-webui)"
        wait_for_url "Open WebUI" "$url" "${OPEN_WEBUI_READY_ATTEMPTS:-90}" "${OPEN_WEBUI_READY_SLEEP:-2}"
        ;;
      qdrant)
        url="$(service_url qdrant)"
        wait_for_url "Qdrant" "$url" "${QDRANT_READY_ATTEMPTS:-60}" "${QDRANT_READY_SLEEP:-2}"
        ;;
      searxng)
        url="$(service_url searxng)"
        wait_for_url "SearXNG" "$url" "${SEARXNG_READY_ATTEMPTS:-60}" "${SEARXNG_READY_SLEEP:-2}"
        ;;
    esac
  done
}

wait_for_core_services() {
  wait_for_named_services chromadb qdrant searxng ollama
}

wait_for_services() {
  wait_for_named_services ntfy comfyui magnet-audio mcp-hub open-webui odysseus
}

wait_for_stack() {
  wait_for_core_services
  wait_for_services
}

http_probe_status() {
  local url="$1"
  local code

  code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "$url" 2>/dev/null || true)"
  if [[ -z "$code" || "$code" == "000" ]]; then
    printf 'down'
  else
    printf 'http %s' "$code"
  fi
}

dir_size() {
  if [[ -e "$1" ]]; then
    du -sh "$1" 2>/dev/null | awk '{print $1}'
  else
    printf '-'
  fi
}

is_service_running() {
  compose ps --services --status running | grep -Fxq "$1"
}

print_ollama_models() {
  if ! is_service_running ollama; then
    printf '  (ollama not running)\n'
    return
  fi

  compose exec -T ollama ollama list 2>/dev/null | sed 's/^/  /'
}

print_comfyui_checkpoints() {
  local checkpoint_dir="${ROOT_DIR}/${COMFYUI_RUN_DIR#./}/ComfyUI/models/checkpoints"
  local found=0
  local file

  if [[ ! -d "$checkpoint_dir" ]]; then
    printf '  (checkpoint directory missing)\n'
    return
  fi

  while IFS= read -r -d '' file; do
    found=1
    printf '  %s\n' "$(basename "$file")"
  done < <(find "$checkpoint_dir" -maxdepth 1 -type f ! -name 'put_*' -print0 2>/dev/null)

  if [[ "$found" -eq 0 ]]; then
    printf '  (no checkpoints yet)\n'
  fi
}

print_audio_outputs() {
  local output_dir="${ROOT_DIR}/${AUDIO_DATA_DIR#./}/outputs"
  local found=0
  local file

  if [[ ! -d "$output_dir" ]]; then
    printf '  (audio output directory missing)\n'
    return
  fi

  while IFS= read -r -d '' file; do
    found=1
    printf '  %s\n' "$(basename "$file")"
  done < <(find "$output_dir" -maxdepth 1 -type f -name '*.wav' -print0 2>/dev/null | sort -z | tail -z -n 5)

  if [[ "$found" -eq 0 ]]; then
    printf '  (no generated audio yet)\n'
  fi
}

print_mcp_servers() {
  if ! is_service_running mcp-hub; then
    printf '  (mcp-hub not running)\n'
    return
  fi

  compose exec -T mcp-hub mcp-hub list 2>/dev/null | sed 's/^/  /'
}

mcp_hub_exec() {
  compose up -d mcp-hub >/dev/null
  compose exec -T mcp-hub mcp-hub "$@"
}

mcp_hub_refresh() {
  if is_service_running mcp-hub; then
    compose restart mcp-hub >/dev/null
    wait_for_named_services mcp-hub
  fi
}

seed_odysseus_model_config() {
  local models_json
  local hidden_models_json
  local endpoint_id="ollama-local"
  local endpoint_name="${ODYSSEUS_OLLAMA_ENDPOINT_NAME:-Local Ollama}"
  local base_url="${ODYSSEUS_OLLAMA_BASE_URL:-http://ollama:11434/v1}"
  local default_model="${ODYSSEUS_DEFAULT_MODEL:-${OLLAMA_CHAT_MODEL:-gemma4:e4b}}"
  local search_provider="${ODYSSEUS_SEARCH_PROVIDER:-searxng}"
  local search_url="${ODYSSEUS_SEARCH_URL:-http://searxng:8080}"
  local research_search_provider="${ODYSSEUS_RESEARCH_SEARCH_PROVIDER:-$search_provider}"
  local settings_path="${ROOT_DIR}/${ODYSSEUS_DATA_DIR#./}/settings.json"
  local db_path="${ROOT_DIR}/${ODYSSEUS_DATA_DIR#./}/app.db"

  if ! is_service_running odysseus || ! is_service_running ollama; then
    warn "Skipping Odysseus model config seed because odysseus or ollama is not running"
    return
  fi

  models_json="$(compose exec -T ollama ollama list 2>/dev/null | awk 'NR > 1 {print $1}' | python3 -c 'import json, sys; print(json.dumps([line.strip() for line in sys.stdin if line.strip()]))')"
  [[ -n "$models_json" ]] || models_json='[]'
  hidden_models_json="$(python3 -c 'import json, sys; models=json.loads(sys.argv[1]); print(json.dumps([m for m in models if m.startswith("nomic-embed-text")]))' "$models_json")"

  python3 - "$db_path" "$settings_path" "$endpoint_id" "$endpoint_name" "$base_url" "$models_json" "$hidden_models_json" "$default_model" "$search_provider" "$search_url" "$research_search_provider" <<'PY'
import json
import os
import sqlite3
import sys
from datetime import datetime, timezone

db_path, settings_path, endpoint_id, endpoint_name, base_url, models_json, hidden_json, default_model, search_provider, search_url, research_search_provider = sys.argv[1:12]
models = json.loads(models_json)
hidden = json.loads(hidden_json)
timestamp = datetime.now(timezone.utc).isoformat()

conn = sqlite3.connect(db_path)
try:
    conn.execute(
        """
        INSERT INTO model_endpoints
          (id, name, base_url, api_key, is_enabled, hidden_models, cached_models, model_type, supports_tools, owner, created_at, updated_at)
        VALUES
          (?, ?, ?, NULL, 1, ?, ?, 'llm', 1, NULL, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          name=excluded.name,
          base_url=excluded.base_url,
          api_key=NULL,
          is_enabled=1,
          hidden_models=excluded.hidden_models,
          cached_models=excluded.cached_models,
          model_type='llm',
          supports_tools=1,
          owner=NULL,
          updated_at=excluded.updated_at
        """,
        (
            endpoint_id,
            endpoint_name,
            base_url,
            json.dumps(hidden) if hidden else None,
            json.dumps(models) if models else json.dumps([]),
            timestamp,
            timestamp,
        ),
    )
    conn.commit()
finally:
    conn.close()

settings = {}
if os.path.exists(settings_path):
    try:
        with open(settings_path, "r", encoding="utf-8") as fh:
            settings = json.load(fh) or {}
    except Exception:
        settings = {}

if not isinstance(settings, dict):
    settings = {}

settings["default_endpoint_id"] = endpoint_id
if default_model:
    settings["default_model"] = default_model
settings.setdefault("default_model_fallbacks", [])
settings["search_provider"] = search_provider
settings["search_url"] = search_url
settings["research_search_provider"] = research_search_provider

os.makedirs(os.path.dirname(settings_path), exist_ok=True)
with open(settings_path, "w", encoding="utf-8") as fh:
    json.dump(settings, fh, indent=2, sort_keys=True)
    fh.write("\n")
PY

  log "Seeded Odysseus model endpoint ${endpoint_name} (${base_url})"
}

print_status() {
  local service
  local url

  compose ps

  printf '\nURLs:\n'
  for service in chromadb comfyui magnet-audio mcp-hub ntfy odysseus ollama open-webui qdrant searxng; do
    url="$(service_url "$service")"
    printf '  %-10s %s [%s]\n' "$service" "$url" "$(http_probe_status "$url")"
  done

  printf '\nPersistent storage:\n'
  printf '  %-18s %s\n' 'ollama' "$(dir_size "$ROOT_DIR/${OLLAMA_DATA_DIR#./}")"
  printf '  %-18s %s\n' 'qdrant' "$(dir_size "$ROOT_DIR/${QDRANT_DATA_DIR#./}")"
  printf '  %-18s %s\n' 'mcp hub' "$(dir_size "$ROOT_DIR/${MCP_DATA_DIR#./}")"
  printf '  %-18s %s\n' 'audio' "$(dir_size "$ROOT_DIR/${AUDIO_DATA_DIR#./}")"
  printf '  %-18s %s\n' 'open-webui' "$(dir_size "$ROOT_DIR/${OPEN_WEBUI_DATA_DIR#./}")"
  printf '  %-18s %s\n' 'comfyui run' "$(dir_size "$ROOT_DIR/${COMFYUI_RUN_DIR#./}")"
  printf '  %-18s %s\n' 'comfyui hf cache' "$(dir_size "$ROOT_DIR/${COMFYUI_HF_CACHE_DIR#./}")"
  printf '  %-18s %s\n' 'odysseus data' "$(dir_size "$ROOT_DIR/${ODYSSEUS_DATA_DIR#./}")"
  printf '  %-18s %s\n' 'odysseus hf cache' "$(dir_size "$ROOT_DIR/${ODYSSEUS_HF_CACHE_DIR#./}")"

  printf '\nOllama models:\n'
  print_ollama_models

  printf '\nComfyUI checkpoints:\n'
  print_comfyui_checkpoints

  printf '\nAudio outputs:\n'
  print_audio_outputs

  printf '\nMCP servers:\n'
  print_mcp_servers
}

pull_ollama_models() {
  local model
  local existing_models
  local -a models=(
    "${OLLAMA_CHAT_MODEL:-gemma4:e4b}"
    "${OLLAMA_REASON_MODEL:-deepseek-r1:8b}"
    "${OLLAMA_CODE_MODEL:-qwen2.5-coder:7b}"
    "${OLLAMA_VISION_MODEL:-gemma4:e4b}"
    "${OLLAMA_EMBED_MODEL:-nomic-embed-text}"
  )
  declare -A seen=()

  existing_models="$(compose exec -T ollama ollama list 2>/dev/null || true)"

  for model in "${models[@]}"; do
    [[ -n "$model" ]] || continue
    if [[ -n "${seen[$model]:-}" ]]; then
      continue
    fi
    seen["$model"]=1
    if awk 'NR > 1 {print $1}' <<<"$existing_models" | grep -Fxq "$model"; then
      log "Ollama model already present: $model"
      continue
    fi
    log "Pulling Ollama model $model"
    compose exec -T ollama ollama pull "$model"
  done
}

download_comfyui_checkpoint() {
  local checkpoint_dir="${ROOT_DIR}/${COMFYUI_RUN_DIR#./}/ComfyUI/models/checkpoints"
  local legacy_checkpoint_dir="${ROOT_DIR}/${COMFYUI_DATA_DIR#./}/models/checkpoints"
  local hf_cache_dir="${ROOT_DIR}/${COMFYUI_HF_CACHE_DIR#./}"
  local source_file="${COMFYUI_MODEL_FILE:-sd_xl_base_1.0.safetensors}"
  local alias_file="${COMFYUI_MODEL_ALIAS:-model.safetensors}"

  mkdir -p "$checkpoint_dir"
  mkdir -p "$legacy_checkpoint_dir"
  mkdir -p "$hf_cache_dir"

  if [[ -s "$checkpoint_dir/$alias_file" ]]; then
    log "ComfyUI checkpoint already present at $alias_file"
    return
  fi

  if [[ -s "$checkpoint_dir/$source_file" ]]; then
    log "ComfyUI checkpoint already present at $source_file"
    ln -sf "$source_file" "$checkpoint_dir/$alias_file"
    return
  fi

  if [[ -s "$legacy_checkpoint_dir/$source_file" ]]; then
    log "Reusing existing ComfyUI checkpoint from legacy path $legacy_checkpoint_dir/$source_file"
    ln -sf "$legacy_checkpoint_dir/$source_file" "$checkpoint_dir/$source_file"
    ln -sf "$source_file" "$checkpoint_dir/$alias_file"
    return
  fi

  if [[ -s "$legacy_checkpoint_dir/$alias_file" ]]; then
    log "Reusing existing ComfyUI checkpoint from legacy path $legacy_checkpoint_dir/$alias_file"
    ln -sf "$legacy_checkpoint_dir/$alias_file" "$checkpoint_dir/$source_file"
    ln -sf "$source_file" "$checkpoint_dir/$alias_file"
    return
  fi

  log "Downloading ComfyUI checkpoint ${COMFYUI_MODEL_REPO:-stabilityai/stable-diffusion-xl-base-1.0}/$source_file"
  if [[ -n "${HF_TOKEN:-}" ]]; then
    docker run --rm \
      -e HF_TOKEN="$HF_TOKEN" \
      -e HF_HOME=/hf-cache \
      -v "$checkpoint_dir:/downloads" \
      -v "$hf_cache_dir:/hf-cache" \
      python:3.12-slim \
      sh -ceu "
        python -m pip install --quiet --no-cache-dir huggingface_hub
        hf download '${COMFYUI_MODEL_REPO:-stabilityai/stable-diffusion-xl-base-1.0}' '$source_file' --local-dir /downloads --token \"\$HF_TOKEN\"
      "
  else
    docker run --rm \
      -e HF_HOME=/hf-cache \
      -v "$checkpoint_dir:/downloads" \
      -v "$hf_cache_dir:/hf-cache" \
      python:3.12-slim \
      sh -ceu "
        python -m pip install --quiet --no-cache-dir huggingface_hub
        hf download '${COMFYUI_MODEL_REPO:-stabilityai/stable-diffusion-xl-base-1.0}' '$source_file' --local-dir /downloads
      "
  fi

  ln -sf "$source_file" "$checkpoint_dir/$alias_file"
}

init_stack() {
  ensure_gpu_support

  if [[ -f "${ROOT_DIR}/${OPEN_WEBUI_DATA_DIR#./}/webui.db" ]]; then
    warn "Open WebUI already has persisted settings; env defaults will not replace existing UI config"
  fi

  log "Using GPU overlay: $resolved_gpu_overlay"
  compose up -d --remove-orphans
  wait_for_core_services
  pull_ollama_models
  download_comfyui_checkpoint
  seed_odysseus_model_config
  compose restart comfyui
  wait_for_services

  print_status
}

download_models() {
  ensure_gpu_support

  log "Using GPU overlay: $resolved_gpu_overlay"
  compose up -d ollama comfyui
  wait_for_named_services ollama
  pull_ollama_models
  download_comfyui_checkpoint
  seed_odysseus_model_config
  if is_service_running comfyui; then
    compose restart comfyui
    wait_for_named_services comfyui
  fi
  print_status
}

main() {
  local command="${1:-help}"
  shift || true

  cd "$ROOT_DIR"
  require_command docker
  require_command git

  load_env
  prepare_directories
  ensure_checkout_exists
  set_compose_args

  if [[ $# -gt 0 && "$1" == "--" ]]; then
    shift
  fi

  case "$command" in
    up)
      ensure_gpu_support
      compose up -d "$@"
      if [[ $# -eq 0 ]]; then
        wait_for_stack
      else
        wait_for_named_services "$@"
      fi
      if is_service_running odysseus && is_service_running ollama; then
        seed_odysseus_model_config
      fi
      print_status
      ;;
    down)
      compose down "$@"
      ;;
    start)
      compose start "$@"
      ;;
    stop)
      compose stop "$@"
      ;;
    restart)
      compose restart "$@"
      ;;
    init)
      init_stack
      ;;
    models|download-models)
      download_models
      ;;
    pull)
      if [[ "${ODYSSEUS_AUTO_UPDATE,,}" == "true" ]]; then
        sync_checkout
      fi
      compose pull "$@"
      ;;
    rebuild)
      if [[ "${ODYSSEUS_AUTO_UPDATE,,}" == "true" ]]; then
        sync_checkout
      fi
      compose up -d --build --pull always "$@"
      ;;
    update)
      sync_checkout
      compose pull "$@"
      compose up -d --build --pull always --remove-orphans "$@"
      ;;
    ps)
      compose ps "$@"
      ;;
    status)
      print_status
      ;;
    logs)
      compose logs -f "$@"
      ;;
    config)
      compose config "$@"
      ;;
    sync)
      sync_checkout
      ;;
    mcp)
      [[ $# -gt 0 ]] || die "Usage: ./stack.sh mcp <list|show|install-python|install-node|register|enable|disable|remove|set-env|unset-env|endpoints> [...]"
      local mcp_subcommand="$1"
      shift
      case "$mcp_subcommand" in
        list|show|endpoints)
          mcp_hub_exec "$mcp_subcommand" "$@"
          ;;
        install-python|install-node|register|enable|disable|remove|set-env|unset-env)
          mcp_hub_exec "$mcp_subcommand" "$@"
          mcp_hub_refresh
          ;;
        *)
          die "Unsupported MCP subcommand: $mcp_subcommand"
          ;;
      esac
      ;;
    help|-h|--help)
      usage
      ;;
    *)
      compose "$command" "$@"
      ;;
  esac
}

main "$@"

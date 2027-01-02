#!/usr/bin/env bash
# =============================================================================
# Pastor-AI full install — matches the production RunPod network-volume stack
#
# One-liner (from a GPU machine with /workspace or set WORKSPACE_ROOT):
#   bash <(curl -fsSL https://raw.githubusercontent.com/Shmurdax/Pastor-AI-Server/development/install.sh)
#
# Or after cloning this repo (development = all new work; use -b master for production):
#   git clone -b development https://github.com/Shmurdax/Pastor-AI-Server.git
#   cd Pastor-AI-Server && bash install.sh
#
# Required:
#   HF_TOKEN  — Hugging Face token with access to private LoRA
#               apophaticai/qwen2.5-14b-christianai-v1
#
# Optional (tokens.env or env vars):
#   NGROK_AUTH_TOKEN, NGROK_DOMAIN, GITHUB_TOKEN, PUBLIC_API_KEY
#   CPU_ONLY=1 RUNPOD_VLLM_ENDPOINT_ID=... RUNPOD_API_KEY=...  — CPU web/db pod
#   with vLLM on RunPod Serverless (no local GPU)
#
# What this installs (native path — default, works on RunPod):
#   apt packages, Docker + NVIDIA Container Toolkit (best-effort),
#   PostgreSQL, Qdrant, Python venv, torch (cu128 or cu129 Blackwell),
#   vLLM 0.8.5 on Ada/Hopper or vLLM >=0.11 on Blackwell sm_120,
#   Qwen2.5-14B-Instruct-AWQ + Christian LoRA, Django, Cloudflare tunnel,
#   sermon RAG ingest into Qdrant collection sermon_brain
#   CPU_ONLY=1 skips NVIDIA/vLLM/LoRA and points Django at serverless vLLM.
#
# After pod restart (set this as the RunPod container start command):
#   bash /workspace/pastor-ai/onboot.sh || bash /workspace/persistent/onboot.sh
# =============================================================================
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

REPO_URL="${REPO_URL:-https://github.com/Shmurdax/Pastor-AI-Server.git}"
REPO_BRANCH="${REPO_BRANCH:-development}"

# Resolve script / repo root (supports curl|bash where BASH_SOURCE is missing)
SCRIPT_PATH="${BASH_SOURCE[0]:-}"
if [[ -n "$SCRIPT_PATH" && -f "$SCRIPT_PATH" ]]; then
  REPO_ROOT="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
else
  REPO_ROOT=""
fi

# If not running from a checkout that already has backend/, clone this repo first
if [[ -z "$REPO_ROOT" || ! -d "$REPO_ROOT/backend/app" ]]; then
  BOOTSTRAP="${BOOTSTRAP_DIR:-/tmp/Pastor-AI-Server-bootstrap}"
  echo "[*] Cloning $REPO_URL ($REPO_BRANCH) → $BOOTSTRAP"
  rm -rf "$BOOTSTRAP"
  git clone --branch "$REPO_BRANCH" --depth 1 "$REPO_URL" "$BOOTSTRAP"
  exec bash "$BOOTSTRAP/install.sh" "$@"
fi

WS="${WORKSPACE_ROOT:-/workspace/pastor-ai}"
BACKEND_DIR="$WS/backend"
FRONTEND_DIR="$WS/frontend"

resolve_frontend_build_dir() {
  local root="${1:-$FRONTEND_DIR}"
  if [[ -f "$root/build/web/index.html" ]]; then
    echo "$root/build/web"
  elif [[ -f "$root/index.html" ]]; then
    echo "$root"
  else
    echo "$root"
  fi
}
APP_DIR="$BACKEND_DIR/app"
VENV_DIR="$WS/venv"
LOG_DIR="$WS/logs"
HF_CACHE="$WS/hf_cache"
QDRANT_BIN="${QDRANT_BIN:-/workspace/bin/qdrant}"
QDRANT_STORAGE="$WS/qdrant_storage"
CONFIG_ENV="$WS/config.env"
TOKENS_ENV="$WS/tokens.env"
MARKER="$WS/.setup_complete"

# Model stack: Gemma AWQ, no LoRA. Served name stays christianai.
CHRISTIANAI_BASE_VLLM="${CHRISTIANAI_BASE_VLLM:-cyankiwi/gemma-4-26B-A4B-it-AWQ-4bit}"
VLLM_MODEL="${VLLM_MODEL:-christianai}"
VLLM_PORT="${VLLM_PORT:-8010}"
DJANGO_PORT="${DJANGO_PORT:-8000}"
QDRANT_PORT="${QDRANT_PORT:-6333}"
TUNNEL="${TUNNEL:-cloudflared}"
SKIP_INGEST="${SKIP_INGEST:-0}"
FORCE_DOCKER="${FORCE_DOCKER:-0}"
USE_DOCKER="${USE_DOCKER:-auto}"  # auto | yes | no

mkdir -p "$WS" "$LOG_DIR" "$HF_CACHE" "$QDRANT_STORAGE" "$(dirname "$QDRANT_BIN")" /workspace/tmp /workspace/.cache/pip
export PIP_CACHE_DIR="${PIP_CACHE_DIR:-/workspace/.cache/pip}"
export TMPDIR="${TMPDIR:-/workspace/tmp}"
export HF_HOME="$HF_CACHE"
export HF_HUB_ENABLE_HF_TRANSFER=0

exec > >(tee -a "$LOG_DIR/install.log") 2>&1

log()  { echo -e "\033[0;32m[✔]\033[0m $*"; }
warn() { echo -e "\033[1;33m[!]\033[0m $*"; }
die()  { echo -e "\033[0;31m[✘]\033[0m $*" >&2; exit 1; }
section() {
  echo ""
  echo "═══════════════════════════════════════"
  echo "  $*"
  echo "═══════════════════════════════════════"
}

section "Pastor-AI full install"
echo "Workspace: $WS"
echo "Repo root: $REPO_ROOT"
echo "Started:   $(date -Iseconds)"

# Load tokens.env / config if present (parser, not `source` — apostrophes in From: names)
# shellcheck source=/dev/null
source "$REPO_ROOT/scripts/load_env.sh"
if [[ -f "$TOKENS_ENV" ]]; then
  pastor_load_env_file "$TOKENS_ENV"
  log "Loaded $TOKENS_ENV"
elif [[ -f "$REPO_ROOT/tokens.env" ]]; then
  cp "$REPO_ROOT/tokens.env" "$TOKENS_ENV"
  pastor_load_env_file "$TOKENS_ENV"
fi
if [[ -f "$CONFIG_ENV" ]]; then
  pastor_load_env_file "$CONFIG_ENV"
  log "Loaded $CONFIG_ENV"
fi
# shellcheck disable=SC1091
source "$REPO_ROOT/vllm_runtime.sh"

if vllm_use_local_server; then
  [[ -n "${HF_TOKEN:-${HUGGING_FACE_HUB_TOKEN:-}}" ]] \
    || die "HF_TOKEN required (private LoRA). Create tokens.env from tokens.env.example or export HF_TOKEN=..."
else
  if [[ -z "${HF_TOKEN:-${HUGGING_FACE_HUB_TOKEN:-}}" ]]; then
    warn "HF_TOKEN empty — ok on a CPU web pod; set it on the RunPod Serverless endpoint for the private LoRA"
  fi
fi

export HF_TOKEN="${HF_TOKEN:-$HUGGING_FACE_HUB_TOKEN}"
export HUGGING_FACE_HUB_TOKEN="$HF_TOKEN"

# ---------------------------------------------------------------------------
# System packages + NVIDIA / Docker (best-effort)
# ---------------------------------------------------------------------------
section "System packages"
apt-get update -qq
apt-get install -y -qq \
  git curl wget unzip ca-certificates gnupg lsb-release \
  build-essential screen jq ffmpeg \
  python3 python3-pip python3-venv python3-dev \
  libpq-dev postgresql postgresql-contrib \
  pciutils libreoffice-writer >/dev/null

# NVIDIA driver / toolkit — skip on CPU web pods (vLLM runs on RunPod Serverless).
if vllm_cpu_only_pod; then
  log "CPU web pod — skipping NVIDIA driver / container toolkit (vLLM is remote)"
elif ! command -v nvidia-smi >/dev/null 2>&1; then
  warn "nvidia-smi missing — attempting ubuntu nvidia-driver install (may require reboot)"
  apt-get install -y -qq nvidia-driver-570 || apt-get install -y -qq nvidia-driver-535 || warn "NVIDIA driver install failed"
else
  log "GPU: $(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader | head -1)"
fi

# Docker + NVIDIA Container Toolkit (optional; native path used if daemon cannot start)
install_docker() {
  if command -v docker >/dev/null 2>&1; then
    log "Docker already installed: $(docker --version 2>/dev/null || true)"
    return 0
  fi
  log "Installing Docker Engine..."
  curl -fsSL https://get.docker.com | sh || {
    warn "get.docker.com failed — trying apt docker.io"
    apt-get install -y -qq docker.io docker-compose-v2 || return 1
  }
  systemctl enable --now docker 2>/dev/null || service docker start 2>/dev/null || true
}

install_nvidia_container_toolkit() {
  if dpkg -l nvidia-container-toolkit 2>/dev/null | grep -q ^ii; then
    log "nvidia-container-toolkit already installed"
    return 0
  fi
  log "Installing NVIDIA Container Toolkit..."
  distribution="$(. /etc/os-release; echo "${ID}${VERSION_ID}")"
  curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
    | gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg 2>/dev/null || true
  curl -fsSL "https://nvidia.github.io/libnvidia-container/${distribution}/libnvidia-container.list" 2>/dev/null \
    | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
    > /etc/apt/sources.list.d/nvidia-container-toolkit.list 2>/dev/null || true
  apt-get update -qq || true
  apt-get install -y -qq nvidia-container-toolkit 2>/dev/null || warn "nvidia-container-toolkit apt install failed"
  nvidia-ctk runtime configure --runtime=docker 2>/dev/null || true
  systemctl restart docker 2>/dev/null || true
}

install_docker || warn "Docker install skipped/failed"
if vllm_cpu_only_pod; then
  log "CPU web pod — skipping NVIDIA Container Toolkit"
else
  install_nvidia_container_toolkit || true
fi

DOCKER_OK=0
if docker info >/dev/null 2>&1; then
  DOCKER_OK=1
  log "Docker daemon is usable"
else
  warn "Docker daemon not usable on this host (common on some RunPod images)"
  warn "Continuing with NATIVE install (matches current production)"
fi

if [[ "$USE_DOCKER" == "yes" || ( "$USE_DOCKER" == "auto" && "$FORCE_DOCKER" == "1" && "$DOCKER_OK" == "1" ) ]]; then
  if [[ "$DOCKER_OK" == "1" ]]; then
    section "Docker Compose path"
    warn "Docker path is experimental vs native production; prefer native on RunPod"
    # Fall through to native for fidelity to current production unless FORCE_DOCKER=1
    if [[ "$FORCE_DOCKER" != "1" ]]; then
      warn "Set FORCE_DOCKER=1 to force compose; using native stack"
      DOCKER_OK=0
    fi
  fi
fi

# cloudflared is installed later via ensure_cloudflared_binary (also copied onto
# the persistent volume so RunPod remigrations do not cause Cloudflare 1033).

if [[ ! -x "$QDRANT_BIN" ]]; then
  log "Downloading Qdrant binary..."
  cd /tmp
  wget -q https://github.com/qdrant/qdrant/releases/latest/download/qdrant-x86_64-unknown-linux-gnu.tar.gz -O qdrant.tgz
  tar -xzf qdrant.tgz
  mv -f qdrant "$QDRANT_BIN"
  chmod +x "$QDRANT_BIN"
  rm -f qdrant.tgz
fi
log "System packages ready"

# ---------------------------------------------------------------------------
# Sync backend + frontend from this repo into the workspace
# ---------------------------------------------------------------------------
section "Sync backend + frontend into $WS"
rsync -a --delete \
  --exclude='.git' --exclude='__pycache__' --exclude='*.pyc' \
  --exclude='venv' --exclude='hf_cache' --exclude='qdrant_storage' \
  --exclude='app/uploads/' \
  "$REPO_ROOT/backend/" "$BACKEND_DIR/"
rsync -a --delete --exclude='.git' \
  "$REPO_ROOT/frontend/" "$FRONTEND_DIR/"
cp -a "$REPO_ROOT/start.sh" "$WS/start.sh"
cp -a "$REPO_ROOT/persist_runtime.sh" "$WS/persist_runtime.sh"
cp -a "$REPO_ROOT/gpu_runtime.sh" "$WS/gpu_runtime.sh"
cp -a "$REPO_ROOT/vllm_runtime.sh" "$WS/vllm_runtime.sh"
cp -a "$REPO_ROOT/apply-tokens.sh" "$WS/apply-tokens.sh"
cp -a "$REPO_ROOT/tokens.env.example" "$WS/tokens.env.example"
cp -a "$REPO_ROOT/install.sh" "$WS/install.sh"
[[ -f "$REPO_ROOT/onboot.sh" ]] && cp -a "$REPO_ROOT/onboot.sh" "$WS/onboot.sh"
if [[ -f "$REPO_ROOT/seed/ingested_catalog.dump" ]]; then
  mkdir -p "$WS/seed"
  cp -a "$REPO_ROOT/seed/ingested_catalog.dump" "$WS/seed/ingested_catalog.dump"
fi
[[ -f "$REPO_ROOT/ingest_sermons.sh" ]] && cp -a "$REPO_ROOT/ingest_sermons.sh" "$WS/ingest_sermons.sh"
[[ -f "$REPO_ROOT/clear_qdrant.sh" ]] && cp -a "$REPO_ROOT/clear_qdrant.sh" "$WS/clear_qdrant.sh"
[[ -f "$REPO_ROOT/crawl_websites.sh" ]] && cp -a "$REPO_ROOT/crawl_websites.sh" "$WS/crawl_websites.sh"
[[ -f "$REPO_ROOT/deploy_update.sh" ]] && cp -a "$REPO_ROOT/deploy_update.sh" "$WS/deploy_update.sh"
mkdir -p "$WS/scripts" "$WS/serverless"
[[ -f "$REPO_ROOT/scripts/load_env.sh" ]] && cp -a "$REPO_ROOT/scripts/load_env.sh" "$WS/scripts/load_env.sh"
[[ -f "$REPO_ROOT/scripts/check_vllm.sh" ]] && cp -a "$REPO_ROOT/scripts/check_vllm.sh" "$WS/scripts/check_vllm.sh"
[[ -f "$REPO_ROOT/scripts/check_whisper.sh" ]] && cp -a "$REPO_ROOT/scripts/check_whisper.sh" "$WS/scripts/check_whisper.sh"
[[ -f "$REPO_ROOT/scripts/git_channel.sh" ]] && cp -a "$REPO_ROOT/scripts/git_channel.sh" "$WS/scripts/git_channel.sh"
[[ -f "$REPO_ROOT/scripts/git_safe_directory.sh" ]] && cp -a "$REPO_ROOT/scripts/git_safe_directory.sh" "$WS/scripts/git_safe_directory.sh"
[[ -f "$REPO_ROOT/scripts/sync_git_channel.sh" ]] && cp -a "$REPO_ROOT/scripts/sync_git_channel.sh" "$WS/scripts/sync_git_channel.sh"
[[ -f "$REPO_ROOT/scripts/promote_to_master.sh" ]] && cp -a "$REPO_ROOT/scripts/promote_to_master.sh" "$WS/scripts/promote_to_master.sh"
[[ -f "$REPO_ROOT/scripts/pod_profile.sh" ]] && cp -a "$REPO_ROOT/scripts/pod_profile.sh" "$WS/scripts/pod_profile.sh"
[[ -f "$REPO_ROOT/scripts/isolate_dev_env.sh" ]] && cp -a "$REPO_ROOT/scripts/isolate_dev_env.sh" "$WS/scripts/isolate_dev_env.sh"
[[ -f "$REPO_ROOT/scripts/dev_pipeline.sh" ]] && cp -a "$REPO_ROOT/scripts/dev_pipeline.sh" "$WS/scripts/dev_pipeline.sh"
[[ -f "$REPO_ROOT/scripts/sync_prod_data_to_dev.sh" ]] && cp -a "$REPO_ROOT/scripts/sync_prod_data_to_dev.sh" "$WS/scripts/sync_prod_data_to_dev.sh"
[[ -f "$REPO_ROOT/scripts/deploy_steps.sh" ]] && cp -a "$REPO_ROOT/scripts/deploy_steps.sh" "$WS/scripts/deploy_steps.sh"
[[ -f "$REPO_ROOT/scripts/prod_scheduled_deploy.sh" ]] && cp -a "$REPO_ROOT/scripts/prod_scheduled_deploy.sh" "$WS/scripts/prod_scheduled_deploy.sh"
[[ -f "$REPO_ROOT/scripts/arm_prod_deploy.sh" ]] && cp -a "$REPO_ROOT/scripts/arm_prod_deploy.sh" "$WS/scripts/arm_prod_deploy.sh"
[[ -f "$REPO_ROOT/scripts/install_prod_deploy_cron.sh" ]] && cp -a "$REPO_ROOT/scripts/install_prod_deploy_cron.sh" "$WS/scripts/install_prod_deploy_cron.sh"
[[ -f "$REPO_ROOT/tokens.test.env.example" ]] && cp -a "$REPO_ROOT/tokens.test.env.example" "$WS/tokens.test.env.example"
[[ -f "$REPO_ROOT/tokens.promote.env.example" ]] && cp -a "$REPO_ROOT/tokens.promote.env.example" "$WS/tokens.promote.env.example"
[[ -f "$REPO_ROOT/serverless/create_runpod_endpoints.sh" ]] && cp -a "$REPO_ROOT/serverless/create_runpod_endpoints.sh" "$WS/serverless/create_runpod_endpoints.sh"
[[ -f "$REPO_ROOT/serverless/vllm.env.example" ]] && cp -a "$REPO_ROOT/serverless/vllm.env.example" "$WS/serverless/vllm.env.example"
[[ -f "$REPO_ROOT/serverless/whisper.env.example" ]] && cp -a "$REPO_ROOT/serverless/whisper.env.example" "$WS/serverless/whisper.env.example"
[[ -f "$REPO_ROOT/RUNPOD.md" ]] && cp -a "$REPO_ROOT/RUNPOD.md" "$WS/RUNPOD.md"
chmod +x "$WS"/*.sh "$WS/scripts/"*.sh 2>/dev/null || chmod +x "$WS"/*.sh
[[ -f "$APP_DIR/manage.py" ]] || die "manage.py missing after sync"
log "Code synced (backend + frontend + scripts)"

# ---------------------------------------------------------------------------
# PostgreSQL
# ---------------------------------------------------------------------------
section "PostgreSQL"
if [[ -f "$CONFIG_ENV" ]]; then
  pastor_load_env_file "$CONFIG_ENV"
fi
# shellcheck disable=SC1091
source "$REPO_ROOT/persist_runtime.sh"
ensure_persistent_postgres || service postgresql start 2>/dev/null || pg_ctlcluster 16 main start 2>/dev/null || pg_ctlcluster 15 main start 2>/dev/null || true
ensure_persistent_uploads
ensure_cloudflared_binary || warn "cloudflared missing; public hostname will return 1033 until it is installed"
# Restore the named-tunnel token from /workspace/persistent after remigration.
resolve_cloudflare_tunnel_token_file >/dev/null || true
if [[ -f "$WS/onboot.sh" ]]; then
  mkdir -p "$PERSIST_ROOT"
  ensure_persistent_boot_bundle || {
    cp -a "$WS/onboot.sh" "$PERSIST_ROOT/onboot.sh"
    chmod +x "$WS/onboot.sh" "$PERSIST_ROOT/onboot.sh"
  }
fi
sleep 2

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------
section "Config"
RESOLVED_VLLM_URL="$(vllm_resolved_url)"
if vllm_use_local_server; then
  VLLM_MODE_VALUE="${VLLM_MODE:-local}"
  WHISPER_DEVICE_VALUE="${WHISPER_DEVICE:-auto}"
  CHAT_TIMEOUT_VALUE="${CHAT_TIMEOUT_S:-360}"
else
  VLLM_MODE_VALUE="${VLLM_MODE:-serverless}"
  WHISPER_DEVICE_VALUE="${WHISPER_DEVICE:-cpu}"
  CHAT_TIMEOUT_VALUE="${CHAT_TIMEOUT_S:-600}"
fi
if [[ ! -f "$CONFIG_ENV" ]]; then
  DJANGO_SECRET_KEY="$(openssl rand -hex 32)"
  POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-$(openssl rand -hex 12)}"
  if [[ -z "${DJANGO_SUPERUSER_PASSWORD:-}" || "${DJANGO_SUPERUSER_PASSWORD}" == "admin123" ]]; then
    DJANGO_SUPERUSER_PASSWORD="$(openssl rand -hex 16)"
  fi
  if [[ "${REPO_BRANCH}" == "master" ]]; then
    DJANGO_DEBUG_VALUE=false
    DJANGO_ALLOWED_HOSTS_VALUE=localhost,127.0.0.1
    DJANGO_CORS_ALLOW_ALL_VALUE=false
    DJANGO_SESSION_COOKIE_SECURE_VALUE=true
    DJANGO_CSRF_COOKIE_SECURE_VALUE=true
    DJANGO_SECURE_HSTS_SECONDS_VALUE=31536000
  else
    DJANGO_DEBUG_VALUE=true
    DJANGO_ALLOWED_HOSTS_VALUE='*'
    DJANGO_CORS_ALLOW_ALL_VALUE=true
    DJANGO_SESSION_COOKIE_SECURE_VALUE=false
    DJANGO_CSRF_COOKIE_SECURE_VALUE=false
    DJANGO_SECURE_HSTS_SECONDS_VALUE=0
  fi
  cat > "$CONFIG_ENV" <<EOF
DJANGO_SECRET_KEY=${DJANGO_SECRET_KEY}
DJANGO_DEBUG=${DJANGO_DEBUG_VALUE}
DJANGO_ALLOWED_HOSTS=${DJANGO_ALLOWED_HOSTS_VALUE}
DJANGO_CORS_ALLOW_ALL_ORIGINS=${DJANGO_CORS_ALLOW_ALL_VALUE}
DJANGO_CORS_ALLOWED_ORIGINS=
DJANGO_CSRF_TRUSTED_ORIGINS=
DJANGO_SECURE_SSL_REDIRECT=false
DJANGO_SESSION_COOKIE_SECURE=${DJANGO_SESSION_COOKIE_SECURE_VALUE}
DJANGO_CSRF_COOKIE_SECURE=${DJANGO_CSRF_COOKIE_SECURE_VALUE}
DJANGO_SECURE_HSTS_SECONDS=${DJANGO_SECURE_HSTS_SECONDS_VALUE}
DJANGO_ADMIN_URL=${DJANGO_ADMIN_URL:-rB4zKwO2wTBCD3pAxRIdTWsvw0w8}
DJANGO_SUPERUSER_USERNAME=${DJANGO_SUPERUSER_USERNAME:-admin}
DJANGO_SUPERUSER_PASSWORD=${DJANGO_SUPERUSER_PASSWORD}
DJANGO_SUPERUSER_EMAIL=${DJANGO_SUPERUSER_EMAIL:-admin@localhost}
POSTGRES_DB=${POSTGRES_DB:-ai_db}
POSTGRES_USER=${POSTGRES_USER:-pastor}
POSTGRES_PASSWORD=${POSTGRES_PASSWORD}
POSTGRES_HOST=127.0.0.1
POSTGRES_PORT=5432
HF_TOKEN=${HF_TOKEN}
HUGGING_FACE_HUB_TOKEN=${HF_TOKEN}
HF_HOME=${HF_CACHE}
HF_HUB_ENABLE_HF_TRANSFER=0
VLLM_MODE=${VLLM_MODE_VALUE}
CPU_ONLY=${CPU_ONLY:-0}
VLLM_URL=${RESOLVED_VLLM_URL}
VLLM_MODEL=${VLLM_MODEL}
VLLM_PORT=${VLLM_PORT}
VLLM_MAX_MODEL_LEN=8192
VLLM_GPU_MEM_UTIL=0.90
RUNPOD_VLLM_ENDPOINT_ID=${RUNPOD_VLLM_ENDPOINT_ID:-}
RUNPOD_API_KEY=${RUNPOD_API_KEY:-}
VLLM_API_KEY=${VLLM_API_KEY:-}
CHRISTIANAI_BASE_VLLM=${CHRISTIANAI_BASE_VLLM}
CHRISTIANAI_SERVED_NAME=${VLLM_MODEL}
QDRANT_URL=http://127.0.0.1:${QDRANT_PORT}
QDRANT_BIN=${QDRANT_BIN}
QDRANT_STORAGE=${QDRANT_STORAGE}
QDRANT_COLLECTION=sermon_brain
QDRANT_VECTOR_SIZE=768
EMBEDDING_MODEL_NAME=BAAI/bge-base-en-v1.5
EMBEDDING_DEVICE=cpu
INGESTION_UPLOAD_DIR=/workspace/persistent/uploads/admin_ingestion
VIDEO_INGESTION_UPLOAD_DIR=/workspace/persistent/uploads/admin_video_ingestion
WHISPER_MODEL=base
WHISPER_DEVICE=${WHISPER_DEVICE_VALUE}
WHISPER_CACHE_DIR=/workspace/persistent/whisper
FRONTEND_BUILD_DIR="$(resolve_frontend_build_dir "$FRONTEND_DIR")"
TUNNEL=${TUNNEL}
PUBLIC_API_KEY=
CHAT_TIMEOUT_S=${CHAT_TIMEOUT_VALUE}
EOF
  log "Wrote $CONFIG_ENV"
else
  log "Keeping existing $CONFIG_ENV"
fi
ensure_django_admin_url "$CONFIG_ENV"
pastor_load_env_file "$CONFIG_ENV"
if [[ -z "${DJANGO_SUPERUSER_PASSWORD:-}" || "${DJANGO_SUPERUSER_PASSWORD}" == "admin123" ]]; then
  die "DJANGO_SUPERUSER_PASSWORD must be set in $CONFIG_ENV and must not be the published default"
fi

# Ensure DB role exists
pastor_load_env_file "$CONFIG_ENV"
su -s /bin/bash postgres -c "psql -tc \"SELECT 1 FROM pg_roles WHERE rolname='${POSTGRES_USER}'\"" | grep -q 1 \
  || su -s /bin/bash postgres -c "psql -c \"CREATE USER ${POSTGRES_USER} WITH PASSWORD '${POSTGRES_PASSWORD}' CREATEDB;\""
su -s /bin/bash postgres -c "psql -tc \"SELECT 1 FROM pg_database WHERE datname='${POSTGRES_DB}'\"" | grep -q 1 \
  || su -s /bin/bash postgres -c "psql -c \"CREATE DATABASE ${POSTGRES_DB} OWNER ${POSTGRES_USER};\""
su -s /bin/bash postgres -c "psql -c \"GRANT ALL PRIVILEGES ON DATABASE ${POSTGRES_DB} TO ${POSTGRES_USER};\"" >/dev/null

if [[ -f "$TOKENS_ENV" ]]; then
  bash "$WS/apply-tokens.sh" || true
fi
vllm_apply_config "$CONFIG_ENV"
pastor_load_env_file "$CONFIG_ENV"

# ---------------------------------------------------------------------------
# Python venv + deps
# ---------------------------------------------------------------------------
section "Python environment"
if [[ ! -x "$VENV_DIR/bin/python" ]]; then
  python3 -m venv "$VENV_DIR"
fi
# shellcheck disable=SC1091
source "$VENV_DIR/bin/activate"
pip install -q --upgrade pip
if [[ -f "$APP_DIR/requirements.txt" ]]; then
  pip install -q --cache-dir "$PIP_CACHE_DIR" -r "$APP_DIR/requirements.txt"
fi
# shellcheck disable=SC1091
source "$REPO_ROOT/gpu_runtime.sh"
gpu_detect
if vllm_use_local_server; then
  gpu_ensure_vllm_stack
  pip install -q --cache-dir "$PIP_CACHE_DIR" "huggingface_hub>=0.30.0,<1.0"
  pip uninstall -y torchcodec torch_c_dlpack_ext 2>/dev/null || true
  pip install -q --cache-dir "$PIP_CACHE_DIR" hf_transfer 2>/dev/null || true
  log "Python env ready: torch $(python -c 'import torch; print(torch.__version__)') vllm $(python -c 'import vllm; print(vllm.__version__)')"
else
  pip install -q --cache-dir "$PIP_CACHE_DIR" "huggingface_hub>=0.30.0,<1.0" || true
  log "Python env ready (CPU web pod; vLLM is remote at $(vllm_resolved_url))"
fi

# ---------------------------------------------------------------------------
# Chat model
# ---------------------------------------------------------------------------
section "Chat model"
log "Chat uses ${CHRISTIANAI_BASE_VLLM} with no LoRA. Serverless pods point RUNPOD_VLLM_ENDPOINT_ID at that worker."

# ---------------------------------------------------------------------------
# Django migrate
# ---------------------------------------------------------------------------
section "Django migrate"
cd "$APP_DIR"
export FRONTEND_BUILD_DIR="$(resolve_frontend_build_dir "$FRONTEND_DIR")"
log "Serving Flutter from $FRONTEND_BUILD_DIR"
export QDRANT_URL="http://127.0.0.1:${QDRANT_PORT}"
export VLLM_URL="$(vllm_resolved_url)"
export VLLM_API_KEY="$(vllm_resolved_api_key)"
export VLLM_MODEL
export POSTGRES_HOST=127.0.0.1
export DJANGO_DEBUG="${DJANGO_DEBUG:-true}"
export DJANGO_SECURE_SSL_REDIRECT="${DJANGO_SECURE_SSL_REDIRECT:-false}"
export DJANGO_SESSION_COOKIE_SECURE="${DJANGO_SESSION_COOKIE_SECURE:-false}"
export DJANGO_CSRF_COOKIE_SECURE="${DJANGO_CSRF_COOKIE_SECURE:-false}"
python manage.py migrate --noinput
restore_seed_ingested_catalog || true
_reset_postgres_id_sequences || true
python manage.py ensure_superuser
python manage.py collectstatic --noinput 2>/dev/null || true
log "Django ready (private admin path: /${DJANGO_ADMIN_URL:-rB4zKwO2wTBCD3pAxRIdTWsvw0w8}/  username: ${DJANGO_SUPERUSER_USERNAME:-admin}; password is in config.env)"

# ---------------------------------------------------------------------------
# Start services
# ---------------------------------------------------------------------------
section "Start services"
bash "$WS/start.sh"

# ---------------------------------------------------------------------------
# RAG ingest
# ---------------------------------------------------------------------------
if [[ "$SKIP_INGEST" != "1" ]]; then
  section "Ingest sermon RAG → sermon_brain"
  bash "$WS/ingest_sermons.sh" || warn "Ingest failed — run later: bash $WS/ingest_sermons.sh"
else
  warn "SKIP_INGEST=1 — skipping RAG ingest"
fi

date -Iseconds > "$MARKER"
section "Install complete"
echo "Workspace: $WS"
echo "Public URL: $(cat "$WS/public_url.txt" 2>/dev/null || echo '(see start.sh / cloudflared)')"
echo "After restart: bash $WS/onboot.sh || bash /workspace/persistent/onboot.sh"
echo "RunPod start command: bash /workspace/pastor-ai/onboot.sh || bash /workspace/persistent/onboot.sh"
echo "Update tokens:  nano $WS/tokens.env && bash $WS/apply-tokens.sh --restart"
log "Done $(date -Iseconds)"

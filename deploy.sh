#!/usr/bin/env bash
# ============================================================
#  MeetEdge — One-Shot Production Deployment Script
#  Target: Hostinger WHM / CentOS 7/8/Stream or RHEL-compatible
#  Run as root or sudo user.
#
#  Usage:
#    chmod +x deploy.sh
#    sudo ./deploy.sh --domain meetedge.yourdomain.com --email admin@yourdomain.com
# ============================================================
set -euo pipefail

# ── Parse args ───────────────────────────────────────────────
DOMAIN=""
EMAIL=""
SKIP_SSL=false
REPO_DIR="/opt/meetedge"

print_usage() {
  echo "Usage: $0 --domain <domain> --email <email> [--skip-ssl] [--dir <install-dir>]"
  exit 1
}

while [[ $# -gt 0 ]]; do
  case $1 in
    --domain) DOMAIN="$2"; shift 2 ;;
    --email)  EMAIL="$2";  shift 2 ;;
    --skip-ssl) SKIP_SSL=true; shift ;;
    --dir)    REPO_DIR="$2"; shift 2 ;;
    *) print_usage ;;
  esac
done

[[ -z "$DOMAIN" || -z "$EMAIL" ]] && print_usage

echo "============================================================"
echo " MeetEdge Production Deploy"
echo " Domain : $DOMAIN"
echo " Email  : $EMAIL"
echo " Dir    : $REPO_DIR"
echo "============================================================"

# ── 1. System dependencies ───────────────────────────────────
echo "[1/8] Installing system dependencies..."
yum install -y curl git wget epel-release 2>/dev/null || \
  dnf install -y curl git wget epel-release 2>/dev/null || true

# ── 2. Install Docker ────────────────────────────────────────
echo "[2/8] Installing Docker..."
if ! command -v docker &>/dev/null; then
  curl -fsSL https://get.docker.com | sh
  systemctl enable --now docker
else
  echo "  Docker already installed: $(docker --version)"
fi

# ── 3. Install Docker Compose v2 ─────────────────────────────
echo "[3/8] Installing Docker Compose v2..."
if ! docker compose version &>/dev/null; then
  COMPOSE_VER=$(curl -s https://api.github.com/repos/docker/compose/releases/latest | grep tag_name | cut -d '"' -f4)
  curl -SL "https://github.com/docker/compose/releases/download/${COMPOSE_VER}/docker-compose-linux-x86_64" \
       -o /usr/local/bin/docker-compose
  chmod +x /usr/local/bin/docker-compose
  ln -sf /usr/local/bin/docker-compose /usr/bin/docker-compose
else
  echo "  Docker Compose already installed"
fi

# ── 4. Firewall rules ────────────────────────────────────────
echo "[4/8] Opening ports 80 and 443..."
if command -v firewall-cmd &>/dev/null; then
  firewall-cmd --permanent --add-service=http
  firewall-cmd --permanent --add-service=https
  firewall-cmd --reload
elif command -v iptables &>/dev/null; then
  iptables -I INPUT -p tcp --dport 80 -j ACCEPT
  iptables -I INPUT -p tcp --dport 443 -j ACCEPT
fi

# ── 5. Project setup ─────────────────────────────────────────
echo "[5/8] Setting up project directory: $REPO_DIR"
mkdir -p "$REPO_DIR"
mkdir -p "$REPO_DIR/nginx/certs"
mkdir -p "$REPO_DIR/backend/google_credentials"
mkdir -p "$REPO_DIR/backend/keys"

# If this script lives inside the project, copy files; otherwise assume they're already there
if [[ -f "$(dirname "$0")/docker-compose.prod.yml" ]]; then
  echo "  Copying project files to $REPO_DIR..."
  rsync -a --exclude='.git' --exclude='node_modules' --exclude='__pycache__' \
        "$(dirname "$0")/" "$REPO_DIR/"
fi

cd "$REPO_DIR"

# ── 6. Environment file ──────────────────────────────────────
echo "[6/8] Checking .env.prod..."
if [[ ! -f ".env.prod" ]]; then
  if [[ -f ".env.prod.example" ]]; then
    cp .env.prod.example .env.prod
    # Auto-fill domain
    sed -i "s|YOURDOMAIN.COM|$DOMAIN|g" .env.prod
    sed -i "s|https://YOURDOMAIN.COM|https://$DOMAIN|g" .env.prod
    # Generate random SECRET_KEY
    SK=$(python3 -c "import secrets; print(secrets.token_hex(32))")
    sed -i "s|CHANGE_ME_GENERATE_RANDOM_64_CHAR_HEX|$SK|" .env.prod
    echo ""
    echo "  *** IMPORTANT: Edit .env.prod and fill in:"
    echo "      - POSTGRES_PASSWORD"
    echo "      - REDIS_PASSWORD  (and update DATABASE_URL / REDIS_URL / CELERY_* URLs)"
    echo "      - RECALL_API_KEY"
    echo "      - OPENAI_API_KEY or GROQ_API_KEY"
    echo "      - SMTP credentials"
    echo "  Then re-run: ./deploy.sh --domain $DOMAIN --email $EMAIL"
    echo ""
    echo "  Stopping here so you can configure .env.prod first."
    exit 0
  else
    echo "ERROR: .env.prod.example not found. Cannot create .env.prod." >&2
    exit 1
  fi
fi

# Update nginx.conf with actual domain
sed -i "s|YOURDOMAIN.COM|$DOMAIN|g" nginx/nginx.conf

# ── 7. SSL — get initial certificate ────────────────────────
if [[ "$SKIP_SSL" == "false" ]]; then
  echo "[7/8] Obtaining SSL certificate for $DOMAIN..."
  # Start nginx on HTTP only first (temp config for certbot challenge)
  if ! docker ps | grep meetedge-nginx &>/dev/null; then
    docker run -d --name meetedge-certbot-tmp \
      -p 80:80 \
      -v "$REPO_DIR/nginx/certs:/etc/letsencrypt" \
      -v "$REPO_DIR/nginx/webroot:/var/www/certbot" \
      nginx:alpine sh -c "mkdir -p /var/www/certbot && nginx -g 'daemon off;'" || true

    sleep 3
    docker run --rm \
      -v "$REPO_DIR/nginx/certs:/etc/letsencrypt" \
      -v "$REPO_DIR/nginx/webroot:/var/www/certbot" \
      certbot/certbot certonly \
        --webroot -w /var/www/certbot \
        -d "$DOMAIN" -d "www.$DOMAIN" \
        --email "$EMAIL" --agree-tos --non-interactive || \
      echo "  NOTE: SSL cert failed. Run with --skip-ssl if you'll manage SSL via WHM."

    docker rm -f meetedge-certbot-tmp 2>/dev/null || true
  fi
else
  echo "[7/8] Skipping SSL (--skip-ssl passed). Configure SSL via WHM or manually."
fi

# ── 8. Start services ────────────────────────────────────────
echo "[8/8] Starting MeetEdge services..."
docker compose -f docker-compose.prod.yml pull --ignore-buildable
docker compose -f docker-compose.prod.yml build --parallel
docker compose -f docker-compose.prod.yml up -d

echo ""
echo "============================================================"
echo " Waiting for backend healthcheck..."
sleep 15
docker compose -f docker-compose.prod.yml ps

echo ""
echo " MeetEdge is starting up!"
echo " Frontend : https://$DOMAIN"
echo " API docs : https://$DOMAIN/api/v1/docs"
echo ""
echo " View logs:  docker compose -f docker-compose.prod.yml logs -f"
echo " Restart:    docker compose -f docker-compose.prod.yml restart"
echo " Stop:       docker compose -f docker-compose.prod.yml down"
echo ""
echo " NEXT STEPS:"
echo "  1. Upload Google OAuth credentials to: $REPO_DIR/backend/google_credentials/credentials.json"
echo "  2. Run Google auth: docker exec -it meetedge-backend python scripts/google_auth.py"
echo "  3. Set Recall.ai webhook URL to: https://$DOMAIN/api/v1/bot/webhook"
echo "  4. Set up Docker to start on boot: systemctl enable docker"
echo "============================================================"

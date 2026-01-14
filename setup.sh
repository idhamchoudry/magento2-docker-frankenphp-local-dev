#!/usr/bin/env bash
set -euo pipefail

# =====================================================
# CONFIG — EDIT THESE
# =====================================================

MAGENTO_PUBLIC_KEY="PUBLIC_KEY_HERE"   # Magento Marketplace public key
MAGENTO_PRIVATE_KEY="PRIVATE_KEY_HERE" # Magento Marketplace private key

ADMIN_USER="admin_user"
ADMIN_PASSWORD="admin_password"
ADMIN_EMAIL="admin@example.com"

# Use HTTPS as final URL (Traefik will terminate TLS)
# Change this if you want a different local domain.
BASE_URL="https://magento-frankenphp.loc/"

# Local OpenSearch (Docker service)
ES_HOST="opensearch"
ES_USER="admin"
ES_PASS="admin"
ES_PORT="9200"
ES_ENGINE="opensearch" # or elasticsearch8

# =====================================================
# PATH
# =====================================================

PROJECT_DIR="${HOME}/Sites/magento-frankenphp"
SRC_DIR="${PROJECT_DIR}/src"

mkdir -p "${SRC_DIR}"
cd "${PROJECT_DIR}"

# =====================================================
# FAIL FAST IF MISCONFIGURED
# =====================================================
: "${MAGENTO_PUBLIC_KEY:?Set MAGENTO_PUBLIC_KEY}"
: "${MAGENTO_PRIVATE_KEY:?Set MAGENTO_PRIVATE_KEY}"
: "${BASE_URL:?Set BASE_URL (e.g. https://magento-frankenphp.loc/)}"
: "${ES_ENGINE:?Set ES_ENGINE}"
: "${ES_HOST:?Set ES_HOST (hostname only, no https://)}"
: "${ES_USER:?Set ES_USER}"
: "${ES_PASS:?Set ES_PASS}"
: "${ES_PORT:?Set ES_PORT}"

# sanitize ES_HOST
ES_HOST="${ES_HOST#http://}"
ES_HOST="${ES_HOST#https://}"
ES_HOST="${ES_HOST%%/*}"

# =====================================================
# CLEANUP OLD CADDY VOLUMES (prevent autosave issues)
# =====================================================

echo "▶ Stopping existing containers..."
docker compose down --remove-orphans 2>/dev/null || true

echo "▶ Removing old Caddy volumes (prevents autosave issues)..."
docker volume rm magento-frankenphp_caddy_config 2>/dev/null || true
docker volume rm magento-frankenphp_caddy_data 2>/dev/null || true

# =====================================================
# LOCAL TLS (mkcert) for .loc (Let's Encrypt won't work for .loc)
# =====================================================

mkdir -p traefik/dynamic traefik/certs

if ! command -v mkcert >/dev/null 2>&1; then
  echo "❌ mkcert not found. Install it first:"
  echo "   brew install mkcert && mkcert -install"
  exit 1
fi

# ensure local CA installed
mkcert -install >/dev/null 2>&1 || true

# generate cert if missing
if [ ! -f "traefik/certs/magento-frankenphp.loc.pem" ] || [ ! -f "traefik/certs/magento-frankenphp.loc-key.pem" ]; then
  echo "▶ Generating local TLS certs with mkcert..."
  mkcert -cert-file traefik/certs/magento-frankenphp.loc.pem \
         -key-file  traefik/certs/magento-frankenphp.loc-key.pem \
         magento-frankenphp.loc
fi

# Traefik TLS cert config
cat > traefik/dynamic/tls.yml <<'YAML'
tls:
  certificates:
    - certFile: /certs/magento-frankenphp.loc.pem
      keyFile: /certs/magento-frankenphp.loc-key.pem
YAML

# Traefik routing config
cat > traefik/dynamic/magento.yml <<'YAML'
http:
  routers:
    magento_http:
      entryPoints:
        - web
      rule: Host(`magento-frankenphp.loc`)
      middlewares:
        - redirect_https
      service: magento_svc

    magento_https:
      entryPoints:
        - websecure
      rule: Host(`magento-frankenphp.loc`)
      tls: {}
      middlewares:
        - forwarded_headers
      service: magento_svc

  middlewares:
    redirect_https:
      redirectScheme:
        scheme: https
        permanent: true

    forwarded_headers:
      headers:
        customRequestHeaders:
          X-Forwarded-Proto: "https"
          X-Forwarded-Port: "443"

  services:
    magento_svc:
      loadBalancer:
        servers:
          - url: "http://magento-frankenphp:80"
YAML

# =====================================================
# START DOCKER
# =====================================================

echo "▶ Building and starting Docker containers..."
docker compose up -d --build

echo "▶ Waiting for MySQL..."
for i in {1..60}; do
  if docker compose exec -T db mysqladmin ping -uroot -proot --silent >/dev/null 2>&1; then
    echo "✔ mysql is ready"
    break
  fi
  sleep 2
done

# =====================================================
# INSTALL MAGENTO INTO ./src (/app)
# =====================================================

if [ ! -f "src/bin/magento" ]; then
  echo "▶ Installing Magento 2.4.8-p3 into ./src ..."
  docker compose exec -T app bash -lc "
    set -e
    export COMPOSER_CURL_DISABLE_HTTP2=1
    export COMPOSER_PROCESS_TIMEOUT=2000
    export COMPOSER_MEMORY_LIMIT=-1
    composer config -g http-basic.repo.magento.com ${MAGENTO_PUBLIC_KEY} ${MAGENTO_PRIVATE_KEY}
    composer config -g repo.packagist composer https://repo.packagist.org
    for i in 1 2 3; do
      echo \"▶ composer create-project attempt \$i...\"
      composer create-project --repository-url=https://repo.magento.com/ \
        magento/project-community-edition=2.4.8-p3 /app --no-interaction && break
      echo \"⚠️ attempt \$i failed, retrying in 5s...\"
      sleep 5
    done
  "
else
  echo "✔ Magento already present (src/bin/magento found)."
fi

# =====================================================
# setup:install (detect OpenSearch flag style)
# =====================================================

if docker compose exec -T app bash -lc "test -f app/etc/env.php"; then
  echo "✔ Magento already installed (env.php exists). Skipping setup:install."
else
  echo "▶ Detecting search flags..."
  if docker compose exec -T app bash -lc "bin/magento setup:install --help | grep -q -- '--opensearch-host'"; then
    SEARCH_FLAGS=$(cat <<EOF
--search-engine=${ES_ENGINE} \
--opensearch-host=${ES_HOST} \
--opensearch-port=${ES_PORT} \
--opensearch-enable-auth=1 \
--opensearch-username=${ES_USER} \
--opensearch-password=${ES_PASS} \
--opensearch-index-prefix=magento
EOF
)
  else
    SEARCH_FLAGS=$(cat <<EOF
--search-engine=${ES_ENGINE} \
--elasticsearch-host=${ES_HOST} \
--elasticsearch-port=${ES_PORT} \
--elasticsearch-enable-auth=1 \
--elasticsearch-username=${ES_USER} \
--elasticsearch-password=${ES_PASS} \
--elasticsearch-index-prefix=magento
EOF
)
  fi

  echo "▶ Running Magento setup:install..."
  docker compose exec -T app bash -lc "
    bin/magento setup:install \
      --base-url=${BASE_URL} \
      --db-host=db \
      --db-name=magento \
      --db-user=magento \
      --db-password=magento \
      --backend-frontname=admin \
      --admin-firstname=Admin \
      --admin-lastname=User \
      --admin-email=${ADMIN_EMAIL} \
      --admin-user=${ADMIN_USER} \
      --admin-password='${ADMIN_PASSWORD}' \
      --language=en_US \
      --currency=USD \
      --timezone=Asia/Jakarta \
      --use-rewrites=1 \
      --session-save=redis \
      --session-save-redis-host=redis \
      --session-save-redis-db=2 \
      --cache-backend=redis \
      --cache-backend-redis-server=redis \
      --cache-backend-redis-db=0 \
      --page-cache=redis \
      --page-cache-redis-server=redis \
      --page-cache-redis-db=1 \
      ${SEARCH_FLAGS}
  "
fi

echo "▶ Installing sample data..."
docker compose exec -T app bash -lc "
  bin/magento sampledata:deploy || true
  bin/magento setup:upgrade
  bin/magento cache:flush
"

# =====================================================
# VERIFICATION
# =====================================================

echo ""
echo "=========================================="
echo "           VERIFICATION TESTS            "
echo "=========================================="
echo ""

# Wait for app to be fully ready
sleep 3

# Test 1: Internal HTTP check (Traefik -> App)
echo "▶ Test 1: Internal HTTP check (from Traefik to app)..."
echo "  Command: docker compose exec traefik wget -S -O- http://magento-frankenphp/ 2>&1 | head"
echo "  Expected: HTTP/1.1 200 or 302 (NOT 308 redirect to https://)"
echo ""
INTERNAL_RESULT=$(docker compose exec traefik wget -S -O- http://magento-frankenphp/ 2>&1 | head || true)
echo "$INTERNAL_RESULT"
echo ""

if echo "$INTERNAL_RESULT" | grep -q "308"; then
  echo "  ❌ FAIL: Still getting 308 redirect to HTTPS"
elif echo "$INTERNAL_RESULT" | grep -qE "HTTP/1\.[01] (200|302)"; then
  echo "  ✅ PASS: Internal routing works correctly"
else
  echo "  ⚠️  WARN: Unexpected response, please check manually"
fi
echo ""

# Test 2: External HTTPS check (from host)
echo "▶ Test 2: External HTTPS check (from host)..."
echo "  Command: curl -Ik https://magento-frankenphp.loc --resolve magento-frankenphp.loc:443:127.0.0.1 2>&1 | head -10"
echo "  Expected: HTTP/2 200 or 302, no timeout, no 404"
echo ""
EXTERNAL_RESULT=$(curl -Ik https://magento-frankenphp.loc --resolve magento-frankenphp.loc:443:127.0.0.1 2>&1 | head -10 || true)
echo "$EXTERNAL_RESULT"
echo ""

if echo "$EXTERNAL_RESULT" | grep -qE "HTTP/[12](\.[01])? (200|302)"; then
  echo "  ✅ PASS: External HTTPS works correctly"
elif echo "$EXTERNAL_RESULT" | grep -q "404"; then
  echo "  ❌ FAIL: Got 404 - routing issue"
elif echo "$EXTERNAL_RESULT" | grep -qi "timeout\|refused"; then
  echo "  ❌ FAIL: Connection timeout or refused"
else
  echo "  ⚠️  WARN: Unexpected response, please check manually"
fi

echo ""
echo "=========================================="
echo "                 DONE                    "
echo "=========================================="
echo ""
echo "🌐 Storefront: ${BASE_URL}"
echo "🔐 Admin: ${BASE_URL}admin"
echo "📊 Traefik dashboard: http://localhost:8081"
echo ""
echo "If tests failed, check logs with:"
echo "  docker compose logs app"
echo "  docker compose logs traefik"

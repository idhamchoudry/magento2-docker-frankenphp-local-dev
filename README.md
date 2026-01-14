# Magento + FrankenPHP + Traefik (Local Dev Stack)

Opinionated, fast, and repeatable **local development** Magento 2 stack using FrankenPHP and Traefik.
TLS is terminated at Traefik, while the app stays **plain HTTP** internally to avoid
redirect loops. The setup script provisions certificates, builds containers, installs
Magento, and validates routing in one go.

> This repository is **for local development only** and is **not intended for production** use.

## Highlights
- **FrankenPHP + Caddy** serving Magento over plain HTTP inside Docker
- **Traefik v3** terminates TLS (HTTPS) with mkcert for `.loc`
- **Stateless Caddy config** (no autosave/resume)
- **MySQL + Redis + OpenSearch** included
- **One command**: `./setup.sh`

## Requirements (Local Dev)
- Docker Desktop (macOS)
- `mkcert` installed and initialized
- `magento-frankenphp.loc` mapped to `127.0.0.1` in `/etc/hosts`

Example hosts entry:
```
127.0.0.1 magento-frankenphp.loc
```

Install mkcert (macOS):
```
brew install mkcert
mkcert -install
```

## Quick Start (Local)
```
./setup.sh
```

Before running, edit `setup.sh`:
- Set `MAGENTO_PUBLIC_KEY` and `MAGENTO_PRIVATE_KEY` (Magento Marketplace keys).
- Change `BASE_URL` if you want a different local domain.
- Update `PROJECT_DIR` if you want the repo in a different location.

If you change the domain, also update it in:
- `traefik/dynamic/magento.yml` (Host rule)
- `traefik/dynamic/tls.yml` (cert name)

What it does:
- Generates local TLS certs with mkcert
- Builds and starts Traefik + app + db + redis + opensearch
- Installs Magento
- Runs sanity checks

Storefront: `https://magento-frankenphp.loc/`  
Admin: `https://magento-frankenphp.loc/admin`

## Architecture
```
Browser (HTTPS)
   ↓
Traefik (TLS termination + routing)
   ↓ HTTP
FrankenPHP/Caddy (Magento)
   ↔ MySQL / Redis / OpenSearch
```

## Key Design Choices
- **No HTTPS inside the app container**: Caddy is forced to HTTP only.
- **Stateless Caddy**: autosave/resume disabled and config/data stored in `/tmp`.
- **Traefik handles HTTPS** for `.loc` using mkcert.

## Repository Layout
```
.
├── Caddyfile
├── Dockerfile
├── docker-compose.yml
├── setup.sh
├── src/                      # Magento codebase (place Magento project here)
└── traefik/
    ├── certs/
    └── dynamic/
        ├── tls.yml
        └── magento.yml
```

## Common Tasks

### Sample Data
```
docker compose exec app bin/magento sampledata:deploy
docker compose exec app bin/magento setup:upgrade
docker compose exec app bin/magento indexer:reindex
docker compose exec app bin/magento cache:flush
```

### Static Assets (fix unstyled frontend)
```
docker compose exec app bin/magento setup:static-content:deploy -f en_US
docker compose exec app bin/magento cache:flush
```

### Logs
```
docker compose logs app
docker compose logs traefik
```

## Troubleshooting

### 308 Redirect to HTTPS from app
Cause: Caddy autosave/resume config or unintended HTTPS behavior.  
Fix: Caddy is forced to HTTP with autosave disabled; rebuild containers:
```
docker compose down --remove-orphans
docker compose up -d --build
```

### Blank page / CSS missing / JS errors
Usually missing static assets in `pub/static`:
```
docker compose exec app bin/magento setup:static-content:deploy -f en_US
docker compose exec app bin/magento cache:flush
```

### Sample data install fails with 401
Ensure Magento repo keys are configured for composer:
```
composer config -g http-basic.repo.magento.com <PUBLIC_KEY> <PRIVATE_KEY>
```

## Credits
- [FrankenPHP](https://frankenphp.dev/)
- [Caddy](https://caddyserver.com/)
- [Traefik](https://traefik.io/)
- [Magento Open Source](https://github.com/magento/magento2)

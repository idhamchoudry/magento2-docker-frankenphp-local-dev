FROM dunglas/frankenphp:latest-php8.3

WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
    git unzip zip libzip-dev libicu-dev libxml2-dev libxslt1-dev \
    libpng-dev libjpeg62-turbo-dev libfreetype6-dev libonig-dev \
    libcurl4-openssl-dev libssl-dev \
  && rm -rf /var/lib/apt/lists/*

# Magento needs ext-ftp
RUN install-php-extensions \
    bcmath intl pdo_mysql soap sockets xsl zip opcache gd ftp

COPY --from=composer:2 /usr/bin/composer /usr/bin/composer

# Copy Caddyfile to the default location frankenphp expects
COPY Caddyfile /etc/caddy/Caddyfile

# PHP settings for Magento
RUN printf "memory_limit=2G\nmax_execution_time=1800\nzlib.output_compression=On\n" \
  > /usr/local/etc/php/conf.d/99-magento.ini

# Create entrypoint that removes autosave before starting
RUN printf '#!/bin/sh\nset -e\n# Remove autosave to force fresh config load\nrm -f /config/caddy/autosave.json 2>/dev/null || true\nrm -f /data/caddy/autosave.json 2>/dev/null || true\nrm -f /tmp/caddy-config/caddy/autosave.json 2>/dev/null || true\nrm -f /tmp/caddy-data/caddy/autosave.json 2>/dev/null || true\nexec "$@"\n' > /usr/local/bin/docker-entrypoint.sh \
  && chmod +x /usr/local/bin/docker-entrypoint.sh

ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["frankenphp", "run", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]

# Imagen de la app: Apache + PHP 8.2 con drivers de PostgreSQL.
# Preparada tanto para Docker Compose local como para Render/Railway ($PORT).
FROM php:8.2-apache

RUN apt-get update \
 && apt-get install -y --no-install-recommends libpq-dev \
 && docker-php-ext-install pdo pdo_pgsql pgsql \
 && rm -rf /var/lib/apt/lists/*

RUN mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini" \
 && echo "date.timezone = America/Mexico_City" > "$PHP_INI_DIR/conf.d/zona-horaria.ini" \
 && printf 'display_errors = Off\nlog_errors = On\nexpose_php = Off\n' > "$PHP_INI_DIR/conf.d/seguridad.ini"

RUN a2enmod rewrite headers

RUN printf '<Directory /var/www/html>\n    Header set Cache-Control "no-cache"\n</Directory>\n' \
      > /etc/apache2/conf-available/gestorix-cache.conf \
 && a2enconf gestorix-cache

COPY apache/rutas.conf /etc/apache2/conf-available/gestorix-rutas.conf
RUN a2enconf gestorix-rutas

COPY apache/rendimiento.conf /etc/apache2/conf-available/gestorix-rendimiento.conf
RUN a2enconf gestorix-rendimiento

COPY apache/seguridad.conf /etc/apache2/conf-available/gestorix-seguridad.conf
RUN a2enconf gestorix-seguridad \
 && sed -i -e 's/^ServerTokens .*/ServerTokens Prod/' -e 's/^ServerSignature .*/ServerSignature Off/' \
      /etc/apache2/conf-available/security.conf

# Copiamos la app dentro de la imagen para despliegues sin volumenes (Render/Railway).
COPY src/ /var/www/html/
COPY importador/ /var/www/importador/
COPY data/ /var/www/data/
COPY docker-entrypoint-cloud.sh /usr/local/bin/docker-entrypoint-cloud.sh
RUN chmod +x /usr/local/bin/docker-entrypoint-cloud.sh

WORKDIR /var/www
CMD ["/usr/local/bin/docker-entrypoint-cloud.sh"]

# syntax=docker/dockerfile:1
# check=skip=SecretsUsedInArgOrEnv

ARG PHP_VERSION="7.2"

# Start from php-fpm
FROM php:${PHP_VERSION}-fpm

#
# Arguments (build)
#

# linux packages to install
ARG RUNTIME_PACKAGE_DEPS="apache2 bash curl iputils-ping less libcurl4 libssh2-1 mariadb-client msmtp-mta nano rsync ssh sudo supervisor telnet unzip wget zstd"

# linux packages to add during build (only)
ARG BUILD_PACKAGE_DEPS="libcurl4-openssl-dev libjpeg-dev libpng-dev libssh2-1-dev libxml2-dev"

# PHP extensions
ARG PHP_EXT_DEPS="apcu bcmath brotli bz2 calendar curl dba exif gd gettext gmp imagick intl json ldap luasandbox mbstring mongodb mysqli opcache pdo_mysql redis shmop snmp soap sockets ssh2 vips xdebug xml xmlrpc xsl zip zstd"

# PHP extensions (from PHP_EXT_DEPS) not yet known to build on PHP >= 8.6.
# On 8.6+ these are attempted one at a time; failures are reported but don't fail the build.
# Remove an extension from this list once it's supported, so a failure breaks the build again.
ARG PHP_EXT_DEPS_UNSTABLE_86="apcu imagick redis vips xdebug xmlrpc"

#
# Build repo
#

# add install-php-extensions (legacy installer, used for PHP < 8.6)
ADD --chmod=0755 https://github.com/mlocati/docker-php-extension-installer/releases/latest/download/install-php-extensions /usr/local/bin/

# add IPE, the rewritten installer (used for PHP >= 8.6, whose images no longer ship pear/pecl).
# It understands the legacy install-php-extensions syntax.
ADD --chmod=0755 https://github.com/mlocati/install-php-extensions/releases/latest/download/install-php-extensions /usr/local/bin/ipe

# EOL Debian releases (buster for PHP 7.2, bullseye for 7.3/7.4) have moved to archive.debian.org
RUN . /etc/os-release \
    && case "$VERSION_CODENAME" in \
        stretch|buster|bullseye) \
            sed -i -e 's|deb.debian.org|archive.debian.org|g' \
                   -e 's|security.debian.org|archive.debian.org|g' \
                   /etc/apt/sources.list \
            && echo 'Acquire::Check-Valid-Until "false";' > /etc/apt/apt.conf.d/99archive ;; \
    esac

# upgrade PEAR: older PHP images (<= 8.1) ship PEAR < 1.10.18, which can't decode
# the chunked responses pecl.php.net now sends ("does not have REST info xml available").
# This must run before install-php-extensions, which uses pecl for many extensions.
# PEAR's own dependencies are installed from local tarballs (--offline) so the old,
# broken PEAR never has to fetch them from the channel itself.
# Newer images ship a fixed PEAR, and 8.6+ images don't ship PEAR at all.
RUN if [ "$(php -r 'echo PHP_VERSION_ID;')" -lt 80200 ]; then \
        mkdir -p /tmp/pear-upgrade \
        && cd /tmp/pear-upgrade \
        && for pkg in Archive_Tar-1.6.0 Console_Getopt-1.4.3 Structures_Graph-1.2.0 XML_Util-1.4.5 PEAR-1.10.18; do \
            curl -fsSL --retry 5 -o "$pkg.tgz" "https://pear.php.net/get/$pkg.tgz" || exit 1; \
        done \
        && pear install --force --offline \
            Archive_Tar-1.6.0.tgz Console_Getopt-1.4.3.tgz Structures_Graph-1.2.0.tgz XML_Util-1.4.5.tgz PEAR-1.10.18.tgz \
        && pear version \
        && cd / \
        && rm -rf /tmp/pear-upgrade; \
    fi

# install dependencies and cleanup in one step.
# PHP 8.1: mongodb >= 2.6.0 requires PHP 8.2, and install-php-extensions does not pin it, so pin 2.5.11
# PHP < 8.6: pecl's own HTTP client intermittently fails to fetch PECL's REST metadata
# from CI runners ("does not have REST xml available"). A temporary pecl wrapper downloads
# each release tarball with curl instead (see php/pecl-wrapper.sh), and the whole install is
# retried as a last resort; already-installed extensions are skipped on retry.
COPY --chmod=755 php/pecl-wrapper.sh /usr/local/sbin/pecl
RUN apt-get update -y \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        $RUNTIME_PACKAGE_DEPS \
        $BUILD_PACKAGE_DEPS \
    && if [ "$(php -r 'echo PHP_VERSION_ID;')" -ge 80600 ]; then \
        EXT_REQUIRED=""; \
        for ext in $PHP_EXT_DEPS; do \
            case " $PHP_EXT_DEPS_UNSTABLE_86 " in *" $ext "*) ;; *) EXT_REQUIRED="$EXT_REQUIRED $ext" ;; esac; \
        done; \
        ipe $EXT_REQUIRED || exit 1; \
        EXT_FAILED=""; \
        for ext in $PHP_EXT_DEPS_UNSTABLE_86; do \
            case " $PHP_EXT_DEPS " in *" $ext "*) ipe "$ext" || EXT_FAILED="$EXT_FAILED $ext" ;; esac; \
        done; \
        echo "### PHP 8.6+ optional extensions that FAILED to install:${EXT_FAILED:- none}"; \
    else \
        EXT_LIST="$PHP_EXT_DEPS"; \
        if [ "$(php -r 'echo PHP_MAJOR_VERSION . PHP_MINOR_VERSION;')" = "81" ]; then \
            EXT_LIST="$(echo " $EXT_LIST " | sed 's/ mongodb / mongodb-2.5.11 /')"; \
        fi; \
        attempt=1; \
        until install-php-extensions $EXT_LIST; do \
            [ $attempt -ge 4 ] && exit 1; \
            echo "### install-php-extensions failed (attempt $attempt), retrying in $((attempt * 30))s"; \
            sleep $((attempt * 30)); \
            attempt=$((attempt + 1)); \
        done; \
    fi \
    && rm -f /usr/local/sbin/pecl \
    && apt-get clean \
    && apt-get autoremove -y \
    && apt-get purge -y --auto-remove $BUILD_PACKAGE_DEPS \
    && rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* /usr/share/doc/* /var/log/dpkg.log

#
# Change user of www-data to :502
#
RUN groupmod -g 502 www-data
RUN usermod -u 502 -g 502 www-data
RUN chown www-data:www-data /var/www/html

#
# Apache 
#
COPY apache/apache2.conf /etc/apache2/apache2.conf
COPY apache/httpd-site.conf /etc/apache2/sites-available/000-default.conf

COPY apache/conf-available/* /etc/apache2/conf-available/
COPY apache/mods-available/* /etc/apache2/mods-available/

COPY --chmod=755 ./apache/apache2-start.sh /root/apache2-start.sh

# enable/disable mods & confis
RUN    a2enmod proxy_fcgi \
    && a2enmod actions \
    && a2enmod allowmethods \
    && a2enmod autoindex \
    && a2enmod brotli \
    && a2enmod cgi \
    && a2enmod data \
    && a2enmod dir \
    && a2enmod expires \
    && a2enmod headers \
    && a2enmod http2 \
    && a2enmod include \
    && a2enmod info \
    && a2enmod macro \
    && a2enmod mime \
    && a2enmod mime_magic \
    && a2enmod proxy_connect \
    && a2enmod proxy_http \
    && a2enmod proxy_http2 \
    && a2enmod remoteip \
    && a2enmod rewrite \
    && a2disconf localized-error-pages \
    && a2disconf other-vhosts-access-log \
    && a2disconf serve-cgi-bin \
    && a2enconf charset \
    && a2enconf server-status \
    && a2enconf php-fpm \
    && a2enconf remoteip \
    && a2enconf performance \
    && a2enconf security

# remove unused logs
RUN rm -f /var/log/apache2/access.log
RUN rm -f /var/log/apache2/error.log
RUN rm -f /var/log/apache2/other_vhosts_access.log

#
# PHP
#
COPY php/php.ini /usr/local/etc/php/php.ini
COPY php/conf.d/* /usr/local/etc/php/conf.d/

# install spx
WORKDIR /usr/lib
ADD https://github.com/NoiseByNorthwest/php-spx/archive/refs/heads/master.zip php-spx-master.zip
RUN unzip php-spx-master.zip && rm -f php-spx-master.zip
RUN mv php-spx-master php-spx
# SPX doesn't support PHP 8.6 yet: on 8.6+ a build failure disables SPX (in spx.ini) instead of failing the build
RUN cd /usr/lib/php-spx \
    && if phpize && ./configure && make && make install; then \
        echo "### SPX installed"; \
    elif [ "$(php -r 'echo PHP_VERSION_ID;')" -ge 80600 ]; then \
        sed -i 's/^extension/;extension/' /usr/local/etc/php/conf.d/spx.ini; \
        echo "### SPX FAILED to build on PHP 8.6+, disabled in spx.ini"; \
    else \
        exit 1; \
    fi

#
# PHP-FPM
#
RUN mkdir -p /var/log/php-fpm
RUN rm -f /usr/local/etc/php-fpm.d/*
COPY php-fpm/www.conf /usr/local/etc/php-fpm.d/www.conf
COPY php-fpm/php-fpm.conf /usr/local/etc/php-fpm.conf

#
# Apache exporter
#
WORKDIR /root
ADD https://github.com/Lusitaniae/apache_exporter/releases/download/v1.0.9/apache_exporter-1.0.9.linux-amd64.tar.gz apache_exporter-1.0.9.linux-amd64.tar.gz
RUN tar xfvz apache_exporter-1.0.9.linux-amd64.tar.gz
RUN mv apache_exporter-1.0.9.linux-amd64/apache_exporter /usr/bin/

#
# php-fpm exporter
#
ADD https://github.com/hipages/php-fpm_exporter/releases/download/v2.2.0/php-fpm_exporter_2.2.0_linux_amd64.tar.gz php-fpm_exporter_2.2.0_linux_amd64.tar.gz
RUN tar xfvz php-fpm_exporter_2.2.0_linux_amd64.tar.gz
RUN mv php-fpm_exporter /usr/bin/
COPY --chmod=755 ./php-fpm/php-fpm_exporter.sh /root/php-fpm_exporter.sh

#
# wwww dir
#
WORKDIR /var/www/

# secret-home
RUN rm -rf html/* secret-home/*
RUN mkdir -p ./secret-home/
COPY secret-home/* ./secret-home/
RUN chown www-data:www-data ./secret-home/

#
# MSMTP
#
COPY ./msmtp/msmtprc /usr/local/etc/msmtprc

#
# Supervisor
#
COPY ./supervisor/supervisord.conf /etc/supervisor/supervisord.conf
COPY ./supervisor/apache-and-php.conf /etc/supervisor/conf.d/apache-and-php.conf

#
# Cron via supercronic
#

# Latest releases available at https://github.com/aptible/supercronic/releases
ENV SUPERCRONIC_URL=https://github.com/aptible/supercronic/releases/download/v0.2.33/supercronic-linux-amd64 \
    SUPERCRONIC_SHA1SUM=71b0d58cc53f6bd72cf2f293e09e294b79c666d8 \
    SUPERCRONIC=supercronic-linux-amd64

RUN curl -fsSLO "$SUPERCRONIC_URL" \
 && echo "${SUPERCRONIC_SHA1SUM}  ${SUPERCRONIC}" | sha1sum -c - \
 && chmod +x "$SUPERCRONIC" \
 && mv "$SUPERCRONIC" "/usr/local/bin/${SUPERCRONIC}" \
 && ln -s "/usr/local/bin/${SUPERCRONIC}" /usr/local/bin/supercronic

RUN mkdir -p /etc/cron.minutely
RUN mkdir -p /etc/cron.5minutes
RUN mkdir -p /etc/cron.10minutes
RUN mkdir -p /etc/cron.15minutes
RUN mkdir -p /etc/cron.hourly
RUN mkdir -p /etc/cron.daily
RUN mkdir -p /etc/cron.weekly
RUN mkdir -p /etc/cron.monthly

COPY cron/crontab /etc/crontab

#
# Environment variables (runtime)
#
ENV PHP_FPM_MAX_CHILDREN=100
ENV PHP_FPM_START_SERVERS=10
ENV PHP_FPM_MIN_SPARE_SERVERS=5
ENV PHP_FPM_MAX_SPARE_SERVERS=10

ENV PHP_OPCACHE_MEMORY_CONSUMPTION=512

ENV PHP_APC_SHM_SIZE=1024M

ENV PHP_SPX_HTTP_KEY=abc123

ENV PHP_XDEBUG_ENABLE=0
ENV PHP_XDEBUG_TRIGGER=XDEBUG_TRIGGER

ENV APACHE_SECRET_HOME=/secret
ENV SECRET_HOME_USER=user
ENV SECRET_HOME_PASS=pass

ENV APACHE_DISABLE_COMPRESSION=1

ENV APACHE_LOG_NAME=www

ENV APACHE_EXTRA_SETTINGS=""

ENV MSMTP_HOST=localhost
ENV MSMTP_FROM=default@example.com

ENV REDIS_HOST=127.0.0.1:6379

# Port we'll be running on (apache)
EXPOSE 80

#
# Run supervisor
#
COPY --chmod=755 ./docker-entrypoint.sh /root/docker-entrypoint.sh
CMD ["/root/docker-entrypoint.sh"]

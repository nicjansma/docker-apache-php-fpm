#!/bin/sh

# PHP versions built when no specific version is given
PHP_VERSIONS="7.2 7.3 7.4 8.1 8.2 8.3 8.4 8.5 8.6"

# build_version <php version> [tag suffix]
build_version() {
    PHP_VERSION=$1
    TAG_SUFFIX=$2

    if [ "$(uname -s)" = "Darwin" ]; then
        # multi-platform (macOS)
        docker buildx build -t apache-php-fpm:$PHP_VERSION --platform linux/amd64,linux/arm64 --load -f Dockerfile --build-arg PHP_VERSION=$PHP_VERSION . || return 1
    else
        docker build -t apache-php-fpm:$PHP_VERSION -f Dockerfile --build-arg PHP_VERSION=$PHP_VERSION . || return 1
    fi

    docker tag apache-php-fpm:$PHP_VERSION apache-php-fpm:$PHP_VERSION$TAG_SUFFIX
}

# Specific version
if [ ! -z "$1" ]; then
    build_version "$1" "$2"
    exit 1
fi

# All versions
for PHP_VERSION_ITEM in $PHP_VERSIONS; do
    build_version "$PHP_VERSION_ITEM"
done

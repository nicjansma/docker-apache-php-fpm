#!/bin/bash

# PHP versions pushed when no specific version is given
PHP_VERSIONS="7.2 7.3 7.4 8.1 8.2 8.3 8.4 8.5 8.6"

# push_version <php version> [tag suffix]
push_version() {
    PHP_VERSION=$1
    TAG_SUFFIX=$2

    docker push nicjansma/apache-php-fpm:$PHP_VERSION$TAG_SUFFIX
}

# Specific version
if [ ! -z "$1" ]; then
    push_version "$1" "$2"
    exit 1
fi

# All versions
for PHP_VERSION_ITEM in $PHP_VERSIONS; do
    push_version "$PHP_VERSION_ITEM"
done

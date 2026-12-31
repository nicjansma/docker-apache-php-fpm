#!/bin/sh
#
# Build-time wrapper around pecl, installed ahead of the real one in PATH
# while install-php-extensions runs (PHP < 8.6 only), then removed.
#
# install-php-extensions runs "pecl install <name>" or "pecl install <name>-<version>",
# which makes PEAR's own HTTP client fetch PECL's REST metadata. From CI runners that
# intermittently fails ("does not have REST xml available") even when curl to the same
# host works.
#
# Instead, resolve the version (if not given) and download the release tarball with
# curl (with retries), then have pecl install it from the local file, so PEAR never
# touches the network. Anything else (paths, other commands) goes to the real pecl.
#
REAL_PECL=/usr/local/bin/pecl

# curl with retries (old curl in PHP 7.x images lacks --retry-all-errors, so loop too)
fetch() {
    fetch_attempt=1
    until curl -fsSL --retry 3 --retry-delay 5 --connect-timeout 15 -o "$2" "$1"; do
        if [ "$fetch_attempt" -ge 5 ]; then
            echo "pecl-wrapper: failed to download $1" >&2
            return 1
        fi
        echo "pecl-wrapper: download of $1 failed (attempt $fetch_attempt), retrying" >&2
        sleep $((fetch_attempt * 10))
        fetch_attempt=$((fetch_attempt + 1))
    done
}

# Pick the newest release at least as stable as $3 (default: stable) whose package.xml
# allows the running PHP version, the same choice "pecl install <name>[-<state>]" makes.
resolve_version() {
    resolve_dir="$2"
    fetch "https://pecl.php.net/rest/r/$1/allreleases.xml" "$resolve_dir/allreleases.xml" || return 1
    for resolve_v in $(php -r '
        $rank = array("snapshot" => 0, "devel" => 1, "alpha" => 2, "beta" => 3, "stable" => 4);
        $min = $rank[$argv[2]];
        $x = simplexml_load_file($argv[1]);
        foreach ($x->r as $r) {
            $s = (string) $r->s;
            if (isset($rank[$s]) && $rank[$s] >= $min) { echo $r->v, "\n"; }
        }
    ' "$resolve_dir/allreleases.xml" "${3:-stable}"); do
        fetch "https://pecl.php.net/rest/r/$1/package.$resolve_v.xml" "$resolve_dir/package.xml" || return 1
        if php -r '
            $x = simplexml_load_file($argv[1]);
            $php = $x->dependencies->required->php;
            if ((string) $php->min !== "" && version_compare(PHP_VERSION, (string) $php->min, "<")) exit(1);
            if ((string) $php->max !== "" && version_compare(PHP_VERSION, (string) $php->max, ">")) exit(1);
            foreach ($php->exclude as $e) { if (version_compare(PHP_VERSION, (string) $e, "==")) exit(1); }
            exit(0);
        ' "$resolve_dir/package.xml"; then
            echo "$resolve_v"
            return 0
        fi
    done
    echo "pecl-wrapper: no ${3:-stable} release of $1 supports PHP $(php -r 'echo PHP_VERSION;')" >&2
    return 1
}

if [ "$#" -eq 2 ] && [ "$1" = "install" ]; then
    case "$2" in
        */*|*.tgz|*.tar|*.xml)
            ;;
        *)
            name=$(printf '%s' "${2%%-*}" | tr '[:upper:]' '[:lower:]')
            dir=$(mktemp -d)
            if [ "${2%%-*}" = "$2" ]; then
                version=$(resolve_version "$name" "$dir") || { rm -rf "$dir"; exit 1; }
            else
                version="${2#*-}"
                # "<name>-<state>" asks for the newest release at least that stable
                case "$version" in
                    stable|beta|alpha|devel|snapshot)
                        version=$(resolve_version "$name" "$dir" "$version") || { rm -rf "$dir"; exit 1; } ;;
                esac
            fi
            # the release record has the download URL, with the package's real
            # capitalization (e.g. LuaSandbox), which the /get/ URL is sensitive to
            fetch "https://pecl.php.net/rest/r/$name/$version.xml" "$dir/release.xml" || { rm -rf "$dir"; exit 1; }
            url="$(php -r 'echo simplexml_load_file($argv[1])->g;' "$dir/release.xml").tgz"
            fetch "$url" "$dir/$name-$version.tgz" || { rm -rf "$dir"; exit 1; }
            echo "pecl-wrapper: installing $name-$version from $url"
            "$REAL_PECL" install "$dir/$name-$version.tgz"
            rc=$?
            rm -rf "$dir"
            exit $rc
            ;;
    esac
fi

exec "$REAL_PECL" "$@"

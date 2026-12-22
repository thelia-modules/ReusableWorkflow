#!/usr/bin/env bash
# Builds a shop the way a new user does (composer create-project thelia/thelia-project, the
# latest published core and modules), with the module under test replacing its published copy,
# installs it and activates the module. With --no-install, stops once the packages are in place.
# Usage: published-shop.sh <module-dir> <shop-dir> [--no-install]
set -euo pipefail
module_dir=$(realpath "$1")
shop_dir=$2
install=${3:-}
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"

package=$(module_package "$module_dir")
version=$(module_version "$module_dir")
code=$(module_code "$module_dir")
echo "module $code, package $package, version $version"

# When the published shop itself no longer resolves (a security advisory blocks a dependency of a
# bundled module), the release that repairs it could never turn green: the project is then created
# without its packages, and they are resolved below with the checkout in place. Any other cause
# still fails there.
if ! composer create-project thelia/thelia-project "$shop_dir" --no-progress; then
    echo "::warning::the published shop does not install without $package $version; resolving it again with this checkout in place"
    rm -rf "$shop_dir"
    composer create-project thelia/thelia-project "$shop_dir" --no-progress --no-install
fi
cd "$shop_dir"

# The checkout comes first among the repositories, under the version of its module.xml: Composer
# takes it over the Packagist release of the same version and resolves its composer.json against
# the published core, as a real install of that version would.
php -r '
    [, $url, $package, $version] = $argv;
    $composer = json_decode(file_get_contents("composer.json"), true, 512, JSON_THROW_ON_ERROR);
    $repositories = array_values($composer["repositories"] ?? []);
    array_unshift($repositories, ["type" => "path", "url" => $url, "options" => ["symlink" => false, "versions" => [$package => $version]]]);
    $composer["repositories"] = $repositories;
    file_put_contents("composer.json", json_encode($composer, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR).PHP_EOL);
' "$module_dir" "$package" "$version"

# A new major version of a module the published skeleton already requires cannot satisfy its
# constraint (^2.4 against 3.0.0) until a skeleton release follows. The checkout is then
# required under an alias inside the major the skeleton holds: the code under test is still
# installed and checked against the published core.
published=$(composer show "$package" --format=json 2>/dev/null | php -r '
    $show = json_decode(stream_get_contents(STDIN), true);
    echo ltrim((string) ($show["versions"][0] ?? ""), "v");
' || true)
requirement="$package:$version"
if [ -n "$published" ] && [ "${version%%.*}" -gt "${published%%.*}" ]; then
    requirement="$package:$version as ${published%%.*}.999.999"
    echo "::notice::$package $version is a new major version; the published skeleton holds $published, so it is required as ${published%%.*}.999.999 until the skeleton requires ^${version%%.*}"
fi

composer require "$requirement" --with-all-dependencies --no-progress
composer show 'thelia/*'

installed="vendor/thelia/modules/$code"
if ! cmp -s "$module_dir/Config/module.xml" "$installed/Config/module.xml"; then
    echo "::error::$installed is not the checkout under test"
    exit 1
fi
[ "$install" = --no-install ] && exit 0

php bin/install \
    --frontoffice_theme=flexy --backoffice_theme=default-twig \
    --pdf_theme=default --email_theme=default \
    --with-demo --with-admin \
    --admin_login=thelia --admin_password=thelia \
    --admin_first_name=Admin --admin_last_name=User \
    --admin_email=admin@example.com

activate_module "$code"

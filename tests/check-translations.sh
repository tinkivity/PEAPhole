#!/bin/bash
# Checks that the template for translations has all texts of the interface. With --update, writes it.
set -euo pipefail
cd "$(dirname "$0")/.."

# LuCI's own scanner
COMMIT=eb5f9cd59706ec37c3b49a28b1bd38b8058363d4
SHA256=a1823d1fdd942f31a105e1e53b401e146bc10527f231e016930b1a5123ef21d3
SCANNER=${XDG_CACHE_HOME:-$HOME/.cache}/peaphole-tests/i18n-scan-$COMMIT.pl
APP=luci-app-peaphole
POT=$APP/po/templates/peaphole.pot

if [ ! -f "$SCANNER" ]; then
	mkdir -p "$(dirname "$SCANNER")"
	curl -fsSL --retry 3 -o "$SCANNER.part" "https://raw.githubusercontent.com/openwrt/luci/$COMMIT/build/i18n-scan.pl"
	echo "$SHA256  $SCANNER.part" | sha256sum -c --quiet -
	mv "$SCANNER.part" "$SCANNER"
fi

mkdir -p build
if ! command -v xgettext >/dev/null; then
	echo "xgettext is missing. Install gettext" >&2
	exit 1
fi
warnings=$(cd "$APP" && perl "$SCANNER" htdocs root 2>&1 >../build/peaphole.pot) || {
	echo "$warnings" >&2
	exit 1
}
if [ -n "$warnings" ]; then
	echo "$warnings" >&2
	exit 1
fi
if [ "${1:-}" = --update ]; then
	mkdir -p "$(dirname "$POT")"
	cp build/peaphole.pot "$POT"
fi
# Line numbers may differ
if ! diff <(grep -v '^#' "$POT") <(grep -v '^#' build/peaphole.pot); then
	echo "Run tests/check-translations.sh --update" >&2
	exit 1
fi

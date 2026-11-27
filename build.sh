#!/bin/sh
# Packs the mod into dist/EvenMoreHustlers.zip (file entries only, no folder entries).
set -e
cd "$(dirname "$0")"
mkdir -p dist
rm -f dist/EvenMoreHustlers.zip
zip -q -r -D -X dist/EvenMoreHustlers.zip EvenMoreHustlers
unzip -l dist/EvenMoreHustlers.zip

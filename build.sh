#!/bin/sh
# Packs the mod into dist/Hustle2v2.zip (file entries only, no folder entries).
set -e
cd "$(dirname "$0")"
mkdir -p dist
rm -f dist/Hustle2v2.zip
zip -q -r -D -X dist/Hustle2v2.zip Hustle2v2
unzip -l dist/Hustle2v2.zip

#!/bin/bash
set -e

echo "Bundling React app to a single HTML artifact..."

if ! command -v pnpm &> /dev/null; then
  echo "Error: pnpm is required but was not found on PATH."
  echo "  Install pnpm (for example: corepack enable pnpm) and rerun this script."
  exit 1
fi

if [ ! -f "package.json" ] || [ ! -f "index.html" ]; then
  echo "Error: run this from the project root (needs package.json and index.html)."
  exit 1
fi

if ! grep -q "viteSingleFile" vite.config.ts 2>/dev/null; then
  echo "Error: vite.config.ts does not use vite-plugin-singlefile; create the project with init-artifact.sh."
  exit 1
fi

rm -rf dist bundle.html
pnpm exec tsc -b
pnpm exec vite build
cp dist/index.html bundle.html

# Anything besides index.html in dist would be a file the single HTML cannot see.
extra=$(find dist -type f ! -name index.html ! -name '*.svg' ! -name '*.ico' | head -5)
if grep -qE '(src|href)="/?assets/' bundle.html; then
  echo "Error: bundle.html still references external assets:"
  grep -oE '(src|href)="/?assets/[^"]+"' bundle.html | head -5
  exit 1
fi
[ -n "$extra" ] && echo "Note: dist also contains unreferenced files (from public/): $extra"

FILE_SIZE=$(du -h bundle.html | cut -f1)
echo "Bundle complete: bundle.html ($FILE_SIZE)"

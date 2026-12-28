#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
platforms=(android ios macos windows web)
missing=()
for platform in "${platforms[@]}"; do
  if [[ ! -e "$platform" ]]; then
    missing+=("$platform")
  fi
done
if (( ${#missing[@]} == 0 )); then
  exit 0
fi

version=$(flutter --version)
if [[ ! "$version" =~ Flutter[[:space:]]3\.50\.4[[:space:]] || ! "$version" =~ Dart[[:space:]]3\.14\.4([[:space:]]|$) ]]; then
  echo 'Requires Flutter 3.50.4 / Dart 3.14.4' >&2
  exit 1
fi
mkdir -p .dart_tool
temp=$(mktemp -d "$PWD/.dart_tool/scaffold.XXXXXXXX")
trap 'find "$temp" -depth -delete' EXIT
flutter create --platforms=android,ios,macos,windows,web \
  --org com.kevinlin --project-name linverse_app --no-pub "$temp/app"
for platform in "${missing[@]}"; do
  cp -R "$temp/app/$platform" "./$platform"
done
if [[ ! -e .metadata ]]; then
  cp "$temp/app/.metadata" .metadata
fi

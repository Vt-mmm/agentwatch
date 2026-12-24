#!/usr/bin/env bash
# CI: turns the packages in $1/release into a release signed with a throwaway
# key, laid out as GitHub serves it, and writes a copy of the installer that
# carries that key. The checkout itself keeps its own release key.
set -euo pipefail
work="$1"; source="$(cd "$(dirname "$0")/../.." && pwd)"
version="$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' "$source/windows/Directory.Build.props")"
copy="$work/source"
mkdir -p "$copy/scripts" "$copy/windows" "$work/releases"
cp "$source/scripts/windows-release.py" "$copy/scripts/"
sed "s/\(function Get-AgentWatchReleaseKey { return '\)[^']*/\1NOT-SET/" "$source/windows/install.ps1" > "$copy/windows/install.ps1"
echo NOT-SET > "$copy/windows/release-public-key.txt"
python "$copy/scripts/windows-release.py" keygen --key "$work/throwaway.pem" --no-passphrase
mv "$work/release" "$work/releases/windows-v$version"
python "$copy/scripts/windows-release.py" sign-folder "$work/releases/windows-v$version" "$version" --key "$work/throwaway.pem"
cp "$copy/windows/install.ps1" "$work/signed-install.ps1"
if [ -n "${GITHUB_ENV:-}" ]; then
  echo "AGENTWATCH_TEST_VERSION=$version" >> "$GITHUB_ENV"
  # curl.exe, which the installer downloads with, reads file URLs.
  echo "AGENTWATCH_RELEASE_BASE=file:///$(cygpath -m "$work" 2>/dev/null || echo "${work#/}")/releases" >> "$GITHUB_ENV"
fi

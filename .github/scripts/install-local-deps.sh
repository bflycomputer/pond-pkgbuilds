#!/usr/bin/env bash
set -euo pipefail

if (($# != 1)); then
  printf 'usage: install-local-deps.sh <package-directory>\n' >&2
  exit 2
fi

repo_root="$(git rev-parse --show-toplevel)"
declare -A pkg_dirs=()
declare -A visited=()
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

while IFS= read -r pkgbuild; do
  dir="${pkgbuild#./}"
  dir="${dir%/PKGBUILD}"
  while IFS= read -r pkgname; do
    [[ -n "$pkgname" ]] && pkg_dirs["$pkgname"]="$dir"
  done < <(
    cd "$repo_root/$dir" &&
      makepkg --printsrcinfo | awk '$1 == "pkgname" && $2 == "=" { print $3 }'
  )
done < <(cd "$repo_root" && find . -type f -name PKGBUILD -not -path './.git/*' | LC_ALL=C sort)

install_deps_for() {
  local pkg_dir="$1"
  local stack="${2:-}"
  if [[ ":$stack:" == *":$pkg_dir:"* ]]; then
    printf 'error: cyclic local package dependency involving %s\n' "$pkg_dir" >&2
    exit 1
  fi
  [[ -n "${visited[$pkg_dir]:-}" ]] && return 0

  mapfile -t deps < <(
    cd "$repo_root/$pkg_dir" &&
      makepkg --printsrcinfo |
      awk '$1 ~ /^(depends|depends_x86_64|makedepends|makedepends_x86_64|checkdepends|checkdepends_x86_64)$/ && $2 == "=" { print $3 }' |
      sed -E 's/[<>=].*$//' |
      LC_ALL=C sort -u
  )

  for dep in "${deps[@]}"; do
    [[ -n "$dep" ]] || continue
    if pacman -Qq "$dep" >/dev/null 2>&1 || pacman -Sp "$dep" >/dev/null 2>&1; then
      continue
    fi
    local dep_dir="${pkg_dirs[$dep]:-}"
    if [[ -n "$dep_dir" && "$dep_dir" != "$pkg_dir" ]]; then
      install_deps_for "$dep_dir" "$stack:$pkg_dir"
      if ! pacman -Qq "$dep" >/dev/null 2>&1; then
        local art_dir="$tmp_dir/${dep_dir//\//__}"
        (cd "$repo_root" && .github/scripts/build-package.sh "$dep_dir" "$art_dir")
        sudo pacman -U --noconfirm "$art_dir"/*.pkg.tar.*
      fi
    fi
  done

  visited["$pkg_dir"]=1
}

install_deps_for "$1"

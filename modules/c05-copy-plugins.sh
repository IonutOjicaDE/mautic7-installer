#!/bin/bash

PLUGIN_INSTALL_REPORT=''
[[ -z "$RESTORE_BACKUP" ]] || return 0

PLUGIN_INSTALL_REPORT=$(
  set -e
  umask 022
  shopt -s nullglob
  export GIT_TERMINAL_PROMPT=0

  github_plugins=(
    'wieslawgolec/plugin-filesystem-queue'
    'pm-pmaas/etailors_amazon_ses'
  )

  plugin_dir="$MAUTIC_FOLDER/plugins"
  [[ -d "$plugin_dir" && ! -L "$plugin_dir" ]] || fail "Invalid plugin directory: $plugin_dir"
  stage=$(mktemp -d -- "$plugin_dir/.install-plugins.XXXXXX")
  trap 'rm -rf -- "$stage"' EXIT

  publish_plugin() {
    local source=$1 directory=$2 description=$3 destination
    destination="$plugin_dir/$directory"
    if [[ ! -e "$destination" && ! -L "$destination" ]]; then
      mv -nT -- "$source" "$destination"
    fi
    if [[ -d "$source" ]]; then
      printf 'Skipped %s: plugins/%s already exists.\n' "$description" "$directory"
    else
      printf 'Installed %s in plugins/%s.\n' "$description" "$directory"
    fi
  }

  if [[ -n "$PLUGIN_SOURCE" ]]; then
    bundles=("$PLUGIN_SOURCE"/*Bundle)
    (( ${#bundles[@]} > 0 )) || fail 'No plugin bundle directories found.'
    for bundle in "${bundles[@]}"; do
      [[ -d "$bundle" && ! -L "$bundle" ]] || fail "Invalid bundle directory: $bundle"
      directory=${bundle##*/}
      cp -R -- "$bundle" "$stage/$directory"
      publish_plugin "$stage/$directory" "$directory" "$directory (local)"
    done
  fi

  git init --quiet "$stage/git"
  index=0
  for repository in "${github_plugins[@]}"; do
    [[ "$repository" =~ ^[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+$ ]] ||
      fail "Invalid GitHub plugin repository: $repository"
    url="https://github.com/$repository.git"

    # Normalize an optional v prefix before sorting versions. Ignore prerelease tags.
    tags=$(git ls-remote --tags --refs "$url") || fail "Could not list tags for $repository"
    latest=$(awk '$2 ~ /^refs\/tags\/v?[0-9]+\.[0-9]+\.[0-9]+$/ {
      version = $2
      sub(/^refs\/tags\/v?/, "", version)
      print version, $1, $2
    }' <<< "$tags" | LC_ALL=C sort -k1,1V | tail -n 1)
    if [[ -n "$latest" ]]; then
      read -r version object ref <<< "$latest"
      description="$repository ${ref#refs/tags/}"
    else
      # Some plugin repositories publish code without version tags.
      object=HEAD
      description="$repository (default branch, no stable tag)"
    fi

    printf 'Downloading %s...\n' "$description" >&2
    git -C "$stage/git" fetch --quiet --no-tags --depth=1 "$url" "$object" ||
      fail "Could not download plugin: $description"
    commit=$(git -C "$stage/git" rev-parse --verify 'FETCH_HEAD^{commit}')
    index=$((index + 1))
    extracted="$stage/plugin-$index"
    mkdir -- "$extracted"
    git -C "$stage/git" archive "$commit" |
      tar -x --no-same-owner --no-same-permissions -C "$extracted"

    bundle_files=("$extracted"/*Bundle.php)
    (( ${#bundle_files[@]} == 1 )) ||
      fail "Expected one root *Bundle.php in $repository, found ${#bundle_files[@]}."
    bundle_file=${bundle_files[0]}
    directory=${bundle_file##*/}
    directory=${directory%.php}
    [[ -f "$bundle_file" && ! -L "$bundle_file" &&
       "$directory" =~ ^[A-Za-z_][A-Za-z0-9_]*Bundle$ ]] ||
      fail "Invalid bundle file in $repository: $directory.php"
    grep -Eq "^[[:space:]]*((abstract|final|readonly)[[:space:]]+)*class[[:space:]]+$directory([[:space:]{]|$)" "$bundle_file" ||
      fail "Expected class $directory in $repository/$directory.php"
    publish_plugin "$extracted" "$directory" "$description ($commit)"
  done
)

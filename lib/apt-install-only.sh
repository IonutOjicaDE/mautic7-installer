#!/bin/bash
# APT invokes this hook before unpacking provisioning packages.
set -euo pipefail
declare -A installed=()
records=$(dpkg-query -W -f='${Package}\t${Architecture}\t${Version}\t${db:Status-Status}\n')
while IFS=$'\t' read -r name arch version status; do
    [[ $status == installed ]] || continue
    installed[$name:$arch]=$version
done <<< "$records"

while IFS= read -r deb; do
    [[ $deb == /*.deb ]] || exit 1
    fields=$(dpkg-deb --show --showformat='${Package}\t${Architecture}\t${Version}\n' "$deb")
    IFS=$'\t' read -r name arch version <<< "$fields"
    [[ -n $name && -n $arch && -n $version ]] || exit 1
    current=${installed[$name:$arch]:-${installed[$name:all]:-}}
    if [[ -n $current && $current != "$version" ]]; then
        printf 'Provisioning would change installed package %s; update it manually before retrying.\n' "$name" >&2
        exit 1
    fi
done

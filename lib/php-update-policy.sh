#!/bin/bash
# Reject APT plans that change anything outside the approved package list.
mi_php_validate_simulation() {
    local simulation=$1; shift
    local line action package item found
    while IFS= read -r line; do
        read -r action package _ <<< "$line"
        case $action in
            Remv|Purg) echo "Package removal rejected: $package" >&2; return 1;;
            Inst|Conf)
                found=0
                for item in "$@"; do [[ ${item%%=*} != "$package" ]] || found=1; done
                (( found )) || { echo "Unapproved dependency: $package" >&2; return 1; };;
        esac
    done <<< "$simulation"
    return 0
}

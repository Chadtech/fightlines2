#!/bin/sh

node_major=$(cat "$(dirname "$0")/../.nvmrc") || exit 1

is_project_node() {
    [ -x "$1" ] && "$1" -e \
        'process.exit(process.versions.node.split(".")[0] === process.argv[1] ? 0 : 1)' \
        "$node_major" 2>/dev/null
}

nvm_node() (
    export NVM_DIR="${NVM_DIR:-${HOME:-}/.nvm}"
    [ -s "$NVM_DIR/nvm.sh" ] || exit 1
    . "$NVM_DIR/nvm.sh" --no-use
    nvm which "$node_major"
)

# Respect an active Node of the right major. Otherwise try the project's nvm
# installation before looking farther down PATH for another matching binary.
if node_path=$(command -v node) && is_project_node "$node_path"; then
    dirname "$node_path"
    exit 0
fi
if node_path=$(nvm_node 2>/dev/null) && is_project_node "$node_path"; then
    dirname "$node_path"
    exit 0
fi

set -f
IFS=:
for dir in $PATH; do
    if [ -n "$dir" ] && is_project_node "$dir/node"; then
        printf '%s\n' "$dir"
        exit 0
    fi
done

printf 'FightLines requires Node.js %s. With nvm, run nvm install and nvm use.\n' "$node_major" >&2
exit 1

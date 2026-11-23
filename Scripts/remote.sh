#!/bin/bash
# Sync this project to a build Mac and run a command there.
# Usage: DIRECTOR_MAC=user@host [DIRECTOR_MAC_KEY=~/.ssh/key] Scripts/remote.sh "<command>"
set -e
cd "$(dirname "$0")/.."
HOST=${DIRECTOR_MAC:?set DIRECTOR_MAC=user@host}
KEY=${DIRECTOR_MAC_KEY:-$HOME/.ssh/id_ed25519}
rsync -az --delete --exclude .build --exclude xcuserdata -e "ssh -i $KEY -o IdentitiesOnly=yes" ./ "$HOST:DirectorBuild/"
ssh -i "$KEY" -o IdentitiesOnly=yes "$HOST" "cd ~/DirectorBuild && $1"

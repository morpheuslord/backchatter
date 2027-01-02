#!/usr/bin/env bash
# Gets punkfab/circuit-skills at a fixed commit, and prints the folder it is in.
# The repository has no licence, so Backchatter links to it instead of holding a copy.
set -euo pipefail
commit=d6f1ae46915f3bd223dbdf44cb58d965cdbfb0c3
to=${XDG_CACHE_HOME:-$HOME/.cache}/circuit-skills-$commit
if [ ! -f "$to/.complete" ]; then
  rm -rf "$to"
  git init -q "$to"
  git -C "$to" fetch -q --depth 1 https://github.com/punkfab/circuit-skills "$commit"
  git -C "$to" checkout -q FETCH_HEAD
  touch "$to/.complete"
fi
echo "$to"

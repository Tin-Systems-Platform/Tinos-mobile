#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

# Stage parent-repository paths individually. Pathspec exclusions are not safe
# here: `git add .` may descend into a submodule before applying the exclusion.
declare -A submodule_paths=()
while IFS= read -r submodule_path; do
    [[ -n "$submodule_path" ]] || continue
    submodule_paths["$submodule_path"]=1
done < <(git ls-files --stage | awk '$1 == "160000" { print $4 }')

stage_paths=()
while IFS= read -r -d '' path; do
    skip_path=false
    for submodule_path in "${!submodule_paths[@]}"; do
        if [[ "$path" == "$submodule_path" || "$path" == "$submodule_path/"* ]]; then
            skip_path=true
            break
        fi
    done

    # Also skip unregistered repositories, such as a tool checkout stored in
    # the workspace. Check each ancestor because Git may report a directory as
    # one untracked path instead of listing its contents.
    ancestor="${path%/}"
    while [[ "$skip_path" == false && -n "$ancestor" && "$ancestor" != "." ]]; do
        if [[ -e "$ancestor/.git" ]]; then
            skip_path=true
            break
        fi
        if [[ "$ancestor" == */* ]]; then
            ancestor="${ancestor%/*}"
        else
            ancestor="."
        fi
    done

    if [[ "$skip_path" == false ]]; then
        stage_paths+=("$path")
    fi
done < <(git ls-files --cached --others --deleted --exclude-standard -z)

if ((${#stage_paths[@]} > 0)); then
    git add -A -- "${stage_paths[@]}"
fi

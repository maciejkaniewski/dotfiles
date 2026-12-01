#!/bin/bash
# SessionStart hook. Tells a new or cleared session that a HANDOVER.md is waiting, so the file
# needs no pointer in memory. Outside a repo it lists the recent ones in ~/Workbench instead.
# Its matcher skips resume and compact, where the session is often the one that wrote it.
cwd=$(jq -r '.cwd // empty' 2>/dev/null)
cwd=${cwd:-$PWD}

if root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null); then
    files=("$root/HANDOVER.md")
else
    mapfile -t files < <(find "$cwd" "$HOME/Workbench" -maxdepth 2 -name HANDOVER.md -mtime -14 2>/dev/null | sort -u)
fi

found=()
for f in "${files[@]}"; do
    [ -f "$f" ] && found+=("${f/#$HOME/\~} ($(date -r "$f" +%F))")
done
[ ${#found[@]} -gt 0 ] || exit 0

list=$(printf '%s, ' "${found[@]}")
list=${list%, }
jq -n --arg list "$list" '{
    systemMessage: ("Handover waiting in " + $list),
    hookSpecificOutput: {
        hookEventName: "SessionStart",
        additionalContext: ("An earlier session left a handover in " + $list + ". Unless the user asks for something else, load the handover skill and pick it up before other work.")
    }
}'

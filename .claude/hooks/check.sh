#!/bin/sh
grep -q '"stop_hook_active": *true' && exit 0
cd "$CLAUDE_PROJECT_DIR" || exit 0
[ -z "$(git status --porcelain src core dotnet)" ] && exit 0
./test.sh lexer parser checker emitter >&2 || exit 2
# Commands
- Fast check: ./test.sh lexer parser checker emitter
- Full check, before every commit: ./test.sh
- Build: odin build src/nido -out:nido -vet -strict-style

# Workflow
- Follow "Way of working" in COMPILER_DESIGN.md
- One feature per commit, failing test first
- When the user says "commit": once ./test.sh passes, commit
  everything that's uncommitted, split into sensible commits.
  Don't ask first
- If you add, rename or split a file in src/checker or src/emitter,
  update the list in COMPILER_DESIGN.md.

# Rules
- Must work on Windows and Linux
- Don't read the design docs in full. Grep the headings,
  then read the section you need
- docs/history/ is old. Don't read it unless asked.
- If the design is unclear, ask. Don't invent syntax
- When switching over AST nodes, list every case. Use #partial switch
  only when ignoring the rest is intended

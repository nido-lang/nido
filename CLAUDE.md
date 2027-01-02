# Commands
- Fast check: ./test.sh lexer parser checker emitter
- Full check, before every commit: ./test.sh
- Build: odin build src/nido -out:nido -vet -strict-style

# Workflow
- Follow "Way of working" in COMPILER_DESIGN.md
- One feature per commit, failing test first

# Rules
- Must work on Windows and Linux
- Don't read the design docs in full. Grep the headings,
  then read the section you need
- If the design is unclear, ask. Don't invent syntax
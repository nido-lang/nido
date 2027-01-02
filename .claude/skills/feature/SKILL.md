---
name: feature
description: Plan, build, review and commit one Nido feature, then report on it
argument-hint: milestone 10, step 2
disable-model-invocation: true
---

Build this feature: $ARGUMENTS

If that is empty or doesn't match anything in the design, ask me which feature I mean.

## Plan

1. Enter plan mode. Read only the design sections and code this feature touches.
2. Build only what was asked. Say if a choice would make later steps harder.
3. List every `#partial switch` and `if` chain that would silently skip a new
   node or type, and say which need a case.
4. List the tests to write first, with the exact message for each compile error.
5. Ask me about anything the design doesn't answer, in plain words, with a
   recommendation. Don't invent syntax.
6. Start the plan with a summary of 5 lines or less for a non-expert: what I'll
   be able to write in Nido, and what I need to decide. Wait for my approval.

## Build

7. Write the failing tests, then the code. Run the full `./test.sh` with
   0 skipped.
8. Run `/code-review` and fix the real bugs, with tests.
9. Update the docs and commit. Push `dev` and wait for CI to pass on both
   systems (Linux and Windows). Don't push `master` until the milestone is
   finished.
10. If a bug outside the feature turns up, fix it in its own commit if it's
    small. Stop and ask if the fix changes how Nido behaves or rejects programs
    that are valid today.

## Report

11. Show the commits, the test totals, what the review found, what differs from
    the plan, and the exact command for the next step, such as
    `/feature milestone 10, step 3`.

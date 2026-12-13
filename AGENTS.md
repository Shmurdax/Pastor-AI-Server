# Agent rules

## One chat path for every prompt

Do not add a pipeline, route, prompt, retriever, or model call that runs only for one kind of question.

Bible study, sermon notes, verse lookups, cultural topics, pastoral counsel, and every other wording all use the same search and the same reply. People do not stay inside the category a special path was built for, and a second path drifts away from the source notes.

Change the shared path. Do not branch on the wording of the question, and do not restore a deleted special-case path such as a study draft, HyDE, or a separate pastoral route.

## Issues already fixed

Before changing the chat path or reporting a test, read `DEBUGGING.md`. If a reply repeats an issue listed there, fix that repeat and rerun the question before showing it.

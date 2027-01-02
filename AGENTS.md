# Agent rules

## One chat path for every prompt

Do not add a pipeline, route, prompt, retriever, or model call that runs only for one kind of question.

Bible study, sermon notes, verse lookups, cultural topics, pastoral counsel, and every other wording all use the same search and the same reply. People do not stay inside the category a special path was built for, and a second path drifts away from the source notes.

Change the shared path. Do not branch on the wording of the question, and do not restore a deleted special-case path such as a study draft, HyDE, or a separate pastoral route.

## Issues already fixed

Before changing the chat path or reporting a test, read `DEBUGGING.md`. If a reply repeats an issue listed there, fix that repeat and rerun the question before showing it.

## Plain answers, not a search dump

Answers must reference Scripture and add Nordin's commentary when it applies, then explain the point understandably in the AI's own words.

Responses must never be a text dump from the search. Do not paste raw sermon notes, a sermon outline, a TEXT or INTRO header, or a full Bible passage unless the question asks for that passage or those notes.

Keep short paragraphs and short bullet points. Do not add filler. Credit Pastor Don only with what he actually said. A true detail is allowed when it does not contradict the sermons, and it must not be credited to him.

A follow-up that asks for a short answer, such as one sentence, stays that short.

Unless the question asks for a short answer, let the model finish naturally. The answer should end with a brief conclusion or one relevant follow-up question when that fits. Do not add prompt rules, filters, stop sequences, or token limits that cut a finished answer before that close. Keep the readable wording and formatting. Do not dump raw search text, and do not credit Pastor Don with a line he did not say.

Additional GPU passes are allowed on the shared chat path when they keep the answer from becoming a search dump, as long as the complete response stays under 15 seconds.

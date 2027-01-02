# Chat issues already fixed

Read this before changing the chat path and before reporting a test. Both Pastor Don Nordin and Dr. Ron Cottle use one shared search and one shared reply. If a new answer repeats an issue below, fix that repeat on the shared path and rerun the question before showing it.

A reply scores 5 when it answers the question, credits Don or Ron only with lines that are in the retrieved notes, and the model's own words do not contradict those notes. A 2 credits them with a line the passage does not say.

## Do not bring these back

- A second pipeline, route, prompt, retriever, or model call for one kind of question. Bible study, sermon notes, verse lookups, cultural topics, and pastoral counsel stay on the same path. Do not restore a study draft, HyDE, or a separate pastoral route.
- A refusal when a closest teaching exists. "The notes do not support," "do not mention," "I cannot," and "cannot provide" are failures, not answers.
- A reply that says Don or Ron taught a step, Greek word, protocol, or analogy that is not in the retrieved notes. The model may explain in its own voice. That explanation must not be credited to them and must not contradict the notes.
- A short-answer cap that cuts a reply mid-list, or a filter that deletes every sentence that is not a verbatim overlap with the notes. Don generates up to 1,400 tokens and keeps a reply up to 6,500 characters. Ron keeps the model's own explanation and drops only a sentence that falsely attributes words to him.
- Slide and technician directions in the answer, including "leave on screen," "place on screen," and "instructions to technician."
- Replacing the on-screen reply with a shorter copy after streaming finishes. The saved reply is the same text the person already saw.

## Issues

### Invented steps credited to the pastor

Seen on Don. A thin pornography question came back as an altar-worker protocol: anoint with oil and bind a spirit. The notes did not say that.

Keep the closest real teaching. Do not add a policy or a list of steps the excerpt does not state. On Don, `answer_from_passages` replaces that kind of draft with the note.

### A line from one sermon credited to another

Seen on Don. First-fruit rules from *First Fruit* were credited to *Generous Living*. A Lazarus answer then folded *The Fear Not's of Christmas* into the Lazarus story.

Credit a sermon title only with teaching that is in that excerpt. A Lazarus answer must not absorb a Christmas sermon's lines just because those sentences never name the source. When that filtering removes a section, remove its heading too. Do not leave the empty heading as a trailing bullet. Do not drop a Lazarus explanation just because a neighboring sermon also uses ordinary words such as death, people, or experience. Drop the neighbor's distinctive claim, such as "Father's side." If a true detail is not in the notes, separate it as the assistant's own words and do not attribute it to Pastor Don. Check attributed claims against the cited excerpts before the reply is shown, including the streamed reply.

### Fabricated teachings credited to Dr. Cottle

Seen on Ron. Replies invented Greek terms, a chair analogy, and confrontation rules, then attributed them to Ron on subjects such as abortion and pornography.

Keep a sentence in the model's own voice. Drop a sentence that attributes a claim to Dr. Cottle, "the notes," or a sermon title unless that claim is in the retrieved notes. On Ron this is `faithful_answer`. Do not go back to deleting every sentence that lacks a verbatim overlap. That filter collapsed answers into one-line fragments.

### A neighboring sermon presented as the verse that was asked

Seen on Ron. Philippians 4 was interrupted by "God will deal with her." 1 Corinthians 13 was then explained as Romans 8, including a Greek word the verse does not use. James 1 was explained with the Romans 5 chain "tribulation worketh patience… hope."

The verse and the sermon that discusses that verse are the answer. A retrieved note on a different passage may be used only when it speaks to the same point, and it must not be presented as what that verse says.

### A figure of speech was quoted as the whole answer

Seen on Ron. "What should a Christian believe about abortion?" came back as "Abort (kill) the vision (baby). Kill the host (mother)." The sermon *Timing and Your Vision* was in the prompt, including the womb, Isaiah 66:9, and the Damascus Road. Those lines are about a conceived vision. The model stopped on the one clause that says abort, baby, and mother.

Include the sentences around a matching line. If that line is a figure of speech, say what it stands for. Do not answer with that clause alone.

### The illustration became the answer

Seen on Don, Acts 2:1-4. The notes contain the wind, the fire, the Holy Spirit, and tongues. The reply led with "download a spiritual app" from the sermon hook in "Download This."

Answer from the spiritual teaching. Leave out a contemporary illustration or object lesson when the excerpts also state that teaching. On Don, a phone, app, computer, or motel hook is removed unless the question itself asks about that object.

### Another subject was presented as the question

Seen on Don. "What should a Christian believe about euthanasia?" was answered as a warning about voting for a pro-abortion candidate. "What if my spouse has been unfaithful?" was answered with a sentence about tithing. Those notes do not use the question's word.

Give the closest teaching as the answer. Do not announce that the notes do not use the question's word. Do not rename the other subject as the question. A request word such as prepare, write, sermon, study, or handle is not the subject.

### A passing mention outranked the sermon that teaches the subject

Seen on Don. A fire sermon that mentioned "divorce court" as a comparison outranked the sermon that actually teaches marriage, covenant, and commitment.

A direct teaching outranks an analogy that only mentions the subject. Comparisons such as "how about" and "difference between" are not the teaching.

### Rare subjects never entered the search

Seen on Don. Embeddings missed short subjects such as pornography, euthanasia, divorce, and "born gay," so the reply had no note that used the word.

The shared search keeps a keyword lookup for the distinctive subject word. Do not rely on the vector search alone.

### Off-topic chunks stayed in the prompt

Seen on both. Chunks the reranker scored as unrelated still crowded out the sermon that answered the question.

Drop chunks under the rerank floor. Keep a chunk that uses the subject's own word even when its score is low, because that wording is the closest teaching.

### Replies were cut off or reduced to a fragment

Seen on both. Don's saved reply was cut at 1,100 characters, so sermon notes stopped mid-list. Ron's first grounding filter required a verbatim overlap on every sentence, so answers shrank to a clause.

Let the reply finish. Don's ceiling is 1,400 tokens and 6,500 characters, ending on a sentence only past that. A Lazarus draft ended with a sentence that named the Lazarus sermon, and verification dropped that close because the Christmas notes also mention the tomb. Keep a closing sentence that cites the requested sermon. After a neighbor citation is dropped, keep the later sentences that return to the requested teaching. Unless the question asks for a short answer, the reply should be able to end with a conclusion or a relevant follow-up question. Ron may explain in his assistant's own words. Attribute to Ron only what the notes say.

A reply must not paste raw sermon notes after a short answer. The serving follow-up "Repeat the two elements I asked about, in one short sentence" already answered in one sentence, and post-processing then appended `In "Finding a Place to Serve," the notes say:` plus the TEXT scripture block because the draft was under 40 words. Keep that short answer. Do not append the raw notes. Explain the notes in plain language, reference the Scripture, and add the Nordin commentary when it applies. A follow-up that says "I asked" is searched with the subject that opened the chat.

A follow-up that says "that teaching" or "those notes" is searched with the subject that opened the chat. The previous sentence alone drops the subject, and the reply then answers a different sermon. A developed draft must stay. Do not replace it with the short window around one subject word. Do not paste the raw sermon notes after a reply that already explains the point. The serving answer and the Lazarus answer did that when the explanation was under 140 words. Explain the notes in plain language. Use a brief quotation or a Bible reference. Give a full passage or the original notes only when the question asks for them. When the draft is only a sentence and the note continues, add the closest teaching without the sermon outline, the introduction, or a full Bible passage. Give the closest teaching without announcing that a word is missing. Headings sit on their own line, with a blank line and then the paragraph. A heading with no paragraph becomes a bullet. Hash marks, asterisks, box bullets, editor names, and page numbers from the sermon file do not appear in the reply. A chunk that starts in the middle of a word begins at the next full sentence.

### Deck directions were quoted as the teaching

Seen on Don. Answers included "(leave on screen until next slide)" and technician notes from the sermon file.

Those lines are not the teaching. They stay out of the quoted note and the reply.

## Before you report a test

Rerun any question whose reply matches an issue above. Report the answer only after that repeat is gone. Name the issue from this file that the reply had repeated.

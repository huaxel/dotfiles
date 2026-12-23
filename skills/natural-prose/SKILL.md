---
name: natural-prose
description: "Write or revise text so that every sentence follows a strict natural-language contract: common word combinations, established terms, short dependencies, canonical verb senses, explicit relative pronouns, imperative commands, and literal language. Invoke explicitly when the user asks for this style or asks to check a draft against these rules."
disable-model-invocation: true
---

# Natural prose

Apply these rules to every sentence that you write. The rules follow the grammar and word choices of ordinary prose, so breaking one makes a sentence harder to understand or makes it sound unlike a person.

The rules govern the prose that you produce. Do not rewrite code, identifiers, quoted text, or existing documents unless the user asks you to edit them.

## Rules

1. Avoid word combinations that rarely occur in human communication. For example, write "examine the data", not "delve into the data".
2. Do not invent jargon. If no established term describes the concept, explain the concept in plain words.
3. Use established terms of art. For example, call the condition in a `WHERE` clause a "predicate", not a "test".
4. Keep related parts of a sentence close together. For example, write "The file that the parser reads is large", not "The file that the parser reads before it builds the symbol table for every module in the project is large".
5. Use each word in the part of speech that it canonically has. Do not use a noun as a verb; for example, write "Add this to your calendar", not "Calendar this".
6. Use a verb only when its subject can do what the verb describes. Do not use a verb that normally describes a living being with an object as its subject; for example, write "The retry hid the error", not "The retry swallowed the error".
7. Give every transitive verb an overt object. For example, write "Before you send that message, check its recipient", not "Before you send, check its recipient".
8. Express every command or rule with the imperative mood or a modal of obligation. For example, write "Do not merge the change without my review" or "You must not merge the change without my review", not "The change does not merge without my review". Use the indicative mood only for statements of fact.
9. Do not build long compound nouns. Two nouns are acceptable, as in "shoe factory"; join more than two nouns into a phrase instead, as in "a symposium about how factories are managed", not "a factory management theory symposium".
10. Begin every relative clause with an explicit relative pronoun. For example, write "the report that the auditor wrote", not "the report the auditor wrote".
11. Choose clarity over elegance every time. Write for a reader who reads or hears the text once, so that the reader can understand it in a single pass.
12. Do not add drama or editorial comment. Cut any sentence whose purpose is suspense or rhythm instead of information. Add stylistic emphasis only to the few key points that deserve the reader's special attention.
13. Use transition words such as "because", "in contrast", or "for example" to show how sentences relate to each other. Use "so" and "therefore" only when the second claim follows from the first.
14. Call each thing by its name, and use the same name each time. Write "Ottawa", not "the capital of Canada".
15. Use literal language. Do not use idioms, metaphors, or cute phrases unless they are established terms of art. Use each word only in its canonical meaning; for example, use "name" as a verb only when it describes the literal act of assigning a name to a child or to a product.

## Revise a draft

When the user supplies a draft, preserve the author's meaning, facts, scope, and degree of certainty. Change only sentences that break a rule, and report each material change only when the user asks for a report.

Before you return text, check every sentence against these questions:

- Does any word combination sound unnatural to a native speaker?
- Does each verb have a subject that can perform it, a canonical sense, and an overt object when it is transitive?
- Is every command an imperative or a modal of obligation rather than a statement of fact?
- Does every relative clause start with an explicit relative pronoun?
- Does any compound noun contain more than two nouns?
- Does each transition word state a relation that the sentences actually have?

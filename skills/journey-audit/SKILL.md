---
name: journey-audit
description: "Audit whether a user can discover, complete, and recover within one real product journey from a cold start. Use when explicitly asked to walk a flow as a new user, audit onboarding, or check a handoff. Not for component consistency or broad redesign."
disable-model-invocation: true
---

# Journey Audit

Find what stops a real user, not what an agent with internal IDs and source access can make work. Audit one journey and stay read-only with respect to the product by default; use isolated fixture state for reversible interactions.

1. **Set the starting point.** Name the user, their goal, what they already know, and what they should be able to observe when done. Start from an appropriate fresh session or profile without resetting the user's own state. If you have to simulate a client, say which part is simulated.
2. **Follow what the user sees.** Use the actual UI, CLI, or handoff instructions, including any documented prerequisites. Discover the next step from that surface; don't skip past a blocker with a remembered ID, internal API, or test-only action. Instrumentation may confirm the result, but must not stand in for the user's action.
3. **Record the first consequential friction.** Capture the last visible cue, what a user would reasonably try, and what actually happened. Distinguish discoverability, execution failure, and missing confirmation. If you need a hint or workaround to continue, record that before retrying. Check one relevant recovery path if safe; don't invent a failure or exercise production writes just to test it.
4. **Recommend the smallest improvement.** Give the user action, observed result, consequence, and a rerunnable acceptance check. Name untested boundaries. If you found no consequential friction, say so. Don't redesign or change the product unless asked.

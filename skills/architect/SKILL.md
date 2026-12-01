---
name: architect
description: "Sketch and compare interfaces before implementing a consequential API or module-boundary change. Use when explicitly asked to architect a change or design its interfaces; not for routine fixes or an audit of existing architecture."
disable-model-invocation: true
license: MIT
---

# Architect

Decide what callers should see before deciding how the implementation works. Keep sketches in the response or scratch unless the user asks for an artifact or the repository expects a design record.

1. **Ground the design.** Read a real caller, the boundary it crosses, and its tests or contracts. Name the user outcome, invariants, current ownership, and constraints you cannot change. For greenfield work, use the intended caller and label assumptions.
2. **Sketch two different shapes.** Start with caller usage, then sketch signatures, types, and module boundaries. Make alternatives differ in ownership, state representation, or public contract—not naming. Include keeping the current shape if viable. Keep bodies out of the sketch.
3. **Run the same cases through both.** Trace one representative successful call and one consequential failure. Show who owns validation, state, and recovery; for existing interfaces, identify affected callers and the transition cost. Prefer the smaller caller contract that preserves the invariants. Say what the rejected shape did better and what evidence would change the decision.
4. **Verify the choice.** Name the smallest executable check that could falsify the riskiest assumption. Run a focused spike or test if in scope; distinguish evidence from a sketch. If asked only to design, stop at the recommendation. If implementation was requested, honor any requested checkpoint and revisit the sketch if callers repeatedly need workarounds.

See [source notes](UPSTREAM.md).

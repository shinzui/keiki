---
type: Improvement Request
title: Preserve total and symbolic arithmetic for Natural wrappers
description: Let declared Natural wrappers retain their domain identity and agree on addition and saturating subtraction during execution, replay and symbolic verification.
timestamp: 2026-12-18T14:00:00Z
generated:
  by: codex-cli/gpt-6.3-astra
  at: 2026-12-18T04:05:50Z
requestId: IR-10
status: implemented
targetPlan: mori://shinzui/keiki/plans/92-preserve-total-and-symbolic-arithmetic-for-natural-wrappers
origin: mori://shinzui/keiei
acceptanceCriteria:
  - id: AC-1
    statement: >-
      A declared Natural wrapper supports exact addition and subtraction floored at zero
      through a typed register write.
    verification: >-
      Run forward and replay tests for count 0 + 1, level differences 5 − 3, 3 − 3 and 2 − 3,
      and an operand larger than a machine word. Compare with direct Natural results and
      require no exception, including when the wrapper derives Num.
  - id: AC-2
    statement: >-
      Symbolic evaluation preserves the same nonnegative domain and arithmetic relationships
      as the concrete evaluator for supported wrappers.
    verification: >-
      Prove the increment and both subtraction branches, then falsify a deliberately wrong
      positive result for 2 − 3. Check the solver witness against concrete evaluation. Fail
      the test on an opaque fallback, skipped proof or unknown result for a supported case.
  - id: AC-3
    statement: >-
      Only explicitly supported representations receive exact Natural semantics.
    verification: >-
      Use a second distinct wrapper, a newtype with only a Num instance and a bounded
      refinement as controls. Reject undeclared conversions. Keep unsupported symbolic
      cases conservative and preserve the existing Natural and Integer tests.
reviews:
  - kind: model
    reviewer: codex-cli
    reviewed_at: 2026-12-18T04:07:07Z
    document_timestamp: 2026-12-18T04:05:50Z
    scope: technical-accuracy
    outcome: commented
    provider: openai
    model: gpt-6.3-astra
    effort: unspecified
    context: >-
      Author review against applyNumOp, discoverSymNum and translateTermSym.
      Ran the standalone derived Num control and observed Level 4 and arithmetic
      underflow. The proposed wrapper support has not been implemented.
---

# Preserve total and symbolic arithmetic for Natural wrappers

[ExecPlan 92](../plans/92-preserve-total-and-symbolic-arithmetic-for-natural-wrappers.md)
implemented this request on 2026-12-18; it is not yet released. An owner declares a
wrapper with `naturalWitness` in its defining module and computes through
`readNatural`, `buildNatural`, `addNatural` and `subNatural`. Execution, replay and the
solver agree on floored subtraction (AC-1, AC-2), and undeclared types, a wrapper's own
`Num`, bounded types and opaque conversions stay conservative (AC-3). Solver variables are
now keyed by structural slot identity, so same-named slots and hand-built constructor
reads no longer share a variable. See section 7.2 of the user guide.

## Consumer need

During `mori://shinzui/keiei/plans/16-close-the-scalar-audit-and-qualify-the-integrated-service`,
Keiei needed a criterion count that increments and a capability gap that bottoms out at
zero. A domain wrapper prevents an unrelated revision from being supplied as a count.
The generated transition needs to retain that distinction during execution and replay.

## Current behavior

On Keiki v0.9.1.0 and at `b6a60c2`, `applyNumOp` in `src/Keiki/Core.hs` checks for
the exact `Natural` type before applying zero-floored subtraction. Other types use
their own `(-)`. The following standalone Haskell control demonstrates why deriving
`Num` alone is insufficient.

```haskell
{-# LANGUAGE DerivingStrategies, GeneralizedNewtypeDeriving #-}
import Numeric.Natural (Natural)

newtype Level = Level Natural
  deriving stock (Show)
  deriving newtype (Num)

main :: IO ()
main = do
  print (Level 3 + 1)
  print (Level 2 - Level 3)
```

The increment yields `Level 4`. The subtraction raises arithmetic underflow. A target
of 2 with an accepted level of 3 should yield a gap of 0. In `src/Keiki/Symbolic.hs`,
`discoverSymNum` and `translateTermSym` recognize built-in numeric types. The
`SymbolicNatural` subtraction branch preserves the floor. A derived instance alone
supplies no equivalent symbolic evidence for a fresh type.

## Requested behavior

Provide a supported way to opt a lossless wrapper into structural arithmetic over
`Natural`. A checked conversion to and from the underlying number is one possible
design. Keep the type and ownership of the result explicit. A count plus one yields
a count. Two levels can produce a distinct gap through an explicit result construction.
Keep external constructors and validated ranges under their owner's control.

Expose enough evidence for the solver to reason about the actual operation. For example,
given nonnegative levels `t` and `h`, prove that the result is zero when `t <= h` and
that `gap + h == t` otherwise. Keep unrecognized numeric instances out of this exact
proof path. Preserve the existing restriction on arbitrary projections in writes.

## Integration

`mori://shinzui/keiro/okf/improvement-requests/concepts/IR-73` covers source declarations,
type checking and generated consumers. Verify this request with a small hand-authored
transducer so the runtime proof can proceed independently of DSL adoption. The
[existing projection work](support-domain-constrained-symbolic-field-projections-with-reconstructible-witnesses.md)
covers guard observations. This request covers arithmetic that updates state.

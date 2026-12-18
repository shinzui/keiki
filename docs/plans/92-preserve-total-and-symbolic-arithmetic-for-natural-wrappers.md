---
id: 92
slug: preserve-total-and-symbolic-arithmetic-for-natural-wrappers
title: "Preserve total and symbolic arithmetic for Natural wrappers"
kind: exec-plan
created_at: 2026-12-18T05:06:00Z
intention: "intention_01ma3rnm3aeh4thvvgvzrqqncq"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-18T05:06:00Z
---

# Preserve total and symbolic arithmetic for Natural wrappers


Keep Progress, Surprises & Discoveries, Decision Log and Outcomes & Retrospective current.
During implementation follow [the friction workflow](../../agents/skills/exec-plan/FRICTION.md)
to record material obstacles in tools or processes as they occur. At completion cite each
recorded handle and its disposition in the retrospective. Update the relevant architecture
decisions alongside any durable change.


## Purpose / Big Picture


Implement [IR-10](../improvement-requests/preserve-total-and-symbolic-arithmetic-for-natural-wrappers.md).
A consumer should be able to increment a `Count` register and subtract an accepted `Level`
from a target `Level` to write a distinct `Gap`. When the target is 2 and the accepted level
is 3, a command must produce `Gap 0`, replay must recover the same state, and the solver must
produce a concrete counterexample to the claim that the gap is positive. A revision number
cannot silently stand in for a count.

Deliver this in Keiki with a hand-authored Haskell machine. Source language checks and
generation belong to `mori://shinzui/keiro/okf/improvement-requests/concepts/IR-73`.
Neither release nor changes to consumer repositories are part of this plan.


## Progress


- [ ] 1. Distinct slots with identical labels have independent solver values and reconstructible witnesses.
- [ ] 2. A consumer-owned wrapper supports a typed increment through execution, replay and an exact proof.
- [ ] 3. Level subtraction, explicit gap construction and every symbolic path agree, including negative controls.
- [ ] 4. Complete histories, snapshot recovery and composed machines preserve the result, with public guidance and regression evidence.


## Surprises & Discoveries


At `8887eef`, forcing a derived `Num` subtraction of 2 and 3 raised arithmetic underflow
during both stepping and replay. Unwrapping through arbitrary Haskell functions produced
correct values but `verifyPredicate` returned `UnverifiedOpaque`. A disposable prototype
with three fixed wrapper types and structural conversions proved both branches and replayed
the solver's witness. It did not establish a general public declaration mechanism.

A second probe used two manually indexed `Natural` slots both named `n`. With the first
equal to 2 and the second equal to 3, concrete evaluation succeeded while `symIsBot`
reported emptiness. The same failure appeared with two different prototype wrappers.
Including slot position and concrete type in allocation and model lookup recovered both
values. The normal builder rejects duplicate register names, but low-level terms can still
express this predicate.


## Decision Log


On 2026-12-18 we chose to repair slot identity first. Conflating two real values can
manufacture a proof of impossibility. Merely downgrading the exactness report leaves
callers of `symIsBot` exposed.

On 2026-12-18 we chose explicit owner-authorized representation changes around existing
`Natural` operations. Persisted logic can already rely on a wrapper's custom `Num` methods.
Changing generic `TArith` dispatch for that wrapper would silently reinterpret old logs.


## Outcomes & Retrospective


## Context and Orientation


A transducer is a machine whose edges select commands, emit events and update a typed
list of named registers. In `src/Keiki/Core.hs`, `Term` describes an expression, `USet`
assigns it to a slot and `UCombine` groups assignments. `evalTerm` uses `applyNumOp`,
which tests for the exact `Natural` type before subtracting. For nonnegative a and b,
the required difference is a minus b if a is at least b, otherwise zero. Test the order
before subtraction since evaluating a negative `Natural` result throws.

[ADR-1](../adr/0001-structural-re-indexing-for-sound-replay.md) requires typed structural
indices for command recovery. [ADR-2](../adr/0002-event-logs-must-reproduce-forward-state.md)
requires a complete emitted log to reproduce the forward control state and registers.
`solveOutput` recovers commands from direct input fields in the first event, then recomputes
derived fields using the old registers. Later events verify the remainder of that same edge.
[ADR-4](../adr/0004-composition-uses-snapshot-updates-and-checked-boundaries.md) requires
all grouped writes to read the same entry snapshot.

`src/Keiki/Internal/SymbolicTypes.hs` lists built-in types known to the solver. In
`src/Keiki/Symbolic.hs`, SBV translates expressions to formulas for Z3. `Sym Natural`
uses unbounded integers restricted to nonnegative values. `Typeable` identifies a type
but cannot retrieve an arbitrary consumer's `Sym` instance. Equality and ordering consult
the closed registry before visiting their operands. [ADR-3](../adr/0003-proof-gates-fail-conservatively.md)
allows only definite unsatisfiability to prove emptiness. A conservative translation may
admit extra values but must include every concrete possibility.

[ADR-5](../adr/0005-persisted-wire-identities-are-explicit-and-versioned.md) separates
durable event identities and structural snapshot hashes from the meaning of an update.
[ADR-6](../adr/0006-readable-business-semantics-are-the-primary-rendering-contract.md)
requires readable expressions and preservation of explicitly redacted literals.


## Plan of Work


### Milestone 1. Preserve structural identity through model extraction


Add an `IR-10` group in `test/Keiki/SymbolicSpec.hs`. Construct the two-slot example
using `ZIdx` and `SIdx ZIdx` and assert concrete truth, `VerifiedSatisfiable`,
`symIsBot == False` and a `symSatExt` witness containing 2 and 3. Observe the failure
before changing the implementation. Also test a repeated read of one slot constrained
to two different values, which must remain unsatisfiable.

Replace name-only `RegVar` and `InpVar` keys in `src/Keiki/Symbolic.hs`. Use zero-based
position and concrete type within the register or input namespace. Include trusted
constructor identity for input fields. Distinguish two positions even when both encode
as integers. Allocate unique solver labels per key and use the recorded mapping in
`extractRegFileAt`, `pickCi` and `symSatExt`. Avoid reconstructing a label from display
text. Preserve the public extraction interface. When input identity or position is
unavailable, widen uncertain relationships and withhold exactness or a witness as needed.
Never merge unrelated fields to obtain a contradiction. Test repeated and distinct
input reads, same-named constructors, legacy extraction and projection coexistence.
Pass the focused solver group and existing symbolic tests before adding wrappers.


### Milestone 2. Exercise a consumer declaration end to end


Create `test/Keiki/NaturalWrapperSpec.hs`, register it in `keiki.cabal` and `test/Spec.hs`
under `IR-10`, and use only exposed modules. Define an abstract `Count` newtype over
`Natural` with derived `Num`. Have the defining module issue the evidence described
under Interfaces and Dependencies. Build a machine with a count initially zero, an
increment command and a reset command with distinct event constructors. Use one term
for the increment written to the register and observed in the proof.

In `src/Keiki/Core.hs` add typed structural read and construction nodes carrying that
evidence. Evaluate conversions directly and build increment with `tadd` on `Natural`.
Teach `gatherInpEntries` and `recomputeDerivedFields` to skip conversions for command
recovery and verify them as derived outputs. Recurse through input reads, constructor
checks, projection detection and opacity checks. Keep unsupported pure overlap and
inversion proofs conservative. Follow every `TArith` match in `src/Keiki/Composition.hs`,
`src/Keiki/Profunctor.hs` and `src/Keiki/Render/Pretty.hs` to preserve type indices,
evidence and redaction when transforming or rendering terms.

Translate scalar observations in `src/Keiki/Symbolic.hs` using the evidence on the
term. Interpret a read of a constructed wrapper by translating its inner expression.
For literals and direct reads use the same canonical representation and slot identity
as witness extraction. Preserve opacity for arbitrary functions. Update
`predicateTranslationReport` alongside translation. Accept this slice when the public
fixture validates with default options, counts 0, 1, 2, 0 across the command sequence,
replays each prefix, and proves for every count c that the written value is greater
than c and differs by exactly one. A missing proof or inaccessible internal import
fails this milestone.


### Milestone 3. Prove the actual gap write and check inversion


Extend the machine with `Level` and `Gap`. Read the target from a guarded command
field and the accepted level from a register. Construct `Gap` explicitly from `tsub`
on the two level values. Emit the target directly in the head and include the computed
gap as a derived field. Use the exact write expression in `verifyPredicate` through its
declared scalar observation. With t the target, h the prior accepted value and g the
observed result, require definite unsatisfiability of each violation below.

```text
t < 0 or h < 0 or g < 0
t <= h and g /= 0
t > h and g + h /= t
```

Require satisfiable examples on both sides to rule out contradictory assumptions.
For `t = 2` and `h = 3` negate the proposed claim `g > 0`. Require `VerifiedSatisfiable`,
recover the registers and command with `symSatExt`, check `evalPred` and `evalTerm`,
then step and replay the events to the same `Gap 0`. Include `5 − 3`, `3 − 3`, `2 − 3`,
zero, and `2^130` in direct tests. Compare randomly generated pairs against independent
unbounded `Integer` arithmetic with the difference floored at zero. Force stored values
and outputs so delayed exceptions fail the tests.

Share the scalar interpretation between `translateTermSym`, `translateReplayTerm` and
`strictReplayDerivedTerm`. Update `constrainReplayOutputField` and the carrier lookup
in `constrainAlignedOutputFields` so declared evidence reaches aligned observed fields
before the closed registry would reject them. Require trustworthy field alignment and
equality compatible with the representation before using an event equality to narrow
a proof. Keep one shared register environment and independent commands per candidate.
In `test/Keiki/FullSymbolicReplayInversionSpec.hs` construct two same-head candidates
whose derived fields differ for all possible inputs, then change one to allow overlap
at the floor. Require a definite disjoint proof in the first case and a retained
ambiguity in the second. Exercise a wrapped guard separately. Missing evidence, opaque
functions and unknown solver results must never justify dropping a warning.

Add compile failures under `test/compile-fail/` and their expected reasons in
`Justfile` for mixed operands, mismatched destinations, unavailable declarations and
coercing one wrapper's evidence to another. Check an unrelated `Revision`, a `Num`-only
type, a bounded smart-constructor type, arbitrary projected writes and an opaque
conversion. Verify the last cases retain existing rejection or conservative results.
Run the focused tests, inversion group and compile-failure checks.


### Milestone 4. Demonstrate replay compatibility and integration


Extend `test/Keiki/RoundTripSpec.hs` using `test/Keiki/RoundTrip.hs`. Compare the
forward vertex and every slot with strict and streaming replay at each complete
command boundary. Check a split within a multi-event output, failure on truncation,
a corrupted gap, a corrupted tail and a command recoverable only from the gap or
tail. Assert failure reason and position. Include a grouped write changing the
accepted level alongside the gap to expose accidental use of updated state.
In `test/Keiki/CompositionStatefulSpec.hs` compare `composeChecked` with sequential
execution. Pin readable and redacted forms in `test/Keiki/Render/PrettySpec.hs`.

Freeze a small hand-written event sequence and expected states from an existing
plain `Natural` machine before changing its fixture. Replay the fixed data with
both the original and explicitly wrapped computations using the same event schema.
Compare normalized values after each prefix and after restoring a matching snapshot
and replaying the suffix. Keep a legacy custom `Num` subtraction with deliberately
different semantics as a regression against silent changes. In `test/Keiki/ShapeSpec.hs`
check that distinct canonical slot identities discriminate snapshots. On mismatch
discard the snapshot and replay the log. A change in arithmetic meaning with identical
shape needs an application-owned semantic version. Leave existing codec goldens intact.

Document the declaration, arithmetic, unsupported cases and replay example in
`docs/guide/user-guide.md` and the proof checks in `docs/guide/symbolic-ci.md`.
Update `docs/guide/log.md`, `CHANGELOG.md` and relevant ADRs with their logs. Explain
the impact of new `Term` constructors on exhaustive matches. Run the final checks and
record evidence before updating IR-10 and the plan catalog to reflect delivery.


## Concrete Steps


Run from the repository root with GHC 9.12, Cabal, Z3 and just available. Enter
`nix develop` first if the toolchain is missing. Start with the baseline and inventory
the term interpreters.

```bash
z3 --version
cabal test keiki:keiki-test --test-show-details=direct
rg -n 'TArith|TFieldProj|RegVar|InpVar|readModel' src/Keiki
```

The baseline at `8887eef` reported `741 examples, 0 failures`. During development
use the following focused checks. Require nonzero example counts for each selected
group and a rejection for the intended reason from every compile-failure fixture.

```bash
cabal test keiki:keiki-test --test-show-details=direct --test-options='--match IR-10'
cabal test keiki:keiki-test --test-show-details=direct --test-options='--match Keiki.Symbolic'
cabal test keiki:keiki-test --test-show-details=direct --test-options='--match Keiki.FullSymbolicReplayInversion'
just compile-fail-check
```

For the final candidate run the following from the same directory. Documentation checks
also use `okf` and `dhall`. Expect all suites to pass, unchanged golden data, successful
documentation validation and no whitespace errors.

```bash
cabal build all
cabal test all --test-show-details=direct
just compile-fail-check
just scxml-check
just documentation-validate
okf validate docs/improvement-requests --profile mori/improvement-requests-profile.dhall --profile-enforce --log-enforce
git diff --check
```


## Validation and Acceptance


IR-10 AC-1 requires the forced forward and replay values, including large operands,
to match the independent oracle. AC-2 requires exact proofs and a concretely replayed
counterexample. Fail the supported cases on opacity, timeout, skipped checks, unknown
or solver failure. AC-3 requires the negative controls, including current `Natural`
and signed `Integer` behavior. All four milestones must pass. A successful solver
check alone cannot establish command recovery or historical compatibility.


## Idempotence and Recovery


Tests use local, repeatable fixtures. Preserve the original histories and compare
against them on every retry. If a model disagrees with execution, retain the smallest
failing input, disable the unjustified proof path and rerun its positive and negative
controls. Keep the milestone open until exactness is restored. Do not rewrite logs,
regenerate expected histories from the changed evaluator or alter consumer data.


## Interfaces and Dependencies


Use an abstract, nominally typed `NaturalWitness a` in `src/Keiki/Core.hs`. A nominal
role prevents reusing a witness for a different type with the same storage. Require
explicit opt-in by the owner of a transparent newtype with a compiler-checked
`Coercible a Natural` representation in scope at declaration. Keep construction of
the witness sealed and expose typed operations along these lines.

```haskell
readNatural  :: NaturalWitness a -> Term rs ci fs a -> Term rs ci fs Natural
buildNatural :: NaturalWitness a -> Term rs ci fs Natural -> Term rs ci fs a
addNatural   :: NaturalWitness a -> Term rs ci fs a -> Term rs ci fs a -> Term rs ci fs a
subNatural   :: NaturalWitness a -> Term rs ci fs a -> Term rs ci fs a -> Term rs ci fs a
```

Use the same-type operations first, then explicitly construct a distinct result when
authorized. Never infer a declaration from shared representation. The owner promises
every natural is valid, both conversion directions round-trip, and any equality or
ordering used as numeric evidence agrees with the scalar. Representation alone cannot
prove these laws. Supply executable conformance checks and a consumer example deriving
the existing `Sym` behavior through `Natural` for model extraction. Require that decoding
agrees with the witness and reject invalid models. Keep arbitrary wrapper comparisons
outside exact discovery unless separately justified. A partial constructor or a restricted
range cannot satisfy this contract.

Reuse the existing SBV and Z3 toolchain and keep `Keiki.Core` independent of SBV.
No dependency changes, new persistence format or parent plan are required.

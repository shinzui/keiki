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
  reviews:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-18T10:41:00Z
      verdict: "changes-requested"
      note: "Claims verified against 5a4c422 (741 examples pass, slot conflation reproduced); witness declaration API, M1 fallback policy, compile-fail harness and M4 baseline fixture were left unspecified"
  revisions:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-18T10:47:05Z
      mode: "update"
      note: "Applied review findings: named naturalWitness and Term constructors, resolved M1 fallback, specified compile-fail harness and M4 baseline fixture, defined terms"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-18T13:28:53Z
      mode: "implement"
      note: "Implementing milestones 1-4"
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


- [x] 1. Distinct slots with identical labels have independent solver values and reconstructible witnesses.
  Completed 2026-12-18. The `slot identity (IR-10)` group in `test/Keiki/SymbolicSpec.hs`
  failed 6 of 11 examples before the change (the two-slot predicate reported
  `VerifiedUnsatisfiable`) and passes 12 of 12 after it. `cabal test all` passed with 753,
  127, 104 and 13 examples.
- [x] 2. A consumer-owned wrapper supports a typed increment through execution, replay and an exact proof.
  Completed 2026-12-18. `test/Keiki/NaturalWrapperSpec.hs` drives an abstract `Count`
  from `test/Keiki/Fixtures/NaturalWrappers.hs` through default validation, counts
  0, 1, 2, 0, prefix replay, tamper rejection and `VerifiedUnsatisfiable` negations of
  both increment claims. The strict `-Werror=incomplete-patterns` build passes and
  `cabal test all` passed with 760, 127, 104 and 13 examples.
- [x] 3. Level subtraction, explicit gap construction and every symbolic path agree, including negative controls.
  Completed 2026-12-18. The Level and Gap machine in `test/Keiki/NaturalWrapperSpec.hs`
  matches the floored `Integer` oracle for the listed cases, `2^130` operands and 100
  random pairs, forward and by replay. All three violations are `VerifiedUnsatisfiable`
  under an exact translation, both sides are satisfiable, and the `2 − 3` counterexample
  replays to `Gap 0`. Four new inversion examples fail without the observed-field evidence
  and pass with it. `just compile-fail-check` accepts all 11 fixtures and `cabal test all`
  passed with 779, 127, 104 and 13 examples.
- [x] 4. Complete histories, snapshot recovery and composed machines preserve the result, with public guidance and regression evidence.
  Completed 2026-12-18. `GapLedger (IR-10)` passes the generic round-trip laws and the
  boundary group in `test/Keiki/RoundTripSpec.hs`, with exact failure index and reason for
  truncation, a corrupted head gap, a corrupted tail and an unrecoverable head. The frozen
  history in `test/Keiki/Fixtures/NaturalHistory.hs` replays through both machines to
  `[(0,0),(10,0),(15,0),(8,7),(0,27),(3,27)]` from every prefix. The tampered copy is
  accepted by the plain machine and rejected by the wrapped one at index 1. `composeChecked`
  matches sequential execution, Pretty and Shape pins pass, and the guides, changelog,
  ADR-2, ADR-3 and IR-10 are updated. The final checks are recorded in Outcomes.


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

A review on 2026-12-18 reproduced both probes at `5a4c422` through the public
`Keiki.Symbolic` module. The two-slot predicate is classified as an exact proof of
emptiness, which is worse than an opaque result because callers act on it.

```text
concrete: True
symIsBot: True
verify: VerifiedUnsatisfiable
derived Num tsub 2 3: EXC arithmetic underflow
```

The same review ran one bounded experiment for Milestone 1. Reads through an input
constructor that lacks trusted structural evidence were given a fresh solver variable
per occurrence instead of a shared name-keyed one. `cabal test keiki:keiki-test` still
reported `741 examples, 0 failures`. A second run in a throwaway copy of `5a4c422` also
reported `UnwitnessedInputConstructorIdentity` for those reads and ran `cabal test all`.
All four suites passed with 741, 127, 104 and 13 examples. No existing test depends on
sharing such reads or on their being classified exact. The working tree kept neither
change.

Four further facts shape later milestones. `deriving newtype` can derive `Sym` for a
`Natural` newtype, but GHC rejects it with `GHC-22979` unless the module enables
`UndecidableInstances`. No module under `test/Keiki/Fixtures/` uses `Natural`, and plain
`Natural` machines exist only inline in individual specs. Each compile-failure fixture
is one module compiled with only the `keiki` package visible, so it cannot import a
second local module until the `compile-fail-check` recipe allows it. The build enables
`-Wall` without `-Werror`, and several functions over `Term` in `src/Keiki/Core.hs` end
in a wildcard arm. A new constructor can therefore be mishandled without any compiler
error. `recomputeDerivedFields` is one example: its wildcard keeps the observed value,
which would let a tampered converted field pass replay unverified.


During Milestone 1 a hand-built constructor test exposed a second name-keyed
conflation, outside field identity. `PInCtor` fallback atoms for constructors built
with `unavailableInCtor` are shared by diagnostic name, so two hand-built constructors
named alike are one atom and `symSatExt` may rebuild the wrong one. The concrete recheck
then discards the witness, so this costs a witness, not soundness of `symSatExt`, but
`symIsBot` can still prove such a pair exclusive by name. The behavior is documented on
`seInputFallbackCache` and predates this plan. The IR-10 tests give their hand-built
constructors distinct names and check same-named field reads at the solver level instead.

## Decision Log


On 2026-12-18 we chose to repair slot identity first. Conflating two real values can
manufacture a proof of impossibility. Merely downgrading the exactness report leaves
callers of `symIsBot` exposed.

On 2026-12-18 we chose explicit owner-authorized representation changes around existing
`Natural` operations. Persisted logic can already rely on a wrapper's custom `Num` methods.
Changing generic `TArith` dispatch for that wrapper would silently reinterpret old logs.

On 2026-12-18 a review fixed the declaration entry point as `naturalWitness`, given
under Interfaces and Dependencies. GHC solves `Coercible a Natural` only where the
newtype's constructor is in scope. Hiding the constructor therefore reserves the
declaration for the defining module. The earlier text described the evidence without
naming how it is issued, and both the compile-failure fixtures and the generator in
`mori://shinzui/keiro/okf/improvement-requests/concepts/IR-73` depend on that name.

On 2026-12-18 a review resolved the Milestone 1 fallback in favor of widening. A read
through an input constructor without trusted structural evidence gets its own solver
variable on every occurrence and withholds exactness. Sharing by diagnostic name would
keep the conflation that the first decision rejects. The experiment recorded under
Surprises & Discoveries found no test in this repository that relies on the shared
variable. The cost is precision for hand-built constructors: two reads of one field
are no longer known to be equal. Among registered consumers, `unavailableInCtor`
appears only in test, bench and fixture code of `mori://shinzui/keiro`,
`mori://shinzui/mori` and `mori://shinzui/shikigami`, which may see a lost proof
after upgrading.

On 2026-12-18 a review recorded a consequence of treating conversions as derived
output fields. A command field is recoverable on replay only when an event emits it
at its own type. Inverting a lossless conversion would also be sound, but it adds a
recovery path that IR-10 does not require, so it stays out of scope.

On 2026-12-18 a review chose a new dedicated baseline machine for the historical
comparison in Milestone 4. No shared plain `Natural` fixture exists to freeze, and
editing an inline spec machine would weaken the tests that guard current behavior.


On 2026-12-18, during Milestone 3, we chose that an aligned observed field of a
wrapper type carries evidence when either candidate's term has a `TNaturalBuild` at its
top, and that the witness then reads both sides. A witness is unique per type because
its role is nominal, both candidates emit the same event, and the owner promises that the
wrapper's equality agrees with the scalar. When neither side constructs the field, as
with a target emitted by a bare command read on both edges, the field keeps its
`InversionUnsupportedObservedFieldCarrier` issue and adds no equality.

On 2026-12-18, during Milestone 1, we keyed replay-inversion input variables by
the trusted constructor path rather than the diagnostic name, using
`ReplayInputPath`, and fell back to `ReplayInputNamed` only for hand-built constructors.
This keeps the replay model consistent with the predicate translator. Name-keyed
fallback atoms for hand-built constructors, described in Surprises & Discoveries, were
left unchanged because they are outside field identity and fail toward a lost witness.

On 2026-12-18, during Milestone 4, we marked IR-10 `implemented` rather than `released`,
following IR-9. No version was cut, and Keiei adoption is separate work. The changelog
lists the new `Term`, `TranslationIssue`, `InversionTranslationIssue` constructors and
`SymEnv` fields as breaking under the Unreleased heading, for the next major version.

On 2026-12-18, during Milestone 2, we added `withNaturalWitnessTypeable`,
`naturalWitnessToNatural`, `naturalWitnessFromNatural` and `naturalWitnessTypeRep` to the
`Keiki.Core` exports. The solver and renderer need the wrapper's runtime type and
conversions without the sealed data constructor. None of them can produce a witness.
The conformance checks are `checkNaturalWitnessValue` for an owner value's round trip
and `checkNaturalWitnessNatural`, which also applies the owner's validity predicate, so
a bounded type fails it.

## Outcomes & Retrospective

Delivered 2026-12-18 in four commits: `2780d2d` (slot identity), `9aeca47` (declared
wrappers), `56f4040` (subtraction proofs and inversion evidence), `ac7d505` (replay,
composition and rendering evidence), plus the documentation commit that closes the plan.
All three IR-10 acceptance criteria hold. AC-1: the count and level machines match
direct `Natural` results, and an unbounded `Integer` oracle floored at zero, forward and on
replay, including `2^130` operands. AC-2: the increment and both subtraction branches
are `VerifiedUnsatisfiable` under `ExactTranslation`, and the `2 − 3` counterexample
replays to `Gap 0`. AC-3: `Revision`, `Score`, the bounded `Percent`, a wrapper's
own `Num`, opaque conversion and projected writes all stay conservative or rejected,
and five compile-failure fixtures pin the declaration boundary.

The final checks, run on the closing tree:

```text
cabal build all                      exit 0, no warnings
cabal test all                       802, 127, 104, 13 examples, 0 failures
just compile-fail-check              11 expected failures
just scxml-check                     7 documents parsed, export matches
just documentation-validate          all bundles OK
okf validate docs/improvement-requests --strict   OK: 10 concepts
strict -Werror=incomplete-patterns   library builds
git diff --check                     clean
```

Two findings mattered beyond the request. First, the slot-identity defect fixed in
Milestone 1 was a real soundness issue: two same-named slots shared one variable and a
satisfiable predicate was reported `VerifiedUnsatisfiable`. That is why Milestone 1 came
first. Second, converting a register for an output makes the field derived, so the wrapped
machine verifies a value that the plain machine only observes. This is stricter, not a
compatibility break, for consistent histories, and the guides and ADR-2 now say so.

Left open: name-shared `PInCtor` fallback atoms for hand-built constructors (see
Surprises & Discoveries); a release; and Keiei adoption through
`mori://shinzui/keiro/okf/improvement-requests/concepts/IR-73`.

Friction triage: no friction entries were recorded under this plan. The only material
costs were the repository's own formatter hook and fixture design choices, which are
part of the work.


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

Several terms recur below. A slot is one named, typed position in a register list or
in a command constructor's field list. `Index` addresses a slot by position: `ZIdx` is
the first slot and `SIdx` steps to the next. An edge may emit several events for one
command. The first is the head and the rest are the tail. A derived field is an output
field computed by arithmetic or a function instead of copied from a command field.
Strict replay consumes a whole log with `applyEventsEither`. Streaming replay consumes
one event at a time with `applyEventStreamingEither`. A snapshot is a saved control
state and register file from which replay can resume by passing that pair to
`applyEventsEither`. Keiki stores none itself. `regFileShapeHash` in
`src/Keiki/Shape.hs` tells a persister whether a snapshot still fits the register list.

On the solver side, a model is the assignment a satisfiable query returns, and a
witness is the concrete register file and command that `symSatExt` rebuilds from it.
This plan also introduces `NaturalWitness`, an evidence value unrelated to solver
witnesses. A term is opaque when the solver sees only a fresh unconstrained variable
for it, as with the `TApp1` and `TApp2` function nodes. A translation is exact when
every node was translated structurally, so both solver answers can be trusted.
`verifyPredicate` reports `VerifiedSatisfiable` or `VerifiedUnsatisfiable` only then
and `UnverifiedOpaque` otherwise. Widening means dropping a relationship from the
formula, which can hide a proof but cannot create one. `symIsBot` returns `True` only
for a definite proof of emptiness. A projection is a `TFieldProj` node reading one
field of a consumer-owned value. A redacted literal is a `TOpaqueLit`, whose value
renderers must not print. An input constructor produced by Keiki's Generic or Template
Haskell derivation carries trusted structural evidence of which constructor it is. One
built by hand with `unavailableInCtor` has only a diagnostic name. The inversion
analysis in `checkInversionAmbiguitySymDetailed` asks whether one observed event could
be replayed through two edges. It models each edge as a candidate with its own command
and a register file shared by both.

Three existing identities already combine position and type and can serve as models
for Milestone 1: `ReplayVarKey` and `ProjectionBaseKey` in `src/Keiki/Symbolic.hs` and
`registerVariable` in `src/Keiki/Core.hs`. `SymVarKey` is not exported, so changing its
constructors leaves the public interface intact. `pureVariable` in `src/Keiki/Core.hs`
also keys by name, but it feeds `provablyOverlap`, where a merged variable can only
lose a proof of overlap. It is out of scope.


## Plan of Work


### Milestone 1. Preserve structural identity through model extraction


Add an `IR-10` group in `test/Keiki/SymbolicSpec.hs`. Construct the two-slot example
using `ZIdx` and `SIdx ZIdx` and assert concrete truth, `VerifiedSatisfiable`,
`symIsBot == False` and a `symSatExt` witness containing 2 and 3. Observe the failure
before changing the implementation. Also test a repeated read of one slot constrained
to two different values, which must remain unsatisfiable.

Replace name-only `RegVar` and `InpVar` keys in `src/Keiki/Symbolic.hs`. Use zero-based
position and concrete type within the register or input namespace. Include trusted
constructor identity for input fields, taken from `inCtorSchemaPath`. Distinguish two
positions even when both encode as integers. Allocate unique solver labels per key and
use the recorded mapping in `extractRegFileAt`, `pickCi` and `symSatExt`. Avoid
reconstructing a label from display text. Preserve the public extraction interface.
Never merge unrelated fields to obtain a contradiction.

Two cases lack a full identity. A constructor made with `unavailableInCtor` has no
structural path. Give each read through it a fresh variable and report the existing
`UnwitnessedInputConstructorIdentity` issue so the result is not exact. Extract a model
value for such a field only when exactly one read was allocated, and otherwise use
`symDefault`. A custom `ExtractRegFile` instance that defines only `extractRegFile`
reaches the reader with position −1. Resolve that request by name when exactly one
allocated key of the requested type carries the name, and otherwise use `symDefault`.
In both cases the concrete recheck already in `symSatExt` discards a wrong candidate.

Test repeated and distinct input reads, same-named constructors with and without
trusted evidence, legacy extraction and projection coexistence. Pass the focused solver
group and existing symbolic tests before adding wrappers. Run `cabal test all` at the
end of this milestone. A prototype of this fallback passed all four suites, so a
failure there points at the new keys and not at the fallback.


### Milestone 2. Exercise a consumer declaration end to end


Create `test/Keiki/NaturalWrapperSpec.hs`, register it in `keiki.cabal` and `test/Spec.hs`
under `IR-10`, and use only exposed modules. The group label must contain the text
`IR-10`, since the focused command selects examples by that substring. Define an
abstract `Count` newtype over `Natural` with derived `Num`. Have the defining module
issue the evidence with `naturalWitness` and export that value but not the constructor.
Derive `Sym` for `Count` with `deriving newtype`, which needs `UndecidableInstances`,
so `symSatExt` can rebuild its registers. Build a machine with a count initially zero,
an increment command and a reset command with distinct event constructors. Use one term
for the increment written to the register and observed in the proof.

In `src/Keiki/Core.hs` add two `Term` constructors carrying that evidence, named here
`TNaturalRead` for the typed structural read and `TNaturalBuild` for construction.
Evaluate conversions directly and build increment with `tadd` on `Natural`.
Teach `gatherInpEntries` and `recomputeDerivedFields` to skip conversions for command
recovery and verify them as derived outputs. Recurse through input reads, constructor
checks, projection detection and opacity checks. Keep unsupported pure overlap and
inversion proofs conservative. Follow every `TArith` match in `src/Keiki/Composition.hs`,
`src/Keiki/Profunctor.hs` and `src/Keiki/Render/Pretty.hs` to preserve type indices,
evidence and redaction when transforming or rendering terms. The compiler will not find
every site. Use the stricter build under Concrete Steps, then read each function over
`Term` that ends in a wildcard arm and decide the new cases explicitly.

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
Evidence for an observed field can come only from a term that carries it, which means
a `TNaturalBuild` at the top of that field. A wrapper-typed field emitted by a bare
register or command read carries none. It keeps its
`InversionUnsupportedObservedFieldCarrier` issue and adds no equality between the two
candidates, so the directly emitted target does not tie their commands together.
In `test/Keiki/FullSymbolicReplayInversionSpec.hs` construct two same-head candidates
whose derived fields differ for all possible inputs, then change one to allow overlap
at the floor. Make the difference depend on the shared registers, for example the gap
of two registers against the same gap plus one, so the proof does not need the two
commands to agree. Adding the one before subtracting instead gives the overlapping
variant. Require a definite disjoint proof in the first case and a retained ambiguity
in the second. Exercise a wrapped guard separately. Missing evidence, opaque functions
and unknown solver results must never justify dropping a warning.

Add compile failures under `test/compile-fail/` and their expected reasons in
`Justfile` for mixed operands, mismatched destinations, unavailable declarations and
coercing one wrapper's evidence to another. Cover two unavailable declarations: a
newtype over a type other than `Natural`, and an abstract `Natural` newtype declared
outside its defining module. The second needs a helper module that hides the
constructor. Put it in `test/compile-fail/support/`, which the fixture glob does not
match, and add `-itest/compile-fail/support` to the `ghc` invocation in the
`compile-fail-check` recipe. The recipe fails on any fixture without an entry in its
expectation table, so add one per fixture using text from the actual GHC message.

Check an unrelated `Revision`, a `Num`-only type, a bounded smart-constructor type,
arbitrary projected writes and an opaque conversion. Verify the last cases retain
existing rejection or conservative results. Run the focused tests, inversion group and
compile-failure checks.


### Milestone 4. Demonstrate replay compatibility and integration


Extend `test/Keiki/RoundTripSpec.hs` using `test/Keiki/RoundTrip.hs`. Compare the
forward vertex and every slot with strict and streaming replay at each complete
command boundary. Check a split within a multi-event output, failure on truncation,
a corrupted gap, a corrupted tail and a command recoverable only from the gap or
tail. Assert failure reason and position. Include a grouped write changing the
accepted level alongside the gap to expose accidental use of updated state.
In `test/Keiki/CompositionStatefulSpec.hs` compare `composeChecked` with sequential
execution. Pin readable and redacted forms in `test/Keiki/Render/PrettySpec.hs`.

Add `test/Keiki/Fixtures/NaturalHistory.hs` and list it in `keiki.cabal`. Define there
a plain `Natural` machine using today's `tadd` and `tsub`, with one command type and
one event type whose fields are all `Natural`. Freeze a small hand-written event
sequence and the expected state after each prefix as literals in that module, and
confirm them against the plain machine before writing any wrapped code. Then define a
second machine over the same command and event types whose registers are wrappers.
It converts only at the register boundary: `TNaturalBuild` when writing a command
field into a register and `TNaturalRead` when an output needs a register value. Every
command field stays `Natural` and is emitted directly, so replay can recover it.
Replay the fixed data through both machines. Compare normalized values after each
prefix, where normalizing means reading every register as a `Natural`. For each
machine also save its own state at a prefix, resume from that pair and replay the
suffix. A snapshot from one machine never fits the other, because their register
types differ. One difference is expected. A register value emitted through
`TNaturalRead` is a derived field and is verified on replay, while the plain machine's
bare register read is accepted as observed. The frozen history is consistent, so both
machines accept it. If the fixture emits such a field, also change its value in a copy
of the history. The wrapped machine must reject that copy and the plain machine is
expected to accept it. Document this stricter check in the guide.

Keep a legacy custom `Num` subtraction with deliberately different semantics as a
regression against silent changes. In `test/Keiki/ShapeSpec.hs`
check that distinct canonical slot identities discriminate snapshots. On mismatch
discard the snapshot and replay the log. A change in arithmetic meaning with identical
shape needs an application-owned semantic version. Leave existing codec goldens intact.

Document the declaration, arithmetic, unsupported cases and replay example in
`docs/guide/user-guide.md` and the proof checks in `docs/guide/symbolic-ci.md`. Both
guides still contain a stale claim that `Natural` arithmetic is opaque to the solver,
in the `warnOpaqueGuards` passage of the user guide and the escape-hatch list of the
CI guide. Correct it, since the new guidance rests on `Natural` subtraction being
structural. Document that reads through a hand-built input constructor no longer share
a solver variable. Update `docs/guide/log.md`, `CHANGELOG.md` and relevant ADRs with
their logs. Explain the impact of new `Term` constructors on exhaustive matches. Run
the final checks and record evidence. Then mark delivery in three places: the `status`
field and body of the IR-10 document with an entry in `docs/improvement-requests/log.md`,
and this plan's `status` in the catalog at `mori/agent-plans.dhall`.


## Concrete Steps


Run from the repository root with GHC 9.12, Cabal, Z3 and just available. Enter
`nix develop` first if the toolchain is missing. Start with the baseline and inventory
the term interpreters.

```bash
z3 --version
cabal test keiki:keiki-test --test-show-details=direct
rg -n 'TArith|TFieldProj|RegVar|InpVar|readModel' src/Keiki
```

The baseline at `8887eef` reported `741 examples, 0 failures`, and a review confirmed
the same count at `5a4c422` with GHC 9.12.4 and Z3 4.16.0. After adding the `Term`
constructors, build the library once with incomplete matches promoted to errors. The
normal build only warns. Use a separate build directory, because Cabal does not
recompile modules that are already up to date when only a warning flag changes, and
the check would then pass without examining anything. At `5a4c422` this command
compiles all 23 library modules and succeeds.

```bash
cabal build keiki --builddir=dist-newstyle/strict --ghc-options=-Werror=incomplete-patterns
```

That build cannot see a wildcard arm. Read these functions and add explicit cases for
the new constructors: `recomputeOne` inside `recomputeDerivedFields`, the two local
`goTerm` helpers that collect recovered command slots, `registerVariable`,
`termRegisterObstacle`, `termLiteralValue` and `pureVariable` in `src/Keiki/Core.hs`,
and `recoveredInputPosition` and `candidateRecoveryPossible` in
`src/Keiki/Symbolic.hs`.

During development use the following focused checks. Require nonzero example counts
for each selected group and a rejection for the intended reason from every
compile-failure fixture.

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
the witness sealed: export the type from `Keiki.Core` without its data constructor,
and make `naturalWitness` the only way to obtain one. The witness stores the two
coercions and the `Typeable` evidence that the solver keys and the renderer need.
Expose the declaration and typed operations along these lines.

```haskell
type role NaturalWitness nominal

naturalWitness :: (Coercible a Natural, Typeable a) => NaturalWitness a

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

---

Revision note (2026-12-18, Claude Fable 5.2): Applied a pre-implementation review made
against `5a4c422`. Scope, milestones and acceptance criteria are unchanged. The
revision names the `naturalWitness` declaration and the two new `Term` constructors,
resolves the Milestone 1 fallback for hand-built input constructors and custom
extraction instances, and states which output fields can carry evidence into the
inversion analysis. It replaces the unspecified "existing plain `Natural` machine" in
Milestone 4 with a dedicated fixture, makes the compile-failure fixtures workable
under the single-module recipe, and names the delivery records. It also defines the
recurring terms and adds a check for matches the compiler will not flag. Each change
closes a gap that would otherwise have been decided silently during implementation.

---
type: Architecture Decision Record
title: Proof gates fail conservatively
description: >-
  Treat only a definite solver Unsatisfiable result as proof of predicate emptiness, keeping
  every proof gate, projection domain, and verification classification conservative under
  solver or encoding uncertainty.
docId: ADR-3
status: Accepted
date: 2026-07-13
timestamp: 2026-12-18T14:00:00Z
generated:
  by: adopt-architecture-decisions/0.8.0
  at: 2026-08-04T16:35:24Z
---

# ADR-0003: Proof gates fail conservatively

- **Plan(s):** `docs/plans/76-symbolic-soundness-solver-unknown-handling-encoding-gap-caveats-and-a-stronger-pure-overlap-check.md`; `docs/plans/79-typed-symbolic-field-projections-over-mapped-consumer-owned-values.md`; `docs/plans/80-harden-natural-symbolic-validation-and-documentation.md`; `docs/plans/82-classify-unconstrained-symbolic-field-projections-conservatively.md`; `docs/plans/83-add-exact-reconstructible-symbolic-field-projection-domains.md`; `docs/plans/85-prove-replay-inverse-candidates-disjoint-from-shared-register-conjuncts.md`; `docs/plans/86-research-a-full-symbolic-replay-inversion-model.md`; `docs/plans/87-add-structural-wire-schemas-for-optional-symbolic-replay-inversion.md`; `docs/plans/89-repair-inversion-compatibility-pairing-and-seal-wire-evidence-boundaries.md`; `docs/plans/90-prove-inverse-candidate-disjointness-from-equality-anchors.md`; `docs/plans/92-preserve-total-and-symbolic-arithmetic-for-natural-wrappers.md`

## Context

keiki uses emptiness checks to bless two guards as disjoint and to
classify an edge as dead. Treating solver uncertainty as proof of
unsatisfiability can accept a nondeterministic model. Approximate numeric
or time encodings can make the symbolic question differ from concrete
Haskell execution.

## Decision

Only a definite solver `Unsatisfiable` result proves a predicate empty.
`Unknown`, `ProofError`, `DeltaSat`, and every other inconclusive result
mean “not proved empty.” They may reject or warn on a valid model, but
they must never bless an unsafe one.

For replay-candidate pairs, the proof formula shares one symbolic register environment but gives
each edge its own command constructor, input fields, outer-arm choices, and opaque atoms. It may
share observed event fields only when typed structural wire evidence proves that both matchers
expose the same positions. Unsupported functions or projections are widened by dropping their
relationships, and absent or untrusted wire evidence makes the full event relation unavailable.
Only definite UNSAT over this conservative formula may suppress an ambiguity warning. The opt-in
checker obtains cross-edge field alignment from trusted `WireSchema` evidence and does not run
from default validation or runtime replay.

Compatibility projection joins each detailed symbolic verdict to its canonical pure warning by
the warning's source vertex and two edge indices, never by list position. Suppression requires
exactly one matching detail with both an `Unsatisfiable` solver status and a proved-disjoint
verdict. A missing key, duplicate key, inconclusive verdict, or enumeration-order drift retains
the warning.

The default solver-free replay check has the same proof polarity. It extracts exact
register-versus-literal conjuncts that every real candidate must satisfy and keys a register by
its structural position and value type. Integral carriers use exact interval intersection.
Standard `Bool` uses exhaustive evaluation of the exact concrete `Eq` or `Ord` closures over the
producer-owned complete list `[False, True]`. Keiki does not trust arbitrary consumer
`Bounded`/`Enum` coverage or infer universal equality anchors for unregistered types, because
Haskell does not enforce the required laws. Unsupported carriers, type-alignment failures,
disjunction, negation, arithmetic, projections, input-field relationships, and opaque
applications are unknown and retain the warning. Dropping an unsupported sibling from a
conjunction is a safe weakening: it may reduce precision but cannot manufacture
unsatisfiability. A contradiction among other supported siblings remains a valid sufficient
proof.

Fixed-width integer types use their exact SBV bit-vector widths. Platform-sized
`Int` remains modeled as unbounded `Integer`; models whose truth depends on
overflow must use an explicit fixed-width type. `UTCTime` is encoded as
picoseconds through POSIX time, but that conversion clamps leap-second day
times and is not a whole-carrier isomorphism. `Text` also exceeds SMT-LIB's
U+2FFFF string ceiling. Consequently whole-carrier exact projection domains
are currently admitted only for `Bool`, `Integer`, `Natural`, and the curated
fixed-width integer types; finite domains remain exact when every literal is
representable. The fast pure validator proves overlaps only inside its
documented structural fragment and stays silent when it cannot prove one.

`Natural` uses an unbounded SMT integer constrained to be non-negative for
every allocated symbolic variable. Equality, ordering, addition, and
multiplication are structural. Subtraction has explicit total-monus semantics
in both interpreters: `a - b = max 0 (a - b)`. The fast pure validator models
`Natural` as the exact interval `[0, infinity)`.

A consumer type reaches that exact `Natural` arithmetic only through a
`NaturalWitness`, which `naturalWitness` creates where GHC can solve
`Coercible a Natural`, that is, where the owner's constructor is in scope.
The witness's role is nominal, so it cannot be coerced to another wrapper.
Keiki never infers representation from `Num`, `Typeable`, `Generic`, a name,
or a projection, and never reinterprets a wrapper's own `Num` as `Natural`
arithmetic: such a term is `UnsupportedNaturalObservation` and conservative.
A type whose smart constructor rejects some naturals must not be declared;
`checkNaturalWitnessNatural` makes that owner law testable, and exact proofs
over a declared type are conditional on it, as for exact projections.

Symbolic variable identity is structural. A register variable is keyed by
slot position and value type, a trusted input read by its constructor's
structural path, field position and type, and every read through a
hand-built constructor gets a fresh variable with a conservative
`UnwitnessedInputConstructorIdentity` issue. Labels and diagnostic names are
never identity: sharing one variable between distinct slots manufactures
false relationships, and so false UNSAT. Witness extraction uses the same
keys and resolves a legacy name-only request only when exactly one variable
carries the name.

In replay-candidate pairs, an aligned observed field of a declared wrapper
type is related through its `Natural` value only when one candidate builds
the field with the witness. A field that both candidates merely read from
the command adds no equality, because a wrapper's `Eq` is not proved to agree
with its representation.

A typed field projection over a consumer-owned value is modeled as a
free scalar with structural, nominal identity. Soundness is the one-way
concrete-to-symbolic simulation: for every concrete owner, constrain the
scalar to the total getter result and symbolic predicate evaluation must
agree with concrete evaluation. Keiki does not claim the converse. A
model containing free projection values need not correspond to any
constructible owner, and `symSatExt` does not reconstruct such owners.
This over-approximation may conservatively reject a valid proof gate; it
must not manufacture an unsatisfiability proof.

An `exactFieldWitness` opts a nominal projection tag into a stronger contract.
Its `ProjectionDomain` is a closed backend-neutral description of the getter's
exact image: a non-empty finite set, a validated full-string `TextPattern`, or
a whole carrier whose symbolic representation Keiki has classified as an
isomorphism. The same domain value drives concrete membership and the SBV
constraint. The declaration also supplies a partial inverse that must accept
every domain key and return a canonical owner whose getter round-trips to that
key. `checkFieldProjectionOwner` and `checkFieldProjectionKey` make both laws
executable for consumer and generated conformance suites.

Per-projection exactness is not predicate-global relational exactness. A base
path may use one nominal exact projection tag repeatedly, but two distinct
tags over one owner or a direct owner read combined with any projection remain
conservative: independent solver variables do not encode their joint owner
relation. Distinct structural bases remain independent. An input projection is
exact only when the complete predicate logically implies its matching
constructor guard. Projection arithmetic and ordering remain conservative;
the exact surface is structural equality and its negation.

Exact verification and compatibility emptiness therefore use different
classifications. `verifyPredicate` reaches `VerifiedSatisfiable` or
`VerifiedUnsatisfiable` only for a translation-exact predicate, meaning every
satisfying symbolic valuation corresponds to concrete values under the
documented carrier laws. A released one-way `fieldWitness` carries no exact
domain evidence, so any predicate containing its `TFieldProj` is
`UnverifiedOpaque`. By contrast, `symIsBot` may still prove that predicate
empty: definite unsatisfiability over the larger free-scalar domain also
proves the smaller concrete domain empty. Its `False` result means only “not
proved empty.”

`symSatExt` concretely evaluates every reconstructed candidate before
returning it. A free projection value, opaque `TApp1`/`TApp2` assignment, or
non-`Sym` equality fallback that cannot be realized by the reconstructed
registers and input yields `Nothing`. A constructor-guard violation during
that concrete check also yields `Nothing`. These outcomes mean “no concrete
witness recovered,” never proof of unsatisfiability.

`verifyPredicateDetailed` preserves solver status, translation strength, and
checked path-local `ProjectionModel` values. A satisfying exact projection
model is decoded only after domain membership, inverse success, and getter
round-trip checks; failure is a projection contract violation. A path-local
model is not by itself a complete `(RegFile, input)` witness. `symSatExt` may
install a relation-safe reconstructed owner at the matching structural path,
but still returns it only after the complete candidate passes concrete
evaluation. Detailed determinism and dead-edge analyses retain the same single
solver result and edge attribution used by their compatibility projections.

Exact projection declarations shift one proof boundary. Runtime model checks
can catch an inverse that rejects an admitted key or returns a non-round-
tripping owner. They cannot observe a domain that omits a key produced by a
real owner, because that under-declaration can manufacture a false UNSAT before
any satisfying model exists. Therefore `VerifiedUnsatisfiable`, `symIsBot`, a
determinism disjointness blessing, and a dead-edge proof for predicates using
`exactFieldWitness` are sound only conditional on the declaration laws.
Predicates using only the one-way `fieldWitness` retain the unconditional
over-approximation guarantee. Generators that emit exact witnesses must also
emit conformance tests exercising the owner-side law.

## Consequences

- A solver timeout or unsupported theory can produce a conservative CI
  failure instead of a false pass.
- `not . symIsBot` means only “not proved empty,” not “proved
  satisfiable”; callers needing that claim must request a witness.
- Fixed-width overflow and sub-second time guards agree with concrete
  execution.
- `Natural` equality, ordering, total-monus arithmetic, witnesses, and pure
  interval overlaps respect the non-negative domain.
- Declared `Natural` wrappers share that exact arithmetic, while undeclared
  types, a wrapper's own `Num`, and opaque conversions stay conservative.
  `Term` therefore carries explicit conversion constructors that every
  exhaustive walker must handle.
- The pure validator has no false-positive overlap warnings in its
  supported fragment, but it can miss unsupported predicate shapes.
- One-way projection-backed satisfiability values are scalar abstractions.
  Exact projection models contain checked path-local reconstructed owners, and
  only relation-safe owners may contribute to a full `symSatExt` witness.
- Path identity and proof strength are separate: repeated projection reads
  remain one shared symbolic variable even when the containing predicate is
  not translation-exact.
- Every `Just` returned by `symSatExt` satisfies concrete `models`; callers
  needing proof of emptiness must continue to use `symIsBot`.
- Exact-domain proof strength is conditional on generated or consumer-owned
  declaration-law coverage, especially the owner-to-domain direction that no
  solver model can test.
- Full symbolic replay inversion is an available optional proof gate. Its compatibility projection
  removes only pairs whose uniquely keyed detailed result is definitely UNSAT and proved
  disjoint; missing or duplicate details, missing schemas, unsupported relations, timeouts, and
  solver failures preserve the existing warning.
- Default replay inversion remains solver-free and removes only warnings backed by an exact
  shared-register necessary-condition contradiction. Exact evidence may be an integral interval
  or exhaustive producer-owned Bool domain; consumer enumerations and unregistered equality
  anchors do not qualify. Every other verdict retains an actionable warning rather than blessing
  the pair.

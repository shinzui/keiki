---
type: Tutorial
title: "keiki User Guide"
description: "Learn to author aggregates, run forward decisions and replay, derive views, compose transducers, and use symbolic analysis."
docId: DOC-24
tags: [tutorial, authoring, builder, replay]
generated:
  by: human:nadeem
  at: "2026-08-04T20:42:41Z"
---

# keiki User Guide

This guide is the action-oriented companion to the conceptual
foundations. It walks through authoring an aggregate with
`Keiki.Builder`, running forward decisions and structured replay,
deriving `Acceptor` and per-vertex views, composing transducers, and
opting in to the symbolic analyses. The glossary at the end defines
every keiki-specific and automata-theory term used along the way.

If you have not read the foundations yet, the recommended path is:

1. `docs/foundations/02-event-sourcing-and-the-decider.md` — the
   `decide` / `evolve` comparison vocabulary that motivates keiki's
   separate forward-decision and replay operations.
2. `docs/foundations/03-finite-automata-and-transducers.md` — what an
   FST is and why edges look the way they do.
3. `docs/foundations/05-data-carrying-alphabets.md` — predicates
   instead of enumerated symbols, register files, the
   symbolic-register transducer.

Then this guide.

---

## 1. Prerequisites

A keiki aggregate module needs a small set of GHC extensions and
imports. The minimum:

```haskell
{-# LANGUAGE BlockArguments      #-}
{-# LANGUAGE DataKinds           #-}
{-# LANGUAGE DeriveGeneric       #-}
{-# LANGUAGE GADTs               #-}
{-# LANGUAGE OverloadedLabels    #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE QualifiedDo         #-}
{-# LANGUAGE TemplateHaskell     #-}
{-# LANGUAGE TypeApplications    #-}

import           Keiki.Core
import qualified Keiki.Builder       as B
import           Keiki.Builder       ((.=))
import           Keiki.Generics      (emptyRegFile)
import           Keiki.Generics.TH   (deriveAggregateCtors, deriveWireCtors, deriveView)
```

Why each extension:

| Extension | What it lets you write |
|---|---|
| `BlockArguments` | `B.from V do … ` without parens around the `do` |
| `DataKinds` | The promoted slot list `'[ '("email", Text), … ]` |
| `DeriveGeneric` | Lets `deriveAggregateCtors` / `deriveWireCtors` reflect on payload records |
| `GADTs` | The B-view singletons emitted by `deriveView` |
| `OverloadedLabels` | `#email` resolves to an `IndexN "email" rs r` |
| `OverloadedRecordDot` | `d.email` resolves to an input projection via `PayloadProj` |
| `QualifiedDo` | `B.do { … }` desugars to `Keiki.Builder.>>=` (the indexed bind) |
| `TemplateHaskell` | The TH splices that generate per-ctor helpers |
| `TypeApplications` | `slot @"email"` pins the slot name |

**Importing the operator unqualified is not optional.** `(B..=)` is
unreadable; `import Keiki.Builder ((.=))` is the canonical form.

---

## 2. Quick start: a one-edge aggregate

The smallest useful aggregate. Two control vertices, one command,
one event. Compiles and runs.

```haskell
-- 1. Domain types.
data SendEmailData = SendEmailData
  { recipient :: Text, subject :: Text, at :: UTCTime }
  deriving (Eq, Show, Generic)
data EmailCmd = SendEmail SendEmailData
  deriving (Eq, Show, Generic)

data EmailSentData = EmailSentData
  { recipient :: Text, subject :: Text, at :: UTCTime }
  deriving (Eq, Show, Generic)
data EmailEvent = EmailSent EmailSentData
  deriving (Eq, Show, Generic)

-- 2. Register file (the data the transducer remembers).
type EmailRegs =
  '[ '("emailRecipient", Text)
   , '("emailSubject",   Text)
   , '("emailSentAt",    UTCTime)
   ]

-- 3. Control vertices.
data EmailVertex = EmailPending | EmailSentVertex
  deriving (Eq, Show, Enum, Bounded)

-- 4. TH-derived helpers.
$(deriveAggregateCtors ''EmailCmd ''EmailRegs
    [ ("SendEmail", "SendEmail") ])

$(deriveWireCtors ''EmailEvent
    [ ("EmailSent", "EmailSent") ])

-- 5. The transducer.
emailDelivery
  :: Guarded EmailRegs EmailVertex EmailCmd EmailEvent
emailDelivery = B.buildTransducer EmailPending emptyRegFile
                  (\case EmailSentVertex -> True; _ -> False) do
  B.from EmailPending do
    B.onCmd inCtorSendEmail $ \d -> B.do
      B.slot @"emailRecipient" .= d.recipient
      B.slot @"emailSubject"   .= d.subject
      B.slot @"emailSentAt"    .= d.at
      B.emit wireEmailSent EmailSentTermFields
        { recipient = d.recipient
        , subject   = d.subject
        , at        = d.at
        }
      B.goto EmailSentVertex
```

That's the whole aggregate. Read it top to bottom: domain types,
slot list, vertex enum, two TH splices, and one builder block. The
`onCmd` body reads like a state-machine description.

The next sections walk through every line of the builder block in
detail.

---

## 3. The four-layer authoring model

Each keiki aggregate has four layers, each with its own surface:

```
┌────────────────────────────────────────┐
│ buildTransducer  — top-level entry     │   plain Monad  (Prelude.do)
├────────────────────────────────────────┤
│ from V do …      — group by vertex     │   plain Monad  (Prelude.do)
├────────────────────────────────────────┤
│ onCmd / onEpsilon do …  — one edge     │   plain Monad  (Prelude.do)
├────────────────────────────────────────┤
│ slot @… .= …            — edge body    │   indexed Monad (B.do)
│ emit / requireEq / goto                │
└────────────────────────────────────────┘
```

The innermost layer is *indexed* — the type-level slot-set written
so far is part of every step's type. Everything else is a plain
`Monad`. Practically: use `Prelude.do` for the outer three layers
and `B.do` for the edge body.

### 3.1 `buildTransducer`

The entry point. Takes the initial vertex, the initial register
file, a finality predicate, and a `VertexBuilder` block:

```haskell
buildTransducer
  :: (Bounded v, Enum v, Eq v, Show v)
  => v                            -- initial vertex
  -> RegFile rs                   -- initial register file
  -> (v -> Bool)                  -- isFinal predicate
  -> VertexBuilder rs ci co v ()
  -> SymTransducer (HsPred rs ci) rs v ci co
```

A vertex not mentioned in any `from` block defaults to terminal
(`[]` outgoing edges). To assert "this vertex is intentionally
terminal" without declaring edges, write
`B.from V (Prelude.pure ())`.

`emptyRegFile` (from `Keiki.Generics`) gives an initial register
file where every slot is bound to a deferred `"uninit: <slot>"`
error — reading an uninitialised slot crashes with a targeted
message instead of returning `undefined` silently.

### 3.2 `B.from V do …`

Groups the outgoing edges of one source vertex. The block contains
`onCmd` / `onEpsilon` calls. Each call adds one edge to the
vertex's outgoing list.

```haskell
B.from PotentialCustomer do
  B.onCmd inCtorStart  $ \d -> B.do … 
  B.onCmd inCtorCancel $ \d -> B.do … 
```

### 3.3 `onCmd` and `onEpsilon`

Two flavours of edge:

- **`onCmd`** — the edge fires on a specific input constructor.
  The first argument is an `InCtor` (one of the `inCtor<Short>`
  values produced by `deriveAggregateCtors`); the body receives a
  `PayloadProj` handle so you can write `d.fieldName` to project
  the input's fields. The guard starts as `matchInCtor ic`.
- **`onEpsilon`** — the edge fires without consuming an input
  constructor (the ε-edge). The body receives no payload handle.
  The guard starts as `PTop` and any `requireEq` / `requireGuard`
  conjuncts narrow it.

For ordinary command-cycle aggregates, prefer `onCmd` even when
the transition emits no public event. A silent but command-triggered
transition should usually be written as `B.onCmd inCtorContinue`
with `B.noEmit`: the command constructor still selects the edge,
the symbolic checks can see that selector, and replay remains tied
to a real input. Reach for `onEpsilon` only when the transition is
truly internal: it should be able to advance from the current vertex
without reading a command payload at all.

```haskell
B.onCmd inCtorStart $ \d -> B.do            -- d :: PayloadProj rs ci ifs
  B.slot @"email" .= d.email                -- input field projection
  B.goto Registering

B.onEpsilon $ B.do                          -- no payload handle
  B.requireEq #x #y                         -- conjunct an Eq guard
  B.goto OtherVertex
```

### 3.4 The edge body

Inside `B.do { … }`, the available operations:

| Operation | Effect on the partial edge |
|---|---|
| `slot @"name" .= term` | Append a register write to the update |
| `requireEq a b` | Conjoin `a .== b` to the guard |
| `requireGuard p` | Conjoin an arbitrary `HsPred` to the guard |
| `emit wc rec` | Set the output to a packed event |
| `emitWith ic wc rec` | Same, supplying `InCtor` explicitly |
| `noEmit` | Declare an intentional ε-output (required when there is no `emit`) |
| `goto V` | Set the target vertex (required exactly once) |

The order doesn't matter for correctness — the builder folds them
into one `Edge` value at finalize time — but the conventional
reading order is `requireEq` → register writes → `emit` → `goto`.

Every edge must choose its output intent: call `emit`/`emitWith` one or
more times, or call `B.noEmit`. Omitting all three is an eager
`DefectMissingOutputIntent`, reported with the source vertex and edge
index as soon as the built transducer is evaluated. `noEmit` is
idempotent and remains compatible with later `emit` calls, but its
important role is making deliberate silence explicit. For a persisted
event stream, also run `validateTransducer defaultValidationOptions`:
an output-free edge that changes the vertex or registers is a
`StateChangingEpsilon`, because replay cannot reproduce that state
change from the event log.

#### Writing guards with operators (EP-45)

A guard passed to `requireGuard` (or written directly as the `guard`
field of an `Edge`) is an `HsPred`. You can spell it out with the data
constructors — but it reads far better with the dot-prefixed operators,
which are thin definitional aliases for those constructors. Compare:

```haskell
-- with the constructors
approvalGuard =
  PCmp CmpGe (proj #appCreditScore) (lit approvalThresholdScore)
    `PAnd`
  PEq (proj #appEmploymentVerified) (lit True)
    `PAnd`
  PCmp CmpLe (proj #appRequestedAmount)
             (tmul (proj #appCreditScore) (lit 1000))

-- with the operators (same AST, byte-for-byte)
approvalGuard =
       proj #appCreditScore .>= lit approvalThresholdScore
  .&&  proj #appEmploymentVerified .== lit True
  .&&  proj #appRequestedAmount .<= proj #appCreditScore .* lit 1000
```

The full operator set, all mirroring their Prelude counterparts:

| Group | Operators | Fixity | Alias for |
|---|---|---|---|
| Relational (build `HsPred`) | `.<` `.<=` `.>` `.>=` `.==` `./=` | `infix 4` | `PCmp` / `PEq` |
| Logical (combine `HsPred`) | `.&&` / `.\|\|` / `pnot` | `infixr 3` / `infixr 2` | `PAnd` / `POr` / `PNot` |
| Arithmetic (build `Term`) | `.+` `.-` `.*` | `infixl 6` / `infixl 6` / `infixl 7` | `tadd` / `tsub` / `tmul` |

Because the fixities match `Prelude`, `.*` binds tighter than `.+`, the
arithmetic binds tighter than the relational operators, and those bind
tighter than `.&&`/`.||` — so `proj #x .<= proj #y .* lit 1000` needs no
parentheses around the right operand, and `p .&& q .|| r` parses as
`(p .&& q) .|| r`.

Two cautions. Keep spaces around the operators (`lit a .* lit b`, not
`lit a.*lit b`): a dot touching an identifier is `OverloadedRecordDot`
field access, not an operator. And if you import `Data.SBV` alongside
`Keiki.Core`/`Keiki.Symbolic`, import it qualified — SBV exports the
same operator names (`Keiki.Symbolic` already does this internally, so
the operators are unambiguous when you import only `Keiki.Symbolic`).

If your project re-exports `lens`/`generic-lens` and the bare `(.>)`
clashes (in `lens`, `(.>)` is optic composition; in keiki it is
greater-than), see
[Generic-lens and label reads](generic-lens-and-label-reads.md) §6 for
the import recipe — `hiding ((.>))`, the qualified `Keiki.Operators`
module, or the clash-free `B.requireGt` guard verb — and the
`requireGt`-vs-`requireGuard (x .> y)` guidance.

The verbose carrier signatures also have synonyms: `Pred rs ci` for
`HsPred rs ci`, `Guarded rs s ci co` for
`SymTransducer (HsPred rs ci) rs s ci co`, and `SymGuarded rs s ci co`
(in `Keiki.Symbolic`) for the SBV-backed carrier.

Guarding on collection contents (membership, "all resolved", size)
has no structural operator today, so it needs an opaque `TApp` the
symbolic checker can't see through — enable `warnOpaqueGuards` to
audit for it and see §8's "Opaque guards and collections".

#### Slot writes

`slot @"name"` is a `IndexN "name" rs r` value tagged at the type
level with the slot name. `(.=)` writes a `Term` to the indexed
slot, and the slot name is added to a phantom `[Symbol]` index on
the indexed monad. **Writing twice to the same slot fails to
compile** — the `Disjoint` constraint on `(.=)` raises a
`TypeError` naming the duplicated slot.

`(=:)` is an exact synonym for `(.=)` (same `infixr 6` fixity, same
result) for modules that also import `Control.Lens`, whose own `.=`
would otherwise force `import Control.Lens hiding ((.=))`. A
colon-prefixed `:=` is *not* possible — GHC reserves colon-prefixed
operators for data constructors — so the escape spelling is `=:`. If
your project uses `generic-lens`, see
[Generic-lens and label reads](generic-lens-and-label-reads.md) for the
import discipline that keeps the `.=` clash (and bare `#slot` reads)
from biting.

#### Terms — what goes on the right of `.=` and inside `emit`

A `Term rs ci r` is a small AST, not a Haskell function. The
constructors:

| Term | Smart constructor | Meaning |
|---|---|---|
| `TLit r` | `lit r` | A literal value |
| `TReg ix` | `proj ix`, `#name`, or `reg @"name"` | Read register slot |
| `TInpCtorField ic ix` | `inpCtor ic ix`, or `d.fieldName` | Read input ctor's field |
| `TApp1 f t` / `TApp2 f a b` | (no helper) | Apply opaque Haskell fn (escape hatch) |

In an `onCmd` body the `d.fieldName` form is the most readable.
For register reads, `#name` is the OverloadedLabels form: it resolves
through the `IsLabel s (Term rs ci r)` instance to a `TReg` (an
`Index`-based read), and is the lightest form wherever GHC can infer the
slot list `rs` and value type `r` (e.g. the right-hand side of `.=`).
Where inference fails — a hand-written guard conjunction, or an output
field — bare `#name` needs the verbose `proj (#name :: Index Regs Ty)`
annotation; `reg @"name"` is the annotation-free form for those
positions, pinning the name with a type application exactly as
`slot @"name"` does on the write side. If your prelude re-exports
`generic-lens`, its `IsLabel` instance *shadows* keiki's and the bare
`#name` read path is unavailable — use `reg @"name"` (it goes through a
type application, not an overloaded label, so it is unaffected). See
[Generic-lens and label reads](generic-lens-and-label-reads.md).

#### `emit` — two forms

The TH splice `deriveWireCtors` emits, for each event constructor,
a paired `wire<Short>` value and a `<Ctor>TermFields` record. The
record shape mirrors the event payload's field names but its
fields are `Term`-typed. Use the record form by default:

```haskell
B.emit wireRegistrationStarted RegistrationStartedTermFields
  { email       = d.email
  , confirmCode = d.confirmCode
  , at          = d.at
  }
```

The lower-level operator form is also accepted (same overload via
`ToOutFields`), useful for ad-hoc cases:

```haskell
B.emit wireEmailSent (d.recipient *: d.subject *: d.at *: B.oNil)
```

Inside `onEpsilon` (no `InCtor` is bound), `emit` is a compile-time
type error; use `emitWith ic wc rec` when the edge really emits.

Most `onEpsilon` edges should be silent and therefore use
`B.noEmit`. If an internal edge really does
need to emit a public event, use `emitWith` so the output remains
invertible: `emitWith` supplies the `InCtor` witness that ordinary
`emit` recovers from `onCmd`.

#### `goto` and termination

Every edge body must call `B.goto V` exactly once. Missing or
duplicated `goto` is caught at finalize time (when
`buildTransducer` evaluates the builder) with a runtime error
naming the source vertex and edge index. **This is one of the few
errors caught at runtime rather than compile time** — if you
forget a `goto` in a deeply nested case, expect to see the message
when the module first evaluates `buildTransducer`.

### 3.5 The `B.do` vs `Prelude.do` distinction

```haskell
emailDelivery = B.buildTransducer … do            -- VertexBuilder    → Prelude.do
  B.from EmailPending do                          -- EdgeListBuilder  → Prelude.do
    B.onCmd inCtorSendEmail $ \d -> B.do          -- EdgeBuilder      → B.do
      B.slot @"emailRecipient" .= d.recipient
      B.emit wireEmailSent …
      B.goto EmailSentVertex
```

If you accidentally use `B.do` at the outer layers, you'll get a
type error about `EdgeBuilder`'s indexed bind not matching the
plain `VertexBuilder` shape. If you use `Prelude.do` inside an
edge body, the slot-write static check disappears (each `(.=)`
typechecks alone but duplicates are no longer flagged).

---

## 4. The TH derivations

A handful of splices replace what would otherwise be ~14
hand-written declarations per aggregate. Sections 4.1–4.2 cover the
enumerated command/event forms, 4.3 the zero-spec and fused
shortcuts, and 4.4 the B-presentation view.

### 4.1 `deriveAggregateCtors ''Cmd ''Regs [ ("Ctor", "Short"), … ]`

For each entry `(ConstructorName, ShortName)`, emits three
top-level declarations:

| Declaration | Type | Use |
|---|---|---|
| `inCtor<Short>` | `InCtor Cmd ifs` | Pass to `B.onCmd` |
| `inp<Short> :: HasIndexN n ifs r => IndexN n ifs r -> Term rs ci r` | helper | Hand-written `inp<Short> #fieldName` (rare — `d.fieldName` is preferred) |
| `is<Short> :: HsPred rs ci` | predicate | Hand-written guard expression: `requireGuard isStart` etc. |

Singleton (no-payload) constructors get `inCtor<Short>` and
`is<Short>` only — `inp<Short>` is omitted because `Index '[]` is
uninhabited.

### 4.2 `deriveWireCtors ''Event [ ("Ctor", "Short"), … ]`

For each entry, emits:

| Declaration | Type | Use |
|---|---|---|
| `wire<Short>` | `WireCtor Event fs` | First arg of `B.emit` |
| `<Ctor>TermFields rs ci` | record | Second arg of `B.emit` (field-keyed form) |

The record's field names are the event payload's field names; its
field types are `Term rs ci <FieldType>`. So inside an edge body
you can write:

```haskell
B.emit wireRegistrationStarted RegistrationStartedTermFields
  { email       = d.email          -- Term rs ci Text
  , confirmCode = d.confirmCode    -- Term rs ci Text
  , at          = d.at             -- Term rs ci UTCTime
  }
```

A wrong-field-order or missing-field bug becomes a compile error.

### 4.3 Zero-spec and fused forms (`*All` / `deriveAggregate`)

In the common case the short name *is* the constructor name, so the
`(constructorName, shortName)` spec list in 4.1/4.2 is pure
boilerplate that repeats what the compiler already knows. Three
splices remove it by enumerating the sum type's constructors and
defaulting each short-name suffix to the constructor's own name:

| Splice | Replaces | Emits |
|---|---|---|
| `deriveAggregateCtorsAll ''Cmd ''Regs` | `deriveAggregateCtors` (no spec list) | `inCtor<Ctor>` / `inp<Ctor>` / `is<Ctor>` per command ctor (singletons omit `inp<Ctor>`) |
| `deriveWireCtorsAll ''Event` | `deriveWireCtors` (no spec list) | `wire<Ctor>` plus, for record-payload events, `<Ctor>TermFields` + its `ToOutFields` instance |
| `deriveAggregate ''Cmd ''Regs ''Event` | both of the above, fused | everything the two `*All` variants emit, in one splice |

So an aggregate's entire command- and event-side plumbing collapses
to a single line:

```haskell
$(deriveAggregate ''OrderCmd ''OrderCartRegs ''OrderEvent)
```

The generated declarations are byte-for-byte the ones the enumerated
forms produce when every short name equals its constructor name — see
`jitsurei/src/Jitsurei/OrderCart.hs`, which uses exactly this line.

**Rule of thumb.** Reach for the `*All` / fused forms whenever every
short name equals its constructor name (the overwhelmingly common case).
When *most* names match but a few need an abbreviation — or you want to
skip a constructor entirely — use the `*With` forms below rather than
hand-listing every `(ctor, ctor)` identity pair in the enumerated
`deriveAggregateCtors` / `deriveWireCtors`.

### 4.3.1 Overrides and excludes: the `*With` forms

`deriveAggregateCtorsWith` / `deriveWireCtorsWith` enumerate the sum type
like `*All`, but take an options record so you can override the short-name
suffix for individual constructors and exclude others — without spelling
out the identity mappings:

```haskell
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

$(deriveAggregateCtorsWith ''IncidentCommand ''IncidentRegs
    defaultDeriveCtorOptions
      { suffixOverrides = Map.fromList [("DeclareIncident", "Declare")]
      })   -- every ctor enumerated; only DeclareIncident → inCtorDeclare / inpDeclare / isDeclare

$(deriveWireCtorsWith ''IncidentEvent
    defaultDeriveWireOptions
      { suffixOverridesW = Map.fromList [("IncidentDeclared", "Declared")]
      , excludeCtorsW    = Set.fromList ["LegacyMigratedEvent"]
      })
```

The options:

| Field | Type | Effect |
|---|---|---|
| `suffixOverrides` / `suffixOverridesW` | `Map String String` | constructor name → short-name suffix for its helpers; absent ctors default to their own name |
| `excludeCtors` / `excludeCtorsW` | `Set String` | constructors to skip entirely (no helpers generated) |

Every key in either field **must** be an actual constructor of the named
sum type, and the resolved short names must be unique — an unknown key or a
duplicate aborts the splice at compile time with a precise message. For a
constructor present in the overrides, the generated declarations are
byte-for-byte identical to the enumerated `deriveAggregateCtors` /
`deriveWireCtors` for the same `(ctor, short)` pair. `defaultDeriveCtorOptions`
/ `defaultDeriveWireOptions` (empty overrides, empty excludes) make the
`*With` forms behave exactly like the `*All` forms.

### 4.4 `deriveView ''Vertex ''Regs "SVertex" "View" "view" [ … ]`

Emits the **B-presentation view** — a per-vertex projection that
exposes only the slots the vertex actually uses:

| Output | Shape |
|---|---|
| `data SVertex (v :: Vertex) where SV1 :: SVertex 'V1; …` | singletons GADT |
| `data View (v :: Vertex) where V1V :: ... -> View 'V1; …` | per-vertex record (live slots only) |
| `view :: SVertex v -> RegFile rs -> View v` | the projection |

You can then pattern-match on `view SConfirmed regs` and the
record selectors are guaranteed to be live slots. The view is
**opt-in** — the transducer doesn't reference it; consumer code
(serialisers, UI) does.

### 4.5 JSON event codecs (sibling package)

keiki core is intentionally **codec-free** — the pure layer talks only
typed Haskell values, and `keiki.cabal` has no `aeson` dependency. When
you need to persist your event sum as JSON, the sibling package
`keiki-codec-json` derives a `kind`-discriminated codec skeleton:

```haskell
import Keiki.Codec.JSON.Event (deriveEventCodecSkeleton, defaultEventCodecOptions)

$(deriveEventCodecSkeleton defaultEventCodecOptions ''OrderEvent)
-- also emits orderEventSchemaVersion
```

Each generated envelope carries a resolved `kind` and an in-band `v`
schema version. Constructor renames can pin their historical wire kinds;
additive fields can provide missing-key defaults; structural migrations
use a compile-time-complete chain of one-envelope-to-one-envelope
upcasters. Its other key property is **no silent generic fallback**: a payload field is
handled by an explicit override, a passthrough instance, or it forces a
compile-time decision (`FailAtCompileTime`) — so the stored JSON cannot
drift from the event shape. It consumes no keiki-core symbols and the
generated code, built by TH quotation, keeps `aeson` out of your module's
import surface. See the `keiki-codec-json` package's
`Keiki.Codec.JSON.Event` haddock for the full options and a worked
example. Do **not** hand-write event JSON in keiki core.

---

## 5. Running a transducer

Once `buildTransducer` returns a `SymTransducer`, the runtime
operations are in `Keiki.Core`:

| Function | Type | What it does |
|---|---|---|
| `delta t s regs ci` | `Maybe (s, RegFile rs)` | Forward step on a command (control + register update) |
| `omega t s regs ci` | `[co]` | Events emitted by the unique firing edge (`[]` for ε) |
| `step t (s, regs) ci` | `Maybe (s, RegFile rs, [co])` | `delta` and `omega` paired; the event list is `[]` for an ε-edge and length-2+ for a multi-event edge |
| `stepEither t (s, regs) ci` | `Either (StepFailure s) (s, RegFile rs, [co])` | like `step`, but on rejection returns *why* instead of `Nothing` |
| `stepDetailedEither t (s, regs) ci` | `Either (StepFailure s) (StepSuccess rs s co)` | Forward step plus the exact selected local `EdgeRef` and `Live` mode |
| `applyEventStreamingEither t wrapper regs co` | `Either (ReplayStepFailure s co) (InFlight s co, RegFile rs)` | Replay one observed event with exact inversion/queue diagnostics |
| `replayEvents t seed events` | `Either (ReplayFailure s co) (InFlight s co, RegFile rs)` | Replay from any streaming seed; a page may end `InFlight` |
| `applyEventsEither t seed events` | `Either (ReplayFailure s co) (s, RegFile rs)` | Strict chunk replay; rejects a truncated multi-event chain |
| `applyEventsDetailedEither t seed events` | `Either (ReplayFailure s co) (ReplaySuccess rs s)` | Strict chunk replay plus an ordered completed-edge attribution trace |
| `reconstituteEither t events` | `Either (ReplayFailure s co) (s, RegFile rs)` | Strict full-log replay from the transducer's initial state |
| `reconstituteDetailedEither t events` | `Either (ReplayFailure s co) (ReplaySuccess rs s)` | Detailed strict replay from the initial state |

`delta`, `omega`, and `applyEvent` use **concrete predicate
evaluation** (`evalPred`) — there is no solver in this path.

#### Explaining a rejection with `stepEither`

`step` collapses every failure into `Nothing`. When you need to know *why*
a command was rejected — for a command processor's error response, a log,
or a test — use `stepEither`, which returns the identical success triple on
the `Right` and a `StepFailure s` on the `Left`:

```haskell
data StepFailure s
  = NoOutgoingEdges s                          -- the vertex has no outgoing edges
  | NoMatchingEdge  s [RejectedEdgeSummary s]  -- edges exist, none matched the command
  | AmbiguousEdges  s [MatchedEdgeSummary s]   -- two or more guards matched (nondeterminism!)
```

`AmbiguousEdges` is the one to watch: it means two outgoing guards both
held for one command — a single-valuedness violation that `step` would
hide. It is the runtime witness of the same property `validateTransducer`'s
`NondeterministicPair` / `checkTransitionDeterminismSym` prove at build time
(§8). Treat it as a defect, not an ordinary rejection. Keep `step` on hot
paths where a bare accept/reject is enough.

### 5.1 Attributing successful edges

Use `stepDetailedEither` when success must identify the declared edge that
actually ran. Its `StepSuccess` contains the selected `EdgeRef`, `Live` mode,
post-state, registers, and ordered outputs. Erasing the edge and mode gives the
exact `stepEither` success; both operations return the same `StepFailure`.

An `EdgeRef` is a source vertex plus a zero-based position in `edgesOut` for
one concrete transducer construction. It is excellent diagnostic and runtime
evidence, but it is not a durable semantic identifier: reordering outgoing
edge declarations changes the index. Do not persist it as an application
contract. Equal targets, outputs, or post-state observations also do not prove
edge identity—distinct guarded siblings can share all three.

`applyEventsDetailedEither` and `reconstituteDetailedEither` return a
`ReplaySuccess` whose trace factors the observed event word by completed edge.
Each `ReplayAttribution` records the exact local edge, the actual `Live` or
`ReplayOnly` phase, source and target, a zero-based half-open span `[start,end)`,
and its positive event count. Empty input returns an empty trace. For non-empty
successful input, spans partition `[0,length events)` without gaps or overlap,
counts equal span lengths and declared output-word lengths, adjacent entries
form a source/target path, and the final target is the returned state.

Replay remains live-first: a matching live edge wins over a replay-only twin.
A multi-event edge contributes one entry only after its complete pending tail
has matched; tail events are not separate transitions. Epsilon-output edges are
observable through detailed forward stepping but cannot appear in a replay
trace because they consume no stored event. A failed or truncated strict replay
returns the exact existing `ReplayFailure` and no partial trace.

Compatibility replay calls the same evaluator with a nullary no-trace policy
and keeps O(1) auxiliary trace state. Detailed replay deliberately retains O(k)
entries for k completed edges. Choose it when attribution is needed; existing
hydration paths do not materialize and erase a trace.

### 5.2 Structured replay failures

The release API deliberately has no `Keiki.Decider` façade. Its
defensive `evolve` policy could silently retain the old state after a
replay failure, and a four-field Decider cannot represent an
`InFlight` multi-event chain honestly. Use `stepEither` for forward
decisions and the structured Core replay functions above for hydration.

`ReplayFailure` records the zero-based event index, the `InFlight`
state immediately before failure, and one of these reasons:

- `ReplayNoInvertingEdge`: no outgoing edge could recover a valid
  command from the observed event;
- `ReplayAmbiguousInversions`: more than one edge inverted it;
- `ReplayQueueMismatch`: an observed tail event differed from the
  pending multi-event queue; or
- `ReplayLogTruncated`: strict replay ended with pending tail events.

The older `applyEventStreaming`, `applyEvents`, and `reconstitute`
functions remain `Maybe` compatibility wrappers. Prefer the `Either`
surface in new runtime code so a corrupt or incompatible log is never
reported as an undifferentiated `Nothing`.

### 5.3 The Acceptor façade

`Keiki.Acceptor` projects a transducer onto a minimal
`Acceptor a s` over either alphabet:

| Function | Alphabet | Step |
|---|---|---|
| `inputAcceptor t` | command (`ci`) | `delta` |
| `outputAcceptor t` | event (`co`) | `applyEventStreaming` over `(InFlight s co, RegFile rs)` |

Useful for "is this event log accepted by the aggregate?" and
"can this command sequence reach a terminal vertex?" questions.

```haskell
accepts (outputAcceptor userReg) [event1, event2, …]   -- :: Bool
runAcceptor (inputAcceptor userReg) [cmd1, cmd2]       -- :: Maybe (Vertex, RegFile)
```

---

## 6. Composition

`Keiki.Composition` exports three combinators — `compose`,
`alternative`, and `feedback1` — for combining transducers
without leaving keiki's pure core. Pick by shape:

| Combinator | Shape | When to reach for it |
|---|---|---|
| `compose t1 t2` | sequential, `t1`'s output drives `t2`'s input | Pipelines: an alerter emits `EmailCmd`s that the email-delivery aggregate consumes; a fraud detector emits commands the accounts aggregate consumes |
| `alternative t1 t2` | disjoint dispatch over `Either ci1 ci2` to two independent arms | Sibling aggregates in one service: `Orders` + `Customers` bounded contexts behind one queue; multi-tenant control plane managing `Workspace` + `ApiKey` aggregates |
| `feedback1 t f` | experimental two-copy cascade — outer `t` emits, policy `f` reacts, an independent `t` copy consumes the reaction | Structural simulation only; not shared-state auto-confirmation, validation, or compensation |

All three preserve `solveOutput`, `checkHiddenInputs`, and
symbolic single-valuedness. Common preconditions:

- `Disjoint (Names rs1) (Names rs2)` — register files must not
  share slot names. Compile-time `TypeError` if violated.
- `t1` outputs use `OPack` (the only output constructor today,
  so this is automatic).
- For `compose`: `t2`'s mid-side guards must be structural — no
  `TApp1`/`TApp2` escape hatches over the input — because the
  composition substitutes `t1`'s output term into `t2`'s
  mid-side reads.
- For `feedback1`: the inner aggregate `t` must be **stateless**
  (`rs1 = '[]`). The `Disjoint`-on-`Append` constraint reduces
  to "t's slots disjoint from themselves" otherwise. A
  shared-state variant is documented as a future extension. The current
  operation's two control-state copies are independent; use a single
  aggregate transition or process manager when the follow-up must observe the
  state changed by the external command.

`docs/guide/composition.md` covers each combinator in depth — the
shapes, preservation arguments, worked examples, common errors,
and a "when to use this in event sourcing" section per
combinator. The formal semantics live in
`docs/research/composition-combinators-design.md`.

---

## 7. Symbolic analysis

Importing `Keiki.Symbolic` opts into the SBV-backed `BoolAlg`
instance for guard analysis. The headline use case:

```haskell
import Keiki.Symbolic (withSymPred, isSingleValuedSym)

spec_singleValued :: Bool
spec_singleValued = isSingleValuedSym (withSymPred userReg)
-- True iff no two outgoing edges of any vertex can fire on the
-- same input. Decided by z3 at call time.
```

What this costs at runtime is summarised in
`docs/research/symbolic-analysis-and-runtime-implications.md`:

- A hard cabal dep on `sbv`.
- A z3 binary in `PATH` at the call site (test/CI machine).
- ~10ms per solver call warm.
- **Not** in the per-event hot path. `delta`/`omega`/`applyEvent`
  use concrete `evalPred`. Solver dispatch is for analysis only.

The other exports:

| Export | What it does |
|---|---|
| `predicateTranslationReport p` | Explains whether the complete translation is exact and, if not, lists stable structural issues in predicate order |
| `verifyPredicateDetailed p` | Returns solver status, translation strength, and checked path-local projection models without erasing failures or contract violations |
| `symIsBot p` | Is the predicate definitely unsatisfiable? Inconclusive solver results and failures conservatively return `False`; exact-projection proofs depend on the declaration laws below |
| `symSatExt p` | Is there a satisfying assignment, returning a concrete `(RegFile rs, ci)` witness that passes concrete evaluation. Relation-safe exact projections may reconstruct owner paths. Needs `ExtractRegFile rs` / `KnownInCtors ci`. |
| `withSymPred t` | Re-tag a transducer's edge guards from `HsPred` to `SymPred` |
| `isSingleValuedSym t` | All-pairs `isBot (g1 \`conj\` g2)` over each vertex's edges |
| `Sym a` typeclass | Curated equality set: `Bool`, `Int`, `Integer`, `Natural`, `Text`, `UTCTime`, `Word8`/`Word16`/`Word32`/`Word64`, `Int32`/`Int64`. `Natural` arithmetic uses total monus for subtraction. |

Solver variables are keyed by slot position and type, not by name. Two
registers with the same label are independent variables, and so are two
reads through hand-built input constructors (`unavailableInCtor`) with the
same diagnostic name: each such read gets its own variable, and a
`TranslationIssue` marks it as conservative. Reads through a trusted
constructor are keyed by its structural path, so repeated reads of one field
share one variable.

### 7.1 Exact field projections

`fieldWitness` remains the source-compatible one-way projection: repeated
reads share one symbolic variable, but the solver may choose a key outside the
getter's concrete image. Use `exactFieldWitness` only when the projection tag
can declare its complete image and reconstruct a canonical owner for every
admitted key:

```haskell
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Keiki.Symbolic

data StatusKey

instance FieldProjection StatusKey where
  type FieldName StatusKey = "status"
  type FieldOwner StatusKey = Bool
  type FieldResult StatusKey = Text
  fieldShapeId _ = "status.v1"
  projectFieldValue _ False = "closed"
  projectFieldValue _ True = "open"

instance ExactFieldProjection StatusKey where
  fieldProjectionDomain _ =
    finiteProjectionDomain ("closed" :| ["open"])
  reconstructFieldOwner _ "closed" = Just False
  reconstructFieldOwner _ "open" = Just True
  reconstructFieldOwner _ _ = Nothing

statusKey :: FieldWitness StatusKey
statusKey = exactFieldWitness @StatusKey
```

`ProjectionDomain` also supports validated full-string `TextPattern` values
and genuinely isomorphic whole carriers. Text smart constructors reject code
points above U+2FFFF, malformed ranges, and repetition bounds the SBV backend
cannot represent. `Int`, `Text`, and `UTCTime` are deliberately not classified
as whole-carrier exact; finite domains over representable literals are still
available.

Two laws are mandatory. Every real owner must project inside the declared
domain, and every admitted key must reconstruct an owner that projects back to
the same key. Put `checkFieldProjectionOwner` over generated owners and
`checkFieldProjectionKey` over finite members or schema-derived text samples in
the consumer's conformance suite. Keiki checks every satisfying projection
model dynamically, but an under-declared domain can create false UNSAT without
producing a model, so `symIsBot`, exact UNSAT verification, determinism
blessings, and dead-edge proofs are conditional on these declaration laws.

Exactness is also predicate-wide. Repeating one tag at one structural base is
exact. Two projection tags over the same owner, a direct owner read plus a
projection, projection arithmetic/ordering, or an input projection not
logically dominated by its constructor guard remains a documented
`ConservativeOverApproximation`. `ProjectionModel` values are checked
path-local owners; only `symSatExt`'s final concrete recheck turns them into a
complete witness.

### 7.2 Declared `Natural` wrappers

A domain count, level or gap is usually a newtype over `Natural`. Its derived
`Num` subtraction throws `Underflow` below zero, and the solver cannot see
through a type it does not know. Declare the wrapper once, in the module that
defines it, and keiki computes with its `Natural` value exactly, both when it
runs and when it proves.

```haskell
module Domain.Level (Level, levelWitness, Gap, gapWitness) where

import Keiki.Core (NaturalWitness, naturalWitness)
import Numeric.Natural (Natural)

newtype Level = Level Natural
newtype Gap = Gap Natural

levelWitness :: NaturalWitness Level
levelWitness = naturalWitness

gapWitness :: NaturalWitness Gap
gapWitness = naturalWitness
```

`naturalWitness` compiles only where GHC can see that the type is represented
as `Natural`, which means where its constructor is in scope. Keep the
constructor private and export the witness, so no other module can declare the
type again. A newtype over another type, a witness coerced to another wrapper,
and a second declaration outside the owner all fail to compile. A type with a
smart constructor that rejects some values, such as a percentage bounded at
100, must not be declared. Check an owner's own laws in its tests with
`checkNaturalWitnessValue` and `checkNaturalWitnessNatural`; the second takes
the owner's validity predicate and returns `NaturalWitnessRejectedNatural`
for a value the type cannot hold.

Write the arithmetic with the witness:

| Function | Meaning |
|---|---|
| `readNatural w t` | The `Natural` value of a wrapper term |
| `buildNatural w t` | A wrapper built from a `Natural` term |
| `addNatural w a b` | `buildNatural w (tadd (readNatural w a) (readNatural w b))` |
| `subNatural w a b` | The same with `tsub`, floored at zero |

A result of a different type is built explicitly. The gap between a target
and an accepted level is a `Gap`, not a `Level`:

```haskell
gapTerm =
  buildNatural gapWitness
    (tsub (readNatural levelWitness target) (readNatural levelWitness accepted))
```

`Natural` subtraction is the total, floored subtraction: `2 - 3` is `0`,
when the machine runs, during replay, and in the solver. The solver
translates these terms exactly, so `verifyPredicate` proves properties such as
"the gap is zero whenever the target does not exceed the accepted level", and
`symSatExt` rebuilds wrapper registers and commands for a counterexample. The
pretty-printer reads a wrapper transparently and names a construction:
`Gap((Assess.target - accepted))`.

Some things stay as they were, on purpose:

- A wrapper's own `Num`, as in `tsub (TReg level) (lit (Level 1))`, keeps
  that instance's meaning. A derived instance still throws `Underflow`, and a
  hand-written instance keeps its own rules. The solver reports such a term
  as `UnsupportedNaturalObservation` and the proof as `UnverifiedOpaque`.
- An undeclared type, a type with only a `Num` instance, and an opaque
  conversion such as `TApp1 toNatural` remain conservative.
- A field projection inside a register write or output is still rejected by
  validation, even when it is wrapped in `buildNatural`.

Replay checks a little more than before. An output field computed through
`readNatural`, such as a register value converted for an event, is derived, so
replay recomputes and compares it. A bare `TReg` of a plain `Natural`
register is accepted as observed. Moving a machine from plain `Natural`
registers to wrappers therefore keeps every consistent history replayable,
but a history with a tampered register value that the plain machine accepted
is now rejected at that event.

Snapshots are kept apart by their register shape, so a snapshot saved with
plain `Natural` registers never loads into wrapper registers. Give each
wrapper a `CanonicalTypeName`, such as `"Level-v1"`. On a shape mismatch,
discard the snapshot and replay the log. A change in arithmetic meaning with
an unchanged shape, such as replacing a custom `Num` with a declared wrapper,
is invisible to the hash: bump the canonical name.

`Term` has two new constructors, `TNaturalRead` and `TNaturalBuild`. Code
outside keiki that matches every `Term` constructor needs a case for each;
walk into the inner term the same way as for `TApp1`.

---

## 8. Common errors

A non-exhaustive list of the errors a real authoring session hits.

### Compile-time

**Duplicate slot write.**

```
• Slot "email" written twice in the same edge body
```

The `Disjoint '[name] w` constraint on `(.=)` fires. Fix: drop
one of the writes, or chain via `requireEq` if you're asserting
equality rather than writing.

**Slot type mismatch.**

```
• Couldn't match type ‘UTCTime’ with ‘Text’
  arising from a use of ‘.=’
```

The slot's declared type and the term's type disagree. Check the
register-file slot list against the right-hand-side term.

**Missing TH-derived helper.**

```
• Variable not in scope: inCtorStart
```

Usually means `deriveAggregateCtors` was not spliced for that
constructor, or the spec list's first column didn't match the
constructor's name exactly. The splice's spec is
`(ConstructorName, ShortName)` — the suffix
`inCtor<ShortName>` / `inp<ShortName>` / `is<ShortName>` is
emitted.

**`#fieldName` ambiguity inside edge bodies.**

If you see `Ambiguous use of overloaded label 'foo'`, prefer
`slot @"foo"` for register writes and `d.foo` for input
projection. The `#foo` form works for register reads against an
inferable `IndexN` but GHC sometimes can't commit when the
context is a polymorphic builder.

### Build-time (when `buildTransducer` evaluates)

**Missing `goto`.**

```
Keiki.Builder: edge #2 from RequiresConfirmation: goto missing.
Each onCmd/onEpsilon body must end with exactly one goto V.
```

Add a `B.goto V` to the body.

**Multiple `goto`s.**

```
Keiki.Builder: edge #1 from Confirmed: goto called more than once.
```

Each edge body must commit to one target.

**`emit` inside `onEpsilon` without `emitWith`.**

This is a compile-time schema error. Use `emitWith ic wc rec` or move
the `emit` inside an `onCmd`.

**Missing output intent.**

Call `B.noEmit` on a deliberately silent edge. A bare `goto` now
produces a located `DefectMissingOutputIntent`; silence is not inferred.

### Build-time validation (`validateTransducer`)

`Keiki.Core.validateTransducer` is the umbrella check to put in every
aggregate's test suite. One call runs replay-safety, determinism, and
reachability analyses over the `HsPred` carrier — purely, with no z3
process — and returns a flat list of
structured warnings; an empty list means well-formed:

```haskell
import Keiki.Core (validateTransducer, defaultValidationOptions)

validateTransducer defaultValidationOptions myTransducer == []   -- the canonical assertion
```

Each element is a `TransducerValidationWarning s` you can pattern-match on
(it is data, not a string), and every kind locates the offending edge by the
typed `EdgeRef s` — the same locator `stepEither` uses (§5):

| Warning | Means | Fix |
|---|---|---|
| `HiddenInput` | an edge reads a command field its output doesn't emit, so the command can't be recovered on replay | add the field to the emitted event, or stop reading it (see below) |
| `HeadUnrecoverable` | a later event carries command data absent from the first event | move every required command field into the first emitted event |
| `InversionAmbiguity` | two edges have the same head wire constructor and replay may select both | use distinct head event constructors or restructure the edges |
| `UnguardedInputRead` | an input-field read is not preceded by its constructor guard | guard with the matching `PInCtor`; builder `onCmd` does this automatically |
| `StateChangingEpsilon` | an output-free edge changes vertex or registers, so persisted replay loses the change | emit a domain event; disable only for a deliberately non-persisted machine |
| `NondeterministicPair` | two outgoing guards of one vertex can both hold | make the guards mutually exclusive (runtime witness: `stepEither`'s `AmbiguousEdges`) |
| `PossiblyDeadEdge` | an edge can never fire (unreachable vertex, or statically-unsatisfiable guard) | remove it or fix the reachability/guard |

Construct `ValidationOptions` by record-updating
`defaultValidationOptions`, so future replay checks stay enabled. The
defaults enable hidden-input, head-recoverability, inversion-ambiguity,
guarded-read, state-changing-epsilon, determinism, and reachability
checks; only `warnOpaqueGuards` is off.

The default path is **pure and conservative** — its determinism check flags
only structurally-provable overlaps (never a false positive, but it can miss
one it cannot prove syntactically). For exact, solver-backed answers call
`Keiki.Symbolic.checkTransitionDeterminismSym` / `checkDeadEdgesSym`
directly (these need `z3` on `PATH`); reserve them for a slower test group
and keep `validateTransducer` as the always-on fast assertion.

Replay inversion also has an explicit solver-backed refinement:
`Keiki.Symbolic.checkInversionAmbiguitySymDetailed` reports the structural
wire evidence, translation omissions, and solver result for each conservative
`InversionAmbiguity` pair. The compatibility projection
`checkInversionAmbiguitySym` removes a warning only after a definite
unsatisfiability proof. Missing schemas, opaque functions, unsupported
carriers, timeouts, and solver failures all retain the warning. Neither
function is called by `validateTransducer`; use it in an opt-in z3 test group.
See [Replay Verification and Trusted Events](../foundations/07-replay-verification-and-trusted-events.md)
before interpreting an output expression as an event-integrity rule.

### Hidden-input warnings

The hidden-input check above is also available on its own as
`Keiki.Core.checkHiddenInputs`, which walks a transducer and flags edges
where the update or guard reads an input field that doesn't appear in the
output term. Such edges can't be replayed from the event alone —
`applyEvent` will return `Nothing` even on well-formed events.
`validateTransducer` runs exactly this check and lifts each result into a
structured `HiddenInput` warning; prefer the umbrella in tests and use
`checkHiddenInputs` directly only when you want this slice alone.

Treat it as a schema fix-up signal. The User Registration aggregate's
`AccountConfirmedData` schema in `docs/foundations/04` walks
through one such fix.

### Opaque guards and collections

keiki's structural predicate language (`PEq`/`PCmp`/`PInCtor` over
`TReg`/`TInpCtorField`/`TLit`, plus `TArith` for carriers in the
symbolic numeric registry) is what the symbolic analyses read. When
you need a condition it has no node for —
most often a **collection-content** test like "is this id in the
list?", "are all items resolved?", or "is the set non-empty?" —
you reach for an opaque closure (`TApp1`/`TApp2`, e.g.
`TApp1 (k `elem`) (reg @"items")`). That compiles and *evaluates*
correctly, but `Keiki.Symbolic.translateTermSym` turns the closure
into an unconstrained free SBV variable, so the single-valuedness
(`isSingleValuedSym`) and dead-edge analyses **cannot see through
the guard** and silently under-verify the edge. You get a green
build that didn't actually check what you think it did.

Three things to know:

1. **Storing a whole collection is fine — it's not opaque.** The
   common pattern of carrying a precomputed list on the command and
   assigning it wholesale, `B.slot @"items" =: d.items`, is a
   *structural* input read: `solveOutput` inverts it and
   `checkHiddenInputs` sees the whole list on the wire. No
   degradation. (If the collection's invariants — append/remove/
   membership — are enforced in the application layer before the
   command is issued, and your only in-aggregate guard is something
   structural like `reg @"items" .== lit []`, you are fully
   verified.)

2. **Audit your opaque guards.** The opaque degradation is in
   *guards*, and it is opt-in to surface:

   ```haskell
   validateTransducer defaultValidationOptions { warnOpaqueGuards = True } myTransducer
   -- ⇒ [ OpaqueGuard { tvwEdge = EdgeRef { edgeSource = …, edgeIndex = … }, tvwDetail = … }, … ]
   ```

   Each `OpaqueGuard` names an edge whose single-valuedness the solver
   could not verify. It covers opaque `TApp` closures and `TArith` over
   carriers outside the symbolic numeric registry, such as a wrapper's own
   `Num`. `Natural` arithmetic, including floored subtraction, is exact;
   use a declared wrapper (section 7.2) for a newtype over `Natural`.
   The check is **off** under
   `defaultValidationOptions` (so it never changes an existing
   `== []` assertion); turn it on when you want to know which guards
   the solver actually saw.

3. **The honest options when you truly need a collection
   invariant.** (a) Keep the invariant in the application layer
   against the read model (option 1 above). (b) Split a
   lifecycle-bearing sub-entity into its own *scalar* aggregate (the
   "sub-entity-as-aggregate" path) and get full keiki guarantees per
   sub-aggregate. (c) First-class collection registers — structural
   `UInsert`/`PMember`/`TLookupField` so collection guards become
   verifiable — were prototyped and **deferred**; see
   `docs/plans/60-first-class-collection-registers-design-gated.md`
   (NO-GO at the ratification gate) and
   `docs/research/collection-registers-design.md`. They can be
   revived if a real keyed-collection consumer appears.

---

## 9. Authoring loop — what to keep on screen

When writing a new aggregate, the high-traffic references:

1. **An existing aggregate** as a template.
   `jitsurei/src/Jitsurei/EmailDelivery.hs` is the smallest;
   `jitsurei/src/Jitsurei/UserRegistration.hs` is the canonical
   five-vertex / four-command example.
2. **`Keiki.Builder`'s haddock.** The module header has the
   worked example inline and lists every export with a one-line
   summary.
3. **`Keiki.Core`'s exported helpers** for terms / predicates.
   `proj`, `lit`, `inpCtor` build terms; the dot-prefixed operators
   (`.>=`/`.<=`/`.==`/`./=`/`.&&`/`.||`/`pnot`, and arithmetic
   `.+`/`.-`/`.*`) build guards — these are what you reach for inside
   `requireGuard` blocks. See §3.4.
4. **The glossary below** when you hit a term you don't recognise.

---

## 10. Glossary

Every keiki-, automata-, or event-sourcing-specific term used in
this guide and in the haddocks.

### 10.1 Event sourcing and DDD vocabulary

| Term | Definition |
|---|---|
| **Aggregate** | A consistency boundary in DDD; in keiki, one transducer. State changes happen one command at a time and are recorded as an event log. |
| **Command** | An external input requesting a state change. Type: `ci`. May be rejected (no satisfying edge fires). |
| **Event** | A record of a state change that *did* happen. Type: `co`. Append-only; replayable. |
| **Decider** | A four-field record (`decide`/`evolve`/`initialState`/`isTerminal`) introduced by Jérémie Chassaing. Useful comparison vocabulary, but not a keiki release API: the lossy façade was removed. |
| **Decide** | Function `c -> s -> [e]` mapping a command and current state to emitted events. In keiki, use `stepEither` (or `step`) so state and output are computed together. |
| **Evolve / apply** | Function replaying an event onto state. In keiki, the strict release surface is `applyEventStreamingEither`/`replayEvents`; `applyEvent` is the letter-only compatibility primitive. |
| **Replay / reconstitute** | Folding `evolve`/`applyEvent` over an event log to recover the current state. |
| **Projection** | A read-side view derived from the event log. Not the same as the per-vertex B-view (which projects the live slots out of the register file). |
| **Saga / process manager** | A long-running coordinator of multiple aggregates. Modelled in keiki as a transducer whose input is an event alphabet and whose output is a command alphabet — an orchestrator. |
| **ε-edge / epsilon edge / silent transition** | A transition whose `output` list is empty. If it changes state, it is invalid for a persisted event stream because replay has no event from which to recover the change. |

### 10.2 Automata theory

| Term | Definition |
|---|---|
| **Finite-State Transducer (FST)** | An automaton with input *and* output alphabets. Each transition has a label `(input, output)` instead of just `input`. |
| **Mealy machine** | An FST where every transition has exactly one output symbol. Equivalent to a deterministic FST with no ε-output. |
| **Symbolic Finite Transducer (SFT)** | An FST whose transitions are labelled by *predicates* over the input domain (not enumerated symbols). The domain may be infinite. Decidability hinges on the predicate algebra having decidable satisfiability. |
| **Streaming String Transducer (SST)** | A deterministic transducer with a finite set of typed registers updated under a copyless discipline. Captures the MSO-definable string transformations. The structural inspiration for keiki's register file. |
| **Register automaton** | Finite control + a finite tuple of registers holding values from an infinite domain, with equality-only operations. |
| **Symbolic-register transducer** | keiki's hybrid: SFT predicates on guards + SST-style register file. The shape of `SymTransducer`. |
| **Vertex** | A control state. Members of the `s` type parameter. Finite (`Bounded`/`Enum`). |
| **Edge / transition** | One outgoing arrow from a vertex. Carries a guard, an update, an output, and a target vertex. |
| **δ (delta)** | The transition function: `state × input → state`. In keiki, `delta :: s -> RegFile rs -> ci -> Maybe (s, RegFile rs)`. |
| **ω (omega)** | The output function: `state × input → output`. In keiki, `omega :: s -> RegFile rs -> ci -> [co]`. |
| **Acceptor** | A specialisation of an FST that ignores output and answers "does this input belong to the language?". |
| **Final / accepting state** | A state in which the run is allowed to terminate. `isFinal` in keiki. |
| **Single-valued** | At every reachable state, at most one outgoing edge fires for any given input. Single-valued SFTs have decidable equivalence (Veanes 2012); keiki targets this regime. |
| **Copyless update** | Restriction that no register's value is duplicated to two registers in a single transition. Keeps SST equivalence decidable. |
| **Single-use register** | Restriction (Bojańczyk) that a register is consumed when read. Recovers decidable equivalence for register automata. Not enforced in keiki at present but a useful sanity rail. |

### 10.3 keiki types and machinery

| Term | Definition |
|---|---|
| **`SymTransducer phi rs s ci co`** | The library's central type. `phi` is the predicate carrier (`HsPred` for v1, `SymPred` for v2); `rs` is the slot list; `s` the vertex; `ci`/`co` the command/event types. |
| **`Guarded rs s ci co`** | Synonym (EP-45) for `SymTransducer (HsPred rs ci) rs s ci co` — the common `HsPred`-carried transducer, without repeating `rs`/`ci`. |
| **`SymGuarded rs s ci co`** | Synonym (EP-45, in `Keiki.Symbolic`) for `SymTransducer (SymPred rs ci) rs s ci co` — the SBV-backed-carrier analogue of `Guarded`. |
| **Slot** | A `(Symbol, Type)` pair: a register's name and its value type. |
| **`RegFile rs`** | A typed heterogeneous tuple indexed by a slot list. The data the transducer remembers between transitions. |
| **`Index rs r`** | A position into a register file pointing at a slot of type `r`. `ZIdx` is the head; `SIdx` the recursive constructor. |
| **`IndexN s rs r`** | A slot-name-tagged index. The `s :: Symbol` parameter pins the slot's name in the type, which is what makes the static disjoint-targets check on `(.=)` possible. |
| **`Term rs ci ifs r`** | A small AST for expressions over registers and the input schema `ifs`. Constructors: `TLit`, `TReg`, `TInpCtorField`, `TFieldProj`, `TApp1`, `TApp2`, `TArith`. Smart constructors include `lit`, `proj`, `regProj`, `inpProj`, `inpCtor`, and `tadd`/`tsub`/`tmul` (operators `.+`/`.-`/`.*`). |
| **`Pred rs ci`** | Synonym for `HsPred rs ci` (EP-45). The short, readable name for a guard's type. |
| **`HsPred rs ci`** | The v1 predicate carrier. Constructors: `PTop`, `PBot`, `PAnd`, `POr`, `PNot`, `PEq`, `PInCtor`, `PCmp`. The preferred authoring surface is the EP-45 operators (`.>=`/`.<=`/`.==`/`./=`/`.&&`/`.||`/`pnot`, see §3.4) — thin aliases for these constructors; `matchInCtor` builds a `PInCtor`. |
| **`SymPred rs ci`** | The v2 predicate carrier (a newtype over `HsPred`). Same constructors; the difference is the SBV-backed instances — `BoolAlg`'s `isBot` and the `Sat` class's `sat` dispatch to z3. Exact translations give precise results; conservative translations retain only their documented one-sided guarantees. |
| **`BoolAlg phi a`** | The effective Boolean algebra typeclass: `top`/`bot`/`conj`/`disj`/`neg`/`models`/`isBot`. The interface every predicate carrier implements. |
| **`Sat phi a`** | A subclass of `BoolAlg` adding `sat :: phi -> Maybe a` (witness extraction). Split out of `BoolAlg` by EP-44 so witness-free analyses (`isSingleValuedSym`) carry no extraction evidence. On `SymPred` the instance is constrained `(ExtractRegFile rs, KnownInCtors ci)` and defines `sat = symSatExt`. |
| **`Update rs w ci`** | The register-update language. `UKeep`, `USet`, `UCombine`. The phantom `w :: [Symbol]` index records the slots written so far for the static distinct-targets check. |
| **`combine`** | Concatenate two `Update`s under a `Disjoint` constraint. The constraint enforces no register is written by both halves. |
| **`InCtor ci ifs`** | Reified evidence that `ci`'s value can be matched against a specific constructor and its payload reassembled as a `RegFile ifs`. Carries the constructor's name (`icName`), a matcher (`icMatch`), and a builder (`icBuild`). Produced by `deriveAggregateCtors`. |
| **`WireCtor co fs`** | Reified evidence for an event constructor — the dual of `InCtor` for the output side. Carries a builder over a nested-pair tuple and a `WireSchema`: trusted Generic/TH producers record the constructor path and ordered field types, while manual or meaning-changing paths state that structural evidence is unavailable. Produced by `deriveWireCtors`. |
| **`OutFields rs ci ifs fs`** | A heterogeneous list of `Term`s, one per event-payload field, indexed by the same input schema as its enclosing `InCtor`. Built with `(*:)` / `oNil` or via the TH-emitted `<Ctor>TermFields` record. |
| **`OutTerm rs ci co`** | A packaged output: `OPack ic wc fs`. Holds the input-side `InCtor` (so replay can recover the input), the wire-side `WireCtor`, and the field-term list. |
| **`pack`** | Smart constructor for `OPack`. The argument shape `pack ic wc fs` is what `B.emit` produces under the hood. |
| **`Edge phi rs ci co s`** | One outgoing transition. Fields: `guard`, `update`, `output`, `target`. |
| **`step`** | Forward atomic operation: `(s, RegFile, ci) -> Maybe (s, RegFile, [co])`. `delta` and `omega` paired. Prefer `stepEither` when a rejection reason matters. |
| **`applyEvent`** | Letter-only inverse compatibility step: `(s, RegFile, co) -> Maybe (s, RegFile)`. For general replay use the `InFlight`-aware structured functions. |
| **`reconstituteEither`** | Strict full-log replay from the initial state, returning a located `ReplayFailure` instead of collapsing failure to `Nothing`. `reconstitute` is its compatibility wrapper. |
| **`solveOutput`** | The *runtime* inverter on the replay path (called by `applyEvent`/`applyEventStreaming`/`reconstitute`): recovers the command from an edge's invertible output fields and *recomputes-and-verifies* derived (`TApp`/`TArith`/`TFieldProj`) fields forward (needs `Eq co`). Invertible `TLit`/`TOpaqueLit`/`TReg` positions retain their observed values and are not event-integrity assertions. See `docs/guide/output-invertibility.md` and `docs/foundations/07-replay-verification-and-trusted-events.md`. |
| **`checkHiddenInputs`** | Build-time analysis that flags edges whose update or guard reads an input field not present in the output term. Such edges can't be replayed from the event alone — it is the build-time net for the output-invertibility contract (`docs/guide/output-invertibility.md`). |
| **`checkInversionAmbiguitySymDetailed`** | Opt-in z3-backed refinement of conservative inversion warnings. It models two independently reconstructed commands against shared registers and structurally aligned observed fields; only a definite UNSAT result proves the pair disjoint. Missing evidence or unsupported terms widen the formula and retain the warning. |
| **`isSingleValuedSym`** | Symbolic single-valuedness check. For each vertex, asks `isBot` of every pairwise conjunction of outgoing-edge guards. Lives in `Keiki.Symbolic`. |
| **`withSymPred`** | Adapter that re-tags every edge guard from `HsPred` to `SymPred`. Lets the SBV-backed `BoolAlg` instance fire without rewriting the aggregate. |
| **B-presentation / B-view** | A per-vertex projection that exposes only the slots live in that vertex. Generated by `deriveView`. Opt-in; the transducer doesn't depend on it. |
| **C foundation** | The symbolic-register transducer as the formalism. The current direction (synthesis doc): "C is the formalism, B is an optional presentation layer." |
| **`SomeSymTransducer ci co`** | Existential wrapper around `SymTransducer (HsPred rs ci) rs s ci co` that hides `rs` and `s`. Lives in `Keiki.Profunctor`. The form ecosystem typeclasses (`Profunctor`, eventually `Category` / `Strong` / `Choice` / `Arrow`) expect. |
| **`someSymTransducer`** | Smart constructor for `SomeSymTransducer`; equivalent to applying the data constructor. |
| **`lmapCi` / `lmapMaybeCi`** | Pre-compose a transducer with a (partial) contramap on the input alphabet. Walks every embedded `InCtor` and rewrites its `icMatch`. Forward-only: rewritten edges' `solveOutput` is lossy by documented contract. See `docs/guide/profunctor.md`. |
| **`rmapCo`** | Post-compose a transducer with a covariant map on the output alphabet. Walks every embedded `WireCtor` and rewrites its `wcBuild`. Forward-only: rewritten edges' `wcMatch` becomes `const Nothing`. |
| **`dimapTransducer`** | One-shot bidirectional rewrite. Equivalent to `rmapCo g . lmapCi f`; identical variance caveat. |

### 10.4 Builder-specific terms

| Term | Definition |
|---|---|
| **`VertexBuilder`** | Plain-`Monad` builder that accumulates `(vertex, [edge])` entries. One `from` call per vertex. |
| **`EdgeListBuilder`** | Plain-`Monad` builder for one source vertex's outgoing edges. One `onCmd`/`onEpsilon` call per edge. |
| **`EdgeBuilder`** | Indexed-monad builder for one edge body. Two phantom `[Symbol]` parameters track the slots written so far. |
| **`PartialEdge`** | The growing edge state inside an `EdgeBuilder` body. Internal — exposed only as the type `EdgeBuilder` wraps. |
| **`PayloadProj`** | Opaque handle threaded into an `onCmd` body. Its `HasField` instance translates `d.fieldName` into a `TInpCtorField` term. |
| **`ToOutFields`** | Typeclass that lets `B.emit` accept either a `<Ctor>TermFields` record or a bare `OutFields` value via the same call shape. |
| **`<Ctor>TermFields rs ci ifs`** | TH-emitted record companion to a `WireCtor`. Field names mirror the event payload's; field types are `Term rs ci ifs`. The right-hand argument of `B.emit`. |
| **`buildTransducer`** | Top-level entry. Runs the `VertexBuilder` to produce a `SymTransducer`. |
| **`from V do …`** | Group edges out of vertex `V`. |
| **`onCmd ic body`** | Add an edge guarded by `matchInCtor ic`; `body` runs in `EdgeBuilder` with a `PayloadProj` argument. |
| **`onEpsilon body`** | Add an ε-edge (no `InCtor` match in the guard); `body` runs in `EdgeBuilder` with no payload handle. |
| **`slot @"name"`** | Resolve a `IndexN "name" rs r` for use with `(.=)`. The `TypeApplication` pins the slot name unambiguously. |
| **`(.=)`** | Slot write. `slot @"x" .= term` adds a register-write step to the edge body. Static distinct-targets check via `Disjoint`. |
| **`(=:)`** | Exact synonym for `(.=)` (same fixity and result) to avoid the `Control.Lens.(.=)` clash without `hiding ((.=))`. A colon-prefixed `:=` is impossible — Haskell reserves colon-prefixed operators for data constructors. |
| **`reg @"name"`** | Read a register slot as a `Term`, the read-side mirror of `slot @"name"`. The `TypeApplication` pins the name so no `:: Index Regs Ty` annotation is needed; unaffected by a `generic-lens` `IsLabel` that shadows bare `#name`. |
| **`emit wc rec`** | Set the edge's output. `wc` is a `WireCtor`; `rec` is the field-keyed record (or a bare `OutFields`). The input-side `InCtor` is recovered from the enclosing `onCmd`. |
| **`emitWith ic wc rec`** | Same as `emit` but with an explicit `InCtor`. Required inside `onEpsilon`. |
| **`noEmit`** | Declare the edge intentionally ε-output. Required when the body has no `emit`; idempotent. |
| **`requireEq a b`** | Conjoin `a .== b` to the edge guard. |
| **`requireGuard p`** | Conjoin an arbitrary `HsPred` to the edge guard. |
| **`goto V`** | Set the edge's target vertex. Required exactly once per body; eager builder validation reports missing/duplicated calls as located `BuilderError`s. |

### 10.5 GHC features used

| Feature | Where it shows up |
|---|---|
| **`DataKinds`** | The promoted slot list `'[ '("email", Text), … ]` — `'(,)` is the promoted tuple constructor. |
| **`GADTs`** | `Term`, `Update`, `RegFile`, `OutFields`, the B-view singletons. |
| **`KnownSymbol`** | `slot @"name"` requires the symbol to be statically known. |
| **`OverloadedLabels`** | `#email` resolves to an `IsLabel` instance — for keiki this is `IndexN "email" rs r`. |
| **`OverloadedRecordDot`** | `d.email` resolves to `getField @"email" d`. `PayloadProj`'s `HasField` instance turns this into a `TInpCtorField` term. |
| **`QualifiedDo`** | `B.do { … }` desugars to `B.>>= ` and `B.>>` instead of `Prelude.>>=` / `Prelude.>>`. Lets the indexed `EdgeBuilder` reuse `do`-notation. |
| **`BlockArguments`** | `B.from V do …` instead of `B.from V (do …)`. |
| **`TypeApplications`** | `slot @"name"` pins the symbol parameter of `IndexN`. |
| **`TemplateHaskell`** | The three `derive*` splices. |
| **Indexed monad** | The `EdgeBuilder` is not a `Monad` because the `(>>=)` of a step changes the type-level slot-set. The module exports its own `>>=`/`>>`/`pure`/`return` to make `QualifiedDo` work. |
| **Phantom type** | A type parameter that doesn't appear in any constructor's runtime fields. The slot-set `[Symbol]` index on `EdgeBuilder` is a phantom. |

### 10.6 Symbolic-side terms

| Term | Definition |
|---|---|
| **SBV** | "SMT-Based Verification" — Levent Erkok's Haskell library that compiles symbolic-value Haskell to SMT-LIB and dispatches to a back-end solver. |
| **SMT solver** | A decision procedure for satisfiability modulo theories (linear arithmetic, strings, equality, etc.). z3 is the default. |
| **z3** | Microsoft Research's SMT solver. Required at runtime for `Keiki.Symbolic`'s analyses. Install with `brew install z3` or `apt install z3`. |
| **`Sym a`** | Typeclass for types that have an SBV representation. Curated equality set: `Bool`, `Int`, `Integer`, `Natural`, `Text`, `UTCTime`, `Word8`/`Word16`/`Word32`/`Word64`, and `Int32`/`Int64`. `Natural` equality, ordering, addition, multiplication, and total-monus subtraction are structural. |
| **`SymRep a`** | The SBV-side representation of `a`. Fixed-width integers use exact bit vectors; platform `Int` and non-negative `Natural` use unbounded `Integer`, with every allocated `Natural` variable constrained to be at least zero. `UTCTime` uses picoseconds through POSIX conversion, which is not injective for leap-second day times. |
| **`sat` / `Sat phi a`** | Witness extraction: `sat :: phi -> Maybe a`, the sole method of the `Sat` subclass of `BoolAlg`. On `SymPred` it returns the real `symSatExt` witness (since EP-44); the old crashing placeholder is gone. |
| **`symIsBot`** | Symbolic emptiness check. `True` only for a definite solver `Unsatisfiable`; `Unknown`, `ProofError`, and other inconclusive results conservatively return `False`. |
| **`symSatExt`** | Symbolic sat with concrete witness reconstruction and a final concrete predicate check. Requires `ExtractRegFile rs` and `KnownInCtors ci` evidence. Backs `sat` on `SymPred`. |
| **`ProjectionDomain` / `TextPattern`** | Closed exact-image declarations interpreted by both the concrete law helpers and the SBV translator. Text patterns match the complete value. |
| **`ProjectionModel`** | One typed, path-local solver key and checked reconstructed owner. It is not a complete register/input witness. |
| **`ExtractRegFile rs`** | Typeclass that materialises a `RegFile rs` from a reader. Built-in instances also retain structural position for exact projection-owner overrides. |
| **`KnownInCtors ci`** | Typeclass enumerating a `ci`'s `InCtor` values for the witness extractor. Hand-written per aggregate (one entry per command constructor). |
| **`unsafePerformIO` + `NOINLINE`** | The wrapping that makes compatibility `symIsBot`/`symSatExt` pure. Solver exceptions are caught; each query is deterministic for the same predicate and side-effect-free outside the solver process. |

### 10.7 Naming origins

A lot of keiki vocabulary is borrowed from formal-language theory,
event-sourcing literature, or earlier design exploration; the
names carry information once you know where they came from.

#### Borrowed from automata theory

| Name | Where it comes from |
|---|---|
| **slot** | Streaming String Transducers (Alur & Černý, POPL 2011) call the named positions of the register file *slots*. Borrowed because "field" was already taken (record fields on payloads). A slot is a fixed, named position into which a value is written — like a pigeonhole. |
| **register / `RegFile`** | Register Automata (Kaminski & Francez 1994) and SST. By analogy to a CPU register: a small, typed, named cell the automaton can read and write between transitions. |
| **vertex** | Graph theory. Used instead of "state" because keiki's *full* state is the pair `(vertex, RegFile)`; calling the control component "the state" would conflict with that. The control graph is literally a directed graph and "vertex" is the graph-theoretic name for its nodes. |
| **edge** | Same — graph-theoretic name for a directed arrow between vertices. Each edge bundles a guard, an update, an output, and a target. |
| **transducer** | Latin *transducere*, "to lead across". An automaton that *translates* one alphabet to another (input → output) instead of merely accepting or rejecting. The contrast term is *acceptor*, which has no output. |
| **acceptor** | Formal-language theory. The simplest automaton: ingests a sequence, says yes or no based on whether it ends in a final state. keiki's `Acceptor` is the projection that drops the output side of a transducer. |
| **decider** | Jérémie Chassaing's *Functional Event Sourcing Decider*. keiki uses the term for comparison, but removed its lossy Decider façade before release; `stepEither` plus structured replay are the supported split. |
| **δ (delta)** | Standard automata-theory notation for the transition function. Reused unchanged in keiki's `delta`. |
| **ω (omega)** | Mealy-machine convention for the output function. Reused in keiki's `omega`. The original Mealy paper used different letters; ω became standard later. |
| **ε-edge / epsilon edge / silent transition** | ε is the empty word in formal-language theory. An edge whose output is "no symbol" is conventionally labelled ε. In keiki, an ε-edge has `output = []`. |
| **single-valued** | SFT literature (Veanes 2012). The transducer's relation is *valued* at most once per input — single-valued — instead of multi-valued. The single-valued case is where SFT equivalence is decidable. |
| **single-use** | Bojańczyk's restriction on register automata (arXiv 1907.10504): each register is *used* (read) at most once per transition, after which it's consumed. Recovers decidable equivalence in the deterministic case. |
| **copyless** | SST restriction (Alur & Černý). No register's content is *copied* to two registers in the same transition — what the rule forbids. The name describes the prohibition. |
| **finite-valued** | Generalisation of single-valued: at most *k* outputs per input for some finite *k*. Equivalence is still decidable (Muscholl & Puppis, ICALP 2019). |
| **EFSM** | Extended Finite-State Machine — finite control extended with an opaque data context. The "extended" part is the data side. keiki's earlier exploration used this shape and rejected it in favour of the symbolic-register transducer. |
| **SFT / SST** | *Symbolic Finite Transducer* (predicates instead of enumerated symbols on transitions) and *Streaming String Transducer* (registers updated under a copyless discipline). keiki's transducer is a hybrid of the two. |
| **carrier** (the `phi` parameter on `BoolAlg`, `SymTransducer`) | Universal algebra. The *carrier set* of an algebraic structure is the underlying set of its elements (e.g. the carrier of a group is its element set). `phi` is the type carrying the predicate values; swapping the carrier (`HsPred` → `SymPred`) swaps the algebra without changing the structure. |
| **predicate algebra / `BoolAlg`** | An *effective Boolean algebra* in the SFT literature: a Boolean algebra (top, bot, ∧, ∨, ¬) whose satisfiability is decidable. "Effective" means the decision procedure exists; without it, no analyses are possible. |

#### Borrowed from event-sourcing vocabulary

| Name | Where it comes from |
|---|---|
| **emit** | Standard event-sourcing verb: an aggregate *emits* events as the record of state changes. Chosen over "produce" / "output" / "yield" because it's the term DDD/ES literature uses. |
| **apply / evolve** | Chassaing's Decider names. `evolve` is the public name; `apply` survives in keiki as `applyEvent` because we're naming the event-replay direction explicitly. |
| **reconstitute** | Event-sourcing term for rebuilding an aggregate's state by folding `apply` over its event log. Sometimes called "rehydrate" in other libraries; keiki uses `reconstitute` because it matches the formal "fold over the language" framing. |
| **aggregate** | DDD (Eric Evans). A consistency boundary: a cluster of objects treated as one for state changes. In keiki, exactly one transducer. |
| **wire** (as in `WireCtor`, `wireFoo`) | "On the wire" — the serialised form an event takes when written to the event log or sent over the network. A `WireCtor` is reified evidence about how an event constructor is laid out for serialisation. The companion `InCtor` is the input side; `WireCtor` is the output (wire) side. |
| **saga / process manager** | Garcia-Molina & Salem's *Sagas* (1987) for the transactional pattern; "process manager" is Hohpe & Woolf's *Enterprise Integration Patterns* term for a long-running orchestrator. Both are modelled in keiki as transducers whose input alphabet is one bounded context's events and whose output is another's commands. |

#### Built locally

| Name | Why this name |
|---|---|
| **`InCtor` / `WireCtor`** | "Ctor" is the conventional Haskell shorthand for "constructor". `InCtor` reifies an *input* (command) constructor; `WireCtor` reifies an *output* (event) constructor for serialisation onto the wire. |
| **`OPack`** | "Output Pack" — an output term *packed* together with its input-side `InCtor` so replay can recover the input from the event alone. The `O` prefix matches `OutFields` / `OutTerm`; the "pack" suffix signals that everything needed for both forward emission and inverse replay is bundled in one constructor. |
| **`OutFields`** | A heterogeneous list of `Term`s, one per *field* of the *output* event's payload record. The name says exactly what it is. |
| **`<Ctor>TermFields`** | TH-emitted record companion to a `WireCtor`. Each field is a `Term` (not a value), so the type literally is *fields-of-Terms*. The leading `<Ctor>` distinguishes the per-event records (`EmailSentTermFields`, `RegistrationStartedTermFields`, …). |
| **`PayloadProj`** | "Payload Projection". Opaque handle threaded into an `onCmd` body that lets you *project* (read) fields out of the input command's *payload* via record-dot syntax (`d.fieldName`). |
| **`SymTransducer`** | "Symbolic-register Transducer". The "Sym" prefix flags the SFT predicate-on-guard heritage; the type is also where the SST-style register file lives. (It was renamed from `Transducer` mid-design when the symbolic surface arrived; some research notes still use the old name.) |
| **`HsPred` / `SymPred`** | The two predicate carriers. `HsPred` = "Haskell predicate" — interpreted by concrete `evalPred`. `SymPred` = "Symbolic predicate" — same constructors, but the `BoolAlg` instance routes through SBV. The names mark *which* `BoolAlg` instance fires, not a difference in shape. |
| **B-view / B-presentation / C-foundation** | Alphabetical labels from the data-carrying-state design exploration: direction **A** was sum-types-with-payloads (rejected); direction **B** was indexed state per vertex; direction **C** was symbolic + register automata. The synthesis ratified "C is the formalism, B is an optional presentation layer." `deriveView` and `Jitsurei.UserRegistration.userView` deliver the B presentation; everything else (`SymTransducer`, the term language, the predicates) is C. |
| **`goto`** | The edge body is structurally a procedure that ends with a transfer of control. "goto V" is the most universally familiar name for "set the next program counter to V". Each edge body must call `goto` exactly once. |
| **`from`** | Reads as "edges *from* vertex V". The block lists the outgoing edges of one source vertex. |
| **`onCmd` / `onEpsilon`** | Reads as "*on* this command" / "*on* an epsilon transition" — the trigger that fires the edge. The conventional reading-aloud is "*from* PotentialCustomer, *on* StartRegistration command, …". |
| **`requireEq` / `requireGuard`** | "Require this equality (or this predicate) hold for the edge to fire." Conjoined into the edge guard; the edge fires only when every requirement holds. |
| **`emit` (builder)** | Same verb as the event-sourcing meaning: *emit* an event from this edge. |
| **`withSymPred`** | The "with" prefix is the standard Haskell convention for adapter functions: `withFoo x f` runs `f` in a context where `Foo` is available. `withSymPred t` returns a transducer with its guards re-tagged as `SymPred`s — same content, swapped predicate carrier. |
| **`buildTransducer`** | Top-level entry of the *builder*. The Haskell convention for builder-pattern entry points. |
| **slot, in `slot @"name"`** | Same word as the glossary slot, used as a function. `slot @"x"` resolves to the typed `IndexN "x" rs r` value pointing into the register file's "x" slot. |
| **`deriveAggregateCtors` / `deriveWireCtors` / `deriveView`** | Each splice *derives* a family of declarations. The suffix says what side: aggregate (input/command) ctors, wire (output/event) ctors, or the per-vertex B-view. |
| **`solveOutput`** | The *runtime* inverter that *solves* for the input given an event by inverting the edge's output term. The name describes the operation: solve the equation `output(input) = event` for `input`. |
| **`checkHiddenInputs`** | Flags edges that read input fields *hidden* from the output — i.e. the input field appears in the update or guard but not in the emitted event. Such reads are *hidden* from replay, hence the name. |
| **`SymPred`'s `Sym`-typeclass curated set** | "Sym" everywhere is short for "symbolic". `Sym a` = "type a has a curated symbolic representation"; `SymRep a` = its symbolic representation type; `symLit` / `symFree` = symbolic-side literal/variable. |

---

<a id="ep-19-migration"></a>
## 11. Migration to the release Core API

If you used either prototype Decider surface, migrate directly to the
release Core API. Fixed-shape chains still collapse into multiple
`emit` calls on one edge; branching `Continue` commands remain real
commands.

| Prototype surface | Release surface |
|---|---|
| `toMultiDecider t cfg` / `toDecider t` | `stepEither t state command` for forward decisions; `reconstituteEither` or `replayEvents` for hydration. |
| `DriverConfig` + `isInternal`         | Deleted. The aggregate's vertex enum no longer needs internal-vs-public markers. |
| `chainTo intermediate inCtor`         | Drop the verb. Put two `B.emit` calls in one `onCmd` body. Drop the intermediate vertex from the `Vertex` enum and the advancement `Continue` constructor from the command enum (for *fixed-shape* multi-event commands only — see below). |
| `Continue` synthetic command (for fixed-shape chains) | Delete the constructor. Collapse `from PotentialCustomer` + `from Registering` into one block with two `emit`s. |
| `Continue` synthetic command (for branching at `UnderReview`) | **Keep**. This is genuine branching, not a multi-event chain — the post-`Continue` edge fires approve *or* decline based on a guard. See `Jitsurei.LoanApplication`. |
| `*DriverConfig` per-aggregate declarations | Delete. |
| `Jitsurei.LoanApplicationChained`, `userRegChained` | Deleted; the canonical builder form now expresses the same thing via multi-`emit`. |
| `applyEvents :: ... -> [co] -> Maybe (s, RegFile rs)` | Prefer `applyEventsEither`; the `Maybe` name remains a compatibility wrapper. |
| `applyEvent` / `evolveStreaming` | Use `applyEventStreamingEither` for one event or `replayEvents` for a resumable stream. `applyEvent` remains explicitly letter-only. |
| `Decider c e s` | Removed. There is no defensive no-op replay policy in the release API. |

For multi-event authoring, see
[`multi-event-commands.md`](multi-event-commands.md).

---

## 12. Where to go from here

Each of the four topics below has its own dedicated guide in
this folder. Read those when you hit the topic; they cover the
operational side in depth without re-deriving the basics this
guide already established.

- **Compose two aggregates.** `composition.md`. The smoke test
  `AlertSource ⨾ EmailDelivery` in
  `test/Keiki/CompositionSpec.hs` is the worked example. Formal
  semantics in
  `docs/research/composition-combinators-design.md`.
- **Reshape one aggregate's input or output alphabet.** `profunctor.md`.
  `lmapCi` / `rmapCo` / `dimapTransducer` / `lmapMaybeCi` rewrite
  the edges of an existing transducer to consume a wider command
  type, emit a versioned event, or filter incoming commands at the
  routing boundary. The wrapper `SomeSymTransducer ci co` slots
  keiki into ecosystem typeclasses (`Profunctor`, lens optics).
  Forward-only — read the variance caveat at the top of the
  guide before using it on a replay path.
- **Add symbolic CI.** `symbolic-ci.md`. Wires
  `isSingleValuedSym (withSymPred yourAggregate)` into the test
  suite and z3 onto the CI image. Pairs with
  `docs/research/symbolic-analysis-and-runtime-implications.md`
  for the "what does this cost" reference.
- **Know which events round-trip on replay.** `output-invertibility.md`.
  The exact rule for which output expression shapes `solveOutput` can
  use to recover a command and which derived terms it recomputes and verifies,
  plus worked recipes for events that store a derived value. Pair it with
  `../foundations/07-replay-verification-and-trusted-events.md` before you
  treat an audit/`previous*` field or literal-looking output as an integrity
  assertion.
- **Drop down to the AST.** `ast-drop-down.md`. When the builder
  can't express what you need, hand-author `Edge` records against
  `Keiki.Core`. Reference templates: `userRegAST` and
  `emailDeliveryAST` in the example modules.
- **Per-vertex views.** `b-views.md`. `deriveView` emits the
  per-vertex B-view (singletons GADT + View GADT + projection
  function). Consumed from serialisers, UI, or read-side
  projections. Design rationale in
  `docs/research/genview-th-splice-design.md`.
- **Multi-event commands.** `multi-event-commands.md`. How to
  write a command that emits multiple events from one transition,
  the single-snapshot evaluation rule, when to use multi-`emit`
  vs. multiple disjoint-guarded edges, and the two replay regimes
  (chunked via `applyEvents`; streaming via `applyEventStreaming`
  + `Keiki.Core.InFlight`).
- **Worked multi-aggregate workflow.** `loan-application-tutorial.md`.
  Walks an extended loan-underwriting example end-to-end:
  multi-field threshold guards, ε-edges, per-vertex View
  variance, branching commands via `Continue`, and a three-aggregate
  composition mirroring a production Aggregate → Process →
  Aggregate pattern. Read after the per-feature guides above to
  see how they fit together in one domain.

When you find a gap in this guide, the right fix is to file an
issue against this file rather than re-deriving the answer from
scratch. The guide is meant to absorb every recurring "how do I
do X" question.

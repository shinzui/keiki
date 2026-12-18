{-# LANGUAGE TypeFamilies #-}
-- 'compose''s @Disjoint (Names rs1) (Names rs2)@ constraint is the
-- documented precondition that @rs1@ and @rs2@ have disjoint
-- slot-name domains; the body uses raw 'UCombine' (decision logged
-- in EP-18) so GHC sees the constraint as unused. Same reasoning as
-- "Keiki.Core"'s 'combine'.
{-# OPTIONS_GHC -Wno-partial-fields -Wno-redundant-constraints #-}

-- | Sequential composition of two 'SymTransducer's.
--
-- Stability: experimental. The categorical representation may change before
-- its full law contract is resolved. For validated aggregate pipelines prefer
-- 'composeChecked'; 'compose' remains the unchecked construction primitive.
--
-- Given a transducer @t1@
-- whose output alphabet is @mid@ and a transducer @t2@ whose input
-- alphabet is also @mid@, @compose t1 t2@ is the composite transducer
-- whose input is t1's input, whose output is t2's output, whose
-- vertex is the pair (wrapped in 'Composite' so 'Bounded'/'Enum'
-- derive cleanly), and whose register file is @'Append' rs1 rs2@.
-- Update right-hand sides use the entry register snapshot. For a
-- multi-event t1 edge, path expansion symbolically threads each t2 write
-- into later t2 guards, updates, and outputs before collapsing the path.
-- A comparison leaf that reads a different mid constructor becomes
-- 'PBot'; mismatched reads in other positions become opaque poison terms
-- that structural validation and rendering can inspect safely and whose
-- values raise only if an unsatisfiable edge nevertheless demands them.
--
-- See @docs/research/composition-combinators-design.md@ for the
-- formal semantics, the substitution algorithm, the proof sketch
-- of single-valuedness preservation, and the documented
-- limitations (t1 outputs must be 'OPack', t2 mid-side guards must
-- be structural, both must avoid the v1 escape hatches).
--
-- Both EP-11 (under MP-4) and the design note are the source of
-- truth; this module's haddock summarises the mechanics, not the
-- rationale.
module Keiki.Composition
  ( -- * The composite vertex
    Composite (..),

    -- * Sequential composition
    compose,
    ComposeAlignmentWarning (..),
    checkComposeAlignment,
    composeChecked,

    -- * Disjoint-input dispatch
    alternative,

    -- * Single-step feedback
    feedback1,

    -- * Index / term weakening (exposed for advanced uses)
    WeakenR (..),
    weakenL,
    weakenLTerm,
    weakenLPred,
    weakenLUpdate,
    weakenRTerm,
    weakenRPred,
    weakenRUpdate,
    weakenROutFields,

    -- * Slot-list witnesses
    SlotListWitness (..),
    KnownSlots (..),
    appendWitness,
    withKnownSlots,
    withDisjointNil,
    witnessNames,

    -- * Substitution (exposed for advanced uses)
    substTerm,
    substPred,
    substUpdate,
    substOut,
    substOutFields,

    -- * Either lifters (alternative-side, exposed for advanced uses)
    leftInCtor,
    rightInCtor,
    leftWireCtor,
    rightWireCtor,
    liftLTermAlt,
    liftRTermAlt,
    liftLPredAlt,
    liftRPredAlt,
    liftLUpdateAlt,
    liftRUpdateAlt,
    liftLOutAlt,
    liftROutAlt,
    liftLOutFieldsAlt,
    liftROutFieldsAlt,

    -- * N-ary coproduct injectors (EP-48)
    wireCtor3At1,
    wireCtor3At2,
    wireCtor3At3,
    inCtor3At1,
    inCtor3At2,
    inCtor3At3,
    outTerm3At1,
    outTerm3At2,
    outTerm3At3,
  )
where

import Data.List (isInfixOf, isSuffixOf, nub)
import Data.Proxy (Proxy (..))
import Data.Set qualified as Set
import Data.Type.Equality ((:~:) (Refl))
import Data.Typeable (Typeable)
import GHC.TypeLits (KnownSymbol)
import Keiki.Core
import Keiki.Generics (Append, appendRegFile)
import Keiki.Internal.ConstructorEvidence (constructorEvidence)
import Keiki.Internal.WireSchema
  ( InWireFieldAlignment (..),
    InWireSchemaComparison (..),
    compareInCtorWireSchemas,
    prefixInCtorSchemaLeft,
    prefixInCtorSchemaRight,
    prefixWireSchemaLeft,
    prefixWireSchemaRight,
  )
import NoThunks.Class (NoThunks (..), allNoThunks)
import Unsafe.Coerce (unsafeCoerce)

-- * The composite vertex ---------------------------------------------------

-- | The composite of two vertex types. A newtype around a pair so
-- 'Bounded'/'Enum'/'Eq'/'Show' derive cleanly without orphan
-- instances on @(s1, s2)@ — those would conflict with downstream
-- code.
data Composite s1 s2 = Composite !s1 !s2
  deriving (Eq, Ord, Show)

instance (Bounded s1, Bounded s2) => Bounded (Composite s1 s2) where
  minBound = Composite minBound minBound
  maxBound = Composite maxBound maxBound

-- | Column-major enumeration: @Composite s1 s2@ enumerates
-- @s2@ within each @s1@. Indexing assumes both component
-- @Enum@s have contiguous @[minBound .. maxBound]@ ranges (the
-- common case for a derived 'Enum' on an enum-like data type).
instance
  ( Bounded s1,
    Enum s1,
    Bounded s2,
    Enum s2
  ) =>
  Enum (Composite s1 s2)
  where
  toEnum n =
    let n2 = fromEnum (maxBound :: s2) - fromEnum (minBound :: s2) + 1
        (q, r) = n `divMod` n2
     in Composite
          (toEnum (q + fromEnum (minBound :: s1)))
          (toEnum (r + fromEnum (minBound :: s2)))
  fromEnum (Composite a b) =
    let n2 = fromEnum (maxBound :: s2) - fromEnum (minBound :: s2) + 1
        ai = fromEnum a - fromEnum (minBound :: s1)
        bi = fromEnum b - fromEnum (minBound :: s2)
     in ai * n2 + bi

-- The 'Composite' constructor is strict in both components by
-- construction (see the bang patterns above), so leaks can only enter
-- through the children. The instance recurses into both.
instance (NoThunks s1, NoThunks s2) => NoThunks (Composite s1 s2) where
  showTypeOf _ = "Composite"
  wNoThunks ctx (Composite a b) =
    allNoThunks
      [ noThunks ("Composite.left" : ctx) a,
        noThunks ("Composite.right" : ctx) b
      ]

-- * WeakenR: lift an Index over rs2 to (Append rs1 rs2) -------------------

-- | Lift a tail-side 'Index' (or 'IndexN') across an rs1 prefix.
-- The class is indexed by @rs1@; instances walk rs1's slot list with
-- 'SIdx' / 'IS' prepends, converting an @'Index' rs2 r@ into an
-- @'Index' (Append rs1 rs2) r@ and an @'IndexN' s rs2 r@ into an
-- @'IndexN' s (Append rs1 rs2) r@.
class WeakenR (rs1 :: [Slot]) where
  weakenR ::
    forall rs2 r. Index rs2 r -> Index (Append rs1 rs2) r
  weakenRIndexN ::
    forall rs2 s r. IndexN s rs2 r -> IndexN s (Append rs1 rs2) r

instance WeakenR '[] where
  weakenR i = i
  weakenRIndexN i = i

instance (WeakenR rs1) => WeakenR ('(s, t) ': rs1) where
  weakenR i = SIdx (weakenR @rs1 i)
  weakenRIndexN i = IS (weakenRIndexN @rs1 i)

-- * Slot-list witnesses ---------------------------------------------------

-- | Value-level singleton of a slot-list spine. 'WNil' mirrors @'[]@;
-- 'WCons' mirrors one cons cell, capturing the slot name's
-- 'KnownSymbol'. Packed by 'Keiki.Profunctor.SomeSymTransducer' at
-- wrap time (where @rs@ is concrete) so that instance dictionaries
-- for hidden slot lists can later be re-derived by structural
-- recursion instead of fabricated with @unsafeCoerce@.
data SlotListWitness (rs :: [Slot]) where
  WNil :: SlotListWitness '[]
  WCons :: (KnownSymbol s) => SlotListWitness rs -> SlotListWitness ('(s, t) ': rs)

-- | Conjure a 'SlotListWitness' for a concrete slot list. The
-- superclasses bundle the two structural classes every wrapper
-- consumer needs, so a packed @KnownSlots rs@ also supplies
-- 'WeakenR' and 'KnownSlotNames'.
class (WeakenR rs, KnownSlotNames rs) => KnownSlots (rs :: [Slot]) where
  slotWitness :: SlotListWitness rs

instance KnownSlots '[] where
  slotWitness = WNil

instance (KnownSymbol s, KnownSlots rs) => KnownSlots ('(s, t) ': rs) where
  slotWitness = WCons (slotWitness @rs)

-- | Append two witnesses. This is the value-level mirror of
-- 'Keiki.Generics.appendRegFile'; each equation matches one
-- 'Append' reduction step.
appendWitness ::
  SlotListWitness rs1 ->
  SlotListWitness rs2 ->
  SlotListWitness (Append rs1 rs2)
appendWitness WNil w2 = w2
appendWitness (WCons w1) w2 = WCons (appendWitness w1 w2)

-- | Discharge @KnownSlots rs@, and therefore 'WeakenR rs' and
-- 'KnownSlotNames rs', from a witness by induction on its spine.
withKnownSlots :: SlotListWitness rs -> ((KnownSlots rs) => r) -> r
withKnownSlots WNil k = k
withKnownSlots (WCons w) k = withKnownSlots w k

-- | Discharge @Disjoint (Names rs) '[]@: no slot name collides with
-- the empty list. This replaces the fabricated evidence formerly
-- used by 'Keiki.Profunctor.left''.
withDisjointNil :: SlotListWitness rs -> ((Disjoint (Names rs) '[]) => r) -> r
withDisjointNil WNil k = k
withDisjointNil (WCons w) k = withDisjointNil w k

-- | Return the names described by a witness, using the same induction
-- that re-derives the structural dictionaries.
witnessNames :: forall rs. SlotListWitness rs -> [String]
witnessNames w = withKnownSlots w (slotNames @rs)

-- * weakenL: lift an Index over rs1 to (Append rs1 rs2) -------------------

-- | Lift a head-side 'Index' across an rs2 suffix. Walks the
-- existing 'Index' shape; @ZIdx@ stays @ZIdx@, @SIdx i@ recurses.
weakenL :: forall rs1 rs2 r. Index rs1 r -> Index (Append rs1 rs2) r
weakenL ZIdx = ZIdx
weakenL (SIdx i) = SIdx (weakenL @_ @rs2 i)

-- | Walk a 'Term' and weaken every register read across an rs2
-- suffix. 'TInpCtorField', 'TLit', and 'TOpaqueLit' do not touch the register file,
-- so they pass through unchanged.
weakenLTerm ::
  forall rs1 rs2 ci ifs r.
  Term rs1 ci ifs r -> Term (Append rs1 rs2) ci ifs r
weakenLTerm (TLit r) = TLit r
weakenLTerm (TOpaqueLit r) = TOpaqueLit r
weakenLTerm (TReg ix) = TReg (weakenL @rs1 @rs2 ix)
weakenLTerm (TInpCtorField ic ix) = TInpCtorField ic ix
weakenLTerm (TApp1 f t) = TApp1 f (weakenLTerm @rs1 @rs2 t)
weakenLTerm (TArith op a b) =
  TArith op (weakenLTerm @rs1 @rs2 a) (weakenLTerm @rs1 @rs2 b)
weakenLTerm (TNaturalRead witness t) = TNaturalRead witness (weakenLTerm @rs1 @rs2 t)
weakenLTerm (TNaturalBuild witness t) = TNaturalBuild witness (weakenLTerm @rs1 @rs2 t)
weakenLTerm (TApp2 f a b) =
  TApp2
    f
    (weakenLTerm @rs1 @rs2 a)
    (weakenLTerm @rs1 @rs2 b)
weakenLTerm (TFieldProj witness base) =
  TFieldProj witness $ case base of
    PBReg ix -> PBReg (weakenL @rs1 @rs2 ix)
    PBInp ic ix -> PBInp ic ix

-- | Walk an 'HsPred' and weaken every term inside it.
weakenLPred ::
  forall rs1 rs2 ci.
  HsPred rs1 ci -> HsPred (Append rs1 rs2) ci
weakenLPred PTop = PTop
weakenLPred PBot = PBot
weakenLPred (PAnd p q) =
  PAnd
    (weakenLPred @rs1 @rs2 p)
    (weakenLPred @rs1 @rs2 q)
weakenLPred (POr p q) =
  POr
    (weakenLPred @rs1 @rs2 p)
    (weakenLPred @rs1 @rs2 q)
weakenLPred (PNot p) = PNot (weakenLPred @rs1 @rs2 p)
weakenLPred (PEq a b) =
  PEq
    (weakenLTerm @rs1 @rs2 a)
    (weakenLTerm @rs1 @rs2 b)
weakenLPred (PInCtor ic) = PInCtor ic
weakenLPred PLeftArm = PLeftArm
weakenLPred PRightArm = PRightArm
weakenLPred (PCmp op a b) =
  PCmp
    op
    (weakenLTerm @rs1 @rs2 a)
    (weakenLTerm @rs1 @rs2 b)

-- | Walk an 'Update' and weaken every register write + every
-- right-hand-side 'Term'. The slot-name index @w@ is preserved by
-- weakening — adding new slots to the right of @rs1@ does not change
-- which slot names the update writes.
weakenLUpdate ::
  forall rs1 rs2 w ci.
  Update rs1 w ci -> Update (Append rs1 rs2) w ci
weakenLUpdate UKeep = UKeep
weakenLUpdate (USet ix t) =
  USet
    (weakenLIndexN @rs1 @rs2 ix)
    (weakenLTerm @rs1 @rs2 t)
weakenLUpdate (UCombine a b) =
  UCombine
    (weakenLUpdate @rs1 @rs2 a)
    (weakenLUpdate @rs1 @rs2 b)

-- | Slot-name-tagged analogue of 'weakenL'. Walks an existing
-- 'IndexN' shape; @IZ@ stays @IZ@, @IS i@ recurses. Preserves the
-- slot symbol carried by the index.
weakenLIndexN :: forall rs1 rs2 s r. IndexN s rs1 r -> IndexN s (Append rs1 rs2) r
weakenLIndexN IZ = IZ
weakenLIndexN (IS i) = IS (weakenLIndexN @_ @rs2 i)

-- * weakenR-walking helpers: lift terms / preds / updates over an rs1 prefix --

-- | Walk a 'Term' on a tail-side register file and lift every register
-- read across an rs1 prefix using 'weakenR'. The input alphabet @ci@
-- is preserved.
weakenRTerm ::
  forall rs1 rs2 ci ifs r.
  (WeakenR rs1) =>
  Term rs2 ci ifs r -> Term (Append rs1 rs2) ci ifs r
weakenRTerm (TLit r) = TLit r
weakenRTerm (TOpaqueLit r) = TOpaqueLit r
weakenRTerm (TReg ix) = TReg (weakenR @rs1 ix)
weakenRTerm (TInpCtorField ic ix) = TInpCtorField ic ix
weakenRTerm (TApp1 f t) = TApp1 f (weakenRTerm @rs1 @rs2 t)
weakenRTerm (TArith op a b) =
  TArith op (weakenRTerm @rs1 @rs2 a) (weakenRTerm @rs1 @rs2 b)
weakenRTerm (TNaturalRead witness t) = TNaturalRead witness (weakenRTerm @rs1 @rs2 t)
weakenRTerm (TNaturalBuild witness t) = TNaturalBuild witness (weakenRTerm @rs1 @rs2 t)
weakenRTerm (TApp2 f a b) =
  TApp2
    f
    (weakenRTerm @rs1 @rs2 a)
    (weakenRTerm @rs1 @rs2 b)
weakenRTerm (TFieldProj witness base) =
  TFieldProj witness $ case base of
    PBReg ix -> PBReg (weakenR @rs1 ix)
    PBInp ic ix -> PBInp ic ix

-- | Walk an 'HsPred' on a tail-side register file and lift every term
-- inside via 'weakenRTerm'.
weakenRPred ::
  forall rs1 rs2 ci.
  (WeakenR rs1) =>
  HsPred rs2 ci -> HsPred (Append rs1 rs2) ci
weakenRPred PTop = PTop
weakenRPred PBot = PBot
weakenRPred (PAnd p q) =
  PAnd
    (weakenRPred @rs1 @rs2 p)
    (weakenRPred @rs1 @rs2 q)
weakenRPred (POr p q) =
  POr
    (weakenRPred @rs1 @rs2 p)
    (weakenRPred @rs1 @rs2 q)
weakenRPred (PNot p) = PNot (weakenRPred @rs1 @rs2 p)
weakenRPred (PEq a b) =
  PEq
    (weakenRTerm @rs1 @rs2 a)
    (weakenRTerm @rs1 @rs2 b)
weakenRPred (PInCtor ic) = PInCtor ic
weakenRPred PLeftArm = PLeftArm
weakenRPred PRightArm = PRightArm
weakenRPred (PCmp op a b) =
  PCmp
    op
    (weakenRTerm @rs1 @rs2 a)
    (weakenRTerm @rs1 @rs2 b)

-- | Walk an 'Update' on a tail-side register file and lift every
-- register write + RHS 'Term' across an rs1 prefix. The slot-name
-- index @w@ is preserved.
weakenRUpdate ::
  forall rs1 rs2 w ci.
  (WeakenR rs1) =>
  Update rs2 w ci -> Update (Append rs1 rs2) w ci
weakenRUpdate UKeep = UKeep
weakenRUpdate (USet ix t) =
  USet
    (weakenRIndexN @rs1 ix)
    (weakenRTerm @rs1 @rs2 t)
weakenRUpdate (UCombine a b) =
  UCombine
    (weakenRUpdate @rs1 @rs2 a)
    (weakenRUpdate @rs1 @rs2 b)

-- | Walk an 'OutFields' chain on a tail-side register file and lift
-- every term across an rs1 prefix.
weakenROutFields ::
  forall rs1 rs2 ci ifs fs.
  (WeakenR rs1) =>
  OutFields rs2 ci ifs fs -> OutFields (Append rs1 rs2) ci ifs fs
weakenROutFields OFNil = OFNil
weakenROutFields (OFCons t rest) =
  OFCons
    (weakenRTerm @rs1 @rs2 t)
    (weakenROutFields @rs1 @rs2 rest)

-- | Walk an 'OutTerm' on a tail-side register file and lift every
-- register read across an rs1 prefix. The 'OPack' wrapping is
-- structurally preserved; only the underlying 'OutFields' chain is
-- walked.
weakenROut ::
  forall rs1 rs2 ci co.
  (WeakenR rs1) =>
  OutTerm rs2 ci co -> OutTerm (Append rs1 rs2) ci co
weakenROut (OPack ic wc fs) =
  OPack ic wc (weakenROutFields @rs1 @rs2 fs)

-- * weakenL-walking helpers (output-term variant) -------------------------

-- | Walk an 'OutFields' chain on a head-side register file and lift
-- every term across an rs2 suffix.
weakenLOutFields ::
  forall rs1 rs2 ci ifs fs.
  OutFields rs1 ci ifs fs -> OutFields (Append rs1 rs2) ci ifs fs
weakenLOutFields OFNil = OFNil
weakenLOutFields (OFCons t rest) =
  OFCons
    (weakenLTerm @rs1 @rs2 t)
    (weakenLOutFields @rs1 @rs2 rest)

-- | Walk an 'OutTerm' on a head-side register file and lift every
-- register read across an rs2 suffix.
weakenLOut ::
  forall rs1 rs2 ci co.
  OutTerm rs1 ci co -> OutTerm (Append rs1 rs2) ci co
weakenLOut (OPack ic wc fs) =
  OPack ic wc (weakenLOutFields @rs1 @rs2 fs)

-- * Substitution algorithm -------------------------------------------------

-- | The integer position of an 'Index' in its slot list.
-- (Local replica of 'Keiki.Core''s internal @indexInt@; not
-- exported there.)
indexInt :: Index rs r -> Int
indexInt ZIdx = 0
indexInt (SIdx i) = 1 + indexInt i

-- | Select the output term corresponding to one input slot. The alignment
-- witness proves both arity and result type, so no result-type cast is needed.
alignedInputField ::
  InWireFieldAlignment inputFields wireFields ->
  Index inputFields result ->
  OutFields rs ci sourceInputFields wireFields ->
  Term rs ci sourceInputFields result
alignedInputField InWireFieldsAlignedNil index OFNil = case index of {}
alignedInputField (InWireFieldsAlignedCons _) ZIdx (OFCons term _) = term
alignedInputField (InWireFieldsAlignedCons rest) (SIdx index) (OFCons _ fields) =
  alignedInputField rest index fields

-- | A structurally inert term whose value raises only when demanded.
-- Structural walkers see an opaque 'TApp1' over a harmless literal, so a
-- constructor-mismatched composite edge cannot crash validation or rendering.
poisonTerm :: String -> Term rs ci ifs r
poisonTerm message = TApp1 (\() -> error message) (TOpaqueLit ())

-- | Detect a field read that lacks definite structural alignment with the
-- mid constructor produced by the upstream output.
termHasCtorMismatch :: WireCtor mid fields -> Term rs mid ifs r -> Bool
termHasCtorMismatch _ (TLit _) = False
termHasCtorMismatch _ (TOpaqueLit _) = False
termHasCtorMismatch _ (TReg _) = False
termHasCtorMismatch expected (TInpCtorField inputCtor _) =
  not (inputCtorAlignsWire inputCtor expected)
termHasCtorMismatch expected (TApp1 _ term) = termHasCtorMismatch expected term
termHasCtorMismatch expected (TArith _ a b) =
  termHasCtorMismatch expected a || termHasCtorMismatch expected b
termHasCtorMismatch expected (TApp2 _ a b) =
  termHasCtorMismatch expected a || termHasCtorMismatch expected b
termHasCtorMismatch _ (TFieldProj _ (PBReg _)) = False
termHasCtorMismatch expected (TFieldProj _ (PBInp inputCtor _)) =
  not (inputCtorAlignsWire inputCtor expected)
termHasCtorMismatch expected (TNaturalRead _ term) = termHasCtorMismatch expected term
termHasCtorMismatch expected (TNaturalBuild _ term) = termHasCtorMismatch expected term

inputCtorAlignsWire :: InCtor carrier inputFields -> WireCtor carrier wireFields -> Bool
inputCtorAlignsWire inputCtor wireCtor =
  case compareInCtorWireSchemas inputCtor.icSchema wireCtor.wcSchema of
    InWireSchemasEqual _ -> True
    InWireSchemasDifferent -> False
    InWireSchemasUnwitnessed -> False

inputCtorAlignsOutTerm :: InCtor carrier inputFields -> OutTerm rs ci carrier -> Bool
inputCtorAlignsOutTerm inputCtor (OPack _ wireCtor _) =
  inputCtorAlignsWire inputCtor wireCtor

-- | Substitute a t2-side 'Term' against t1's edge output. See the
-- design note's "Substituting a Term" section for the rules.
--
-- The result reads from the appended register file
-- @Append rs1 rs2@: rs1 reads come from t1's of1 traversal (these
-- propagate t1's input @ci1@); rs2 reads come from t2's term
-- weakened across the rs1 prefix.
substTerm ::
  forall rs1 rs2 ci1 mid ifs2 ifsR r.
  (WeakenR rs1) =>
  Term rs2 mid ifs2 r ->
  OutTerm rs1 ci1 mid ->
  Term (Append rs1 rs2) ci1 ifsR r
substTerm (TLit r) _o1 = TLit r
substTerm (TOpaqueLit r) _o1 = TOpaqueLit r
substTerm (TReg ix2) _o1 = TReg (weakenR @rs1 ix2)
substTerm (TInpCtorField ic2 ix2) o1 =
  substInputField @rs1 @rs2 ic2 ix2 o1
substTerm (TFieldProj witness (PBReg ix2)) _o1 =
  TFieldProj witness (PBReg (weakenR @rs1 ix2))
substTerm (TFieldProj witness (PBInp ic2 ix2)) o1 =
  projectThroughTerm witness (substInputField @rs1 @rs2 ic2 ix2 o1)
substTerm (TApp1 f t) o1 = TApp1 f (substTerm @rs1 @rs2 t o1)
substTerm (TArith op a b) o1 =
  TArith op (substTerm @rs1 @rs2 a o1) (substTerm @rs1 @rs2 b o1)
substTerm (TNaturalRead witness t) o1 =
  TNaturalRead witness (substTerm @rs1 @rs2 t o1)
substTerm (TNaturalBuild witness t) o1 =
  TNaturalBuild witness (substTerm @rs1 @rs2 t o1)
substTerm (TApp2 f a b) o1 =
  TApp2
    f
    (substTerm @rs1 @rs2 a o1)
    (substTerm @rs1 @rs2 b o1)

substInputField ::
  forall rs1 rs2 ci1 mid ifs2 ifsR r.
  (WeakenR rs1) =>
  InCtor mid ifs2 ->
  Index ifs2 r ->
  OutTerm rs1 ci1 mid ->
  Term (Append rs1 rs2) ci1 ifsR r
substInputField ic2 ix2 o1 =
  case o1 of
    OPack _ic1 wc1 of1 ->
      case compareInCtorWireSchemas ic2.icSchema wc1.wcSchema of
        InWireSchemasEqual alignment ->
          weakenLTerm @rs1 @rs2
            ( unsafeReindexTermInput
                (alignedInputField alignment ix2 of1)
            )
        InWireSchemasDifferent ->
          poisonTerm
            ( "Keiki.Composition.compose: structurally different input and wire constructors: t2 reads "
                <> icName ic2
                <> " while t1's edge carries "
                <> wcName wc1
                <> ". Diagnostic-name equality cannot authorize substitution."
            )
        InWireSchemasUnwitnessed ->
          poisonTerm
            ( "Keiki.Composition.compose: structural input/wire alignment is unavailable for t2 input "
                <> icName ic2
                <> " and t1 wire "
                <> wcName wc1
                <> ". Use Generic-derived trusted constructors before composing field reads."
            )

projectThroughTerm ::
  ( FieldProjection projection,
    KnownSymbol (FieldName projection),
    Typeable projection,
    Typeable (FieldOwner projection),
    Typeable (FieldResult projection)
  ) =>
  FieldWitness projection ->
  Term rs ci ifs (FieldOwner projection) ->
  Term rs ci ifs (FieldResult projection)
projectThroughTerm witness = fst . projectThroughTermWithStatus witness

data ProjectionTransformStatus
  = ProjectionPreserved
  | ProjectionFolded
  | ProjectionLowered
  deriving stock (Eq, Show)

projectThroughTermWithStatus ::
  ( FieldProjection projection,
    KnownSymbol (FieldName projection),
    Typeable projection,
    Typeable (FieldOwner projection),
    Typeable (FieldResult projection)
  ) =>
  FieldWitness projection ->
  Term rs ci ifs (FieldOwner projection) ->
  (Term rs ci ifs (FieldResult projection), ProjectionTransformStatus)
projectThroughTermWithStatus witness (TReg ix) =
  (TFieldProj witness (PBReg ix), ProjectionPreserved)
projectThroughTermWithStatus witness (TInpCtorField ic ix) =
  (TFieldProj witness (PBInp ic ix), ProjectionPreserved)
projectThroughTermWithStatus witness (TLit owner) =
  (TOpaqueLit (fieldWitnessGet witness owner), ProjectionFolded)
projectThroughTermWithStatus witness (TOpaqueLit owner) =
  (TOpaqueLit (fieldWitnessGet witness owner), ProjectionFolded)
projectThroughTermWithStatus witness ownerTerm =
  (TApp1 (fieldWitnessGet witness) ownerTerm, ProjectionLowered)

-- | Re-index only a term's existential input schema after checked
-- input-to-wire alignment has fixed its result type. The term comes from the
-- upstream 'OPack', and 'substOut' rebuilds the composite at that same
-- upstream input schema; this cast cannot alter a value type.
unsafeReindexTermInput ::
  forall rs ci inputFields inputFields' result.
  Term rs ci inputFields' result ->
  Term rs ci inputFields result
unsafeReindexTermInput = unsafeCoerce

-- | Existentially realign a pending term after a separately checked
-- 'TypeRep' equality. This helper is not used by input/wire substitution.
unsafeCoerceTerm ::
  forall rs ci ifs ifs' r r'. Term rs ci ifs' r' -> Term rs ci ifs r
unsafeCoerceTerm = unsafeCoerce

-- | Substitute a t2-side 'HsPred' against t1's edge output. See
-- the design note's "Substituting an HsPred" section for the rules.
substPred ::
  forall rs1 rs2 ci1 mid.
  (WeakenR rs1) =>
  HsPred rs2 mid ->
  OutTerm rs1 ci1 mid ->
  HsPred (Append rs1 rs2) ci1
substPred PTop _o1 = PTop
substPred PBot _o1 = PBot
substPred (PAnd p q) o1 =
  PAnd
    (substPred @rs1 @rs2 p o1)
    (substPred @rs1 @rs2 q o1)
substPred (POr p q) o1 =
  POr
    (substPred @rs1 @rs2 p o1)
    (substPred @rs1 @rs2 q o1)
substPred (PNot p) o1 = PNot (substPred @rs1 @rs2 p o1)
substPred (PEq a b) o1 =
  case o1 of
    OPack _ wireCtor _ ->
      if termHasCtorMismatch wireCtor a
        || termHasCtorMismatch wireCtor b
        then PBot
        else
          PEq
            (substTerm @rs1 @rs2 a o1)
            (substTerm @rs1 @rs2 b o1)
substPred (PCmp op a b) o1 =
  case o1 of
    OPack _ wireCtor _ ->
      if termHasCtorMismatch wireCtor a
        || termHasCtorMismatch wireCtor b
        then PBot
        else
          PCmp
            op
            (substTerm @rs1 @rs2 a o1)
            (substTerm @rs1 @rs2 b o1)
substPred (PInCtor ic2) o1 =
  case o1 of
    OPack _ wc1 _
      | inputCtorAlignsWire ic2 wc1 -> PTop
      | otherwise -> PBot
substPred PLeftArm o1 = substLeftArmPred @rs1 @rs2 o1
substPred PRightArm o1 = substRightArmPred @rs1 @rs2 o1

-- | Preserve concrete arm tests when a sum-valued intermediate is
-- substituted away. The wire builder reconstructs the intermediate value
-- from a structural term for its fields; the resulting opaque term is exact
-- for forward evaluation (and conservatively opaque to the solver).
substLeftArmPred ::
  forall rs1 rs2 ci1 mid1 mid2.
  (WeakenR rs1) =>
  OutTerm rs1 ci1 (Either mid1 mid2) ->
  HsPred (Append rs1 rs2) ci1
substLeftArmPred (OPack _ wc fields) =
  PEq
    ( TApp1
        (\fs -> case wcBuild wc fs of Left _ -> True; Right _ -> False)
        (weakenLTerm @rs1 @rs2 (outFieldsAsTerm fields))
    )
    (TLit True)

substRightArmPred ::
  forall rs1 rs2 ci1 mid1 mid2.
  (WeakenR rs1) =>
  OutTerm rs1 ci1 (Either mid1 mid2) ->
  HsPred (Append rs1 rs2) ci1
substRightArmPred (OPack _ wc fields) =
  PEq
    ( TApp1
        (\fs -> case wcBuild wc fs of Left _ -> False; Right _ -> True)
        (weakenLTerm @rs1 @rs2 (outFieldsAsTerm fields))
    )
    (TLit True)

outFieldsAsTerm :: OutFields rs ci ifs fs -> Term rs ci ifs fs
outFieldsAsTerm OFNil = TLit ()
outFieldsAsTerm (OFCons term rest) = TApp2 (,) term (outFieldsAsTerm rest)

-- | Substitute a t2-side 'Update' against t1's edge output. The
-- slot-name index @w@ is preserved by substitution — substituting
-- input reads inside the right-hand-side 'Term's does not change
-- which slot names the update writes.
substUpdate ::
  forall rs1 rs2 w ci1 mid.
  (WeakenR rs1) =>
  Update rs2 w mid ->
  OutTerm rs1 ci1 mid ->
  Update (Append rs1 rs2) w ci1
substUpdate UKeep _o1 = UKeep
substUpdate (USet ix2 t) o1 =
  USet
    (weakenRIndexN @rs1 ix2)
    (substTerm @rs1 @rs2 t o1)
substUpdate (UCombine a b) o1 =
  UCombine
    (substUpdate @rs1 @rs2 a o1)
    (substUpdate @rs1 @rs2 b o1)

-- | Substitute a t2-side 'OutFields' chain against t1's edge output.
substOutFields ::
  forall rs1 rs2 ci1 mid ifs2 ifsR fs.
  (WeakenR rs1) =>
  OutFields rs2 mid ifs2 fs ->
  OutTerm rs1 ci1 mid ->
  OutFields (Append rs1 rs2) ci1 ifsR fs
substOutFields OFNil _o1 = OFNil
substOutFields (OFCons t rest) o1 =
  OFCons
    (substTerm @rs1 @rs2 t o1)
    (substOutFields @rs1 @rs2 rest o1)

-- | Substitute a t2-side 'OutTerm' against t1's edge output. The
-- composite's 'OPack' is tagged with t1's input constructor (the
-- @ic1@ from o1) — not t2's @ic2_co@. See the design note's
-- "Substituting an OutTerm" section.
substOut ::
  forall rs1 rs2 ci1 mid co.
  (WeakenR rs1) =>
  OutTerm rs2 mid co ->
  OutTerm rs1 ci1 mid ->
  OutTerm (Append rs1 rs2) ci1 co
substOut (OPack _ic2_co wc2_co of2) o1 =
  case o1 of
    OPack ic1 _wc1 _of1 ->
      OPack
        (unsafeCoerceInCtor ic1)
        wc2_co
        (substOutFields @rs1 @rs2 of2 o1)

-- | Coerce an 'InCtor''s @ci@ type. Unsound in general; the
-- composite uses ic1 (originally over @ci1@) and the type already
-- aligns — the call site is a structural identity. We use coerce
-- here only because the @InCtor@ shape doesn't admit a phantom
-- @ci@ tag we could thread through; this is a one-line escape
-- to keep the substitution writable. The runtime behaviour is
-- correct: ic1's icMatch / icBuild are exactly what 'solveOutput'
-- on the composite needs.
unsafeCoerceInCtor :: InCtor ci ifs -> InCtor ci' ifs
unsafeCoerceInCtor = unsafeCoerce

-- * Either lifters (alternative-side) -------------------------------------

-- | Lift an 'InCtor' from the left arm of an 'Either' input alphabet.
-- The resulting 'InCtor' matches only on @Left _@ inputs and
-- preserves the underlying constructor's slot list and round-trip;
-- 'icBuild' wraps the rebuilt @ci1@ in 'Left' so the lifted
-- transducer's 'solveOutput' walks back to the original input form.
leftInCtor :: InCtor ci1 ifs -> InCtor (Either ci1 ci2) ifs
leftInCtor InCtor {icName = n, icSchema = schema, icMatch = m, icBuild = b} =
  trustedInCtorInternal
    constructorEvidence
    n
    (prefixInCtorSchemaLeft schema)
    ( \case
        Left c1 -> m c1
        Right _ -> Nothing
    )
    (Left . b)

-- | Lift an 'InCtor' from the right arm of an 'Either' input
-- alphabet. Symmetric to 'leftInCtor'.
rightInCtor :: InCtor ci2 ifs -> InCtor (Either ci1 ci2) ifs
rightInCtor InCtor {icName = n, icSchema = schema, icMatch = m, icBuild = b} =
  trustedInCtorInternal
    constructorEvidence
    n
    (prefixInCtorSchemaRight schema)
    ( \case
        Left _ -> Nothing
        Right c2 -> m c2
    )
    (Right . b)

-- | Lift a 'WireCtor' from the left arm of an 'Either' output
-- alphabet. Matches only on @Left _@ outputs; rebuilds via
-- @Left . wcBuild@. Trusted schemas retain their field spine and receive a
-- structural left-arm path prefix; unavailable evidence stays unavailable.
leftWireCtor :: WireCtor co1 fs -> WireCtor (Either co1 co2) fs
leftWireCtor WireCtor {wcName = n, wcSchema = schema, wcMatch = m, wcBuild = b} =
  trustedWireCtorInternal
    constructorEvidence
    n
    (prefixWireSchemaLeft schema)
    ( \case
        Left c1 -> m c1
        Right _ -> Nothing
    )
    (Left . b)

-- | Lift a 'WireCtor' from the right arm of an 'Either' output
-- alphabet. Symmetric to 'leftWireCtor', including its preserve-or-drop schema
-- rule.
rightWireCtor :: WireCtor co2 fs -> WireCtor (Either co1 co2) fs
rightWireCtor WireCtor {wcName = n, wcSchema = schema, wcMatch = m, wcBuild = b} =
  trustedWireCtorInternal
    constructorEvidence
    n
    (prefixWireSchemaRight schema)
    ( \case
        Left _ -> Nothing
        Right c2 -> m c2
    )
    (Right . b)

-- | Lift a 'Term' from the left side's input alphabet to
-- @Either ci1 ci2@. Walks the AST and adjusts every 'TInpCtorField'
-- to read through 'leftInCtor'. Literals and 'TReg' don't depend on
-- @ci@ and pass through unchanged.
liftLTermAlt ::
  forall rs ci1 ci2 ifs r.
  Term rs ci1 ifs r -> Term rs (Either ci1 ci2) ifs r
liftLTermAlt (TLit r) = TLit r
liftLTermAlt (TOpaqueLit r) = TOpaqueLit r
liftLTermAlt (TReg ix) = TReg ix
liftLTermAlt (TInpCtorField ic ix) = TInpCtorField (leftInCtor ic) ix
liftLTermAlt (TApp1 f t) = TApp1 f (liftLTermAlt @rs @ci1 @ci2 t)
liftLTermAlt (TArith op a b) =
  TArith op (liftLTermAlt @rs @ci1 @ci2 a) (liftLTermAlt @rs @ci1 @ci2 b)
liftLTermAlt (TNaturalRead witness t) =
  TNaturalRead witness (liftLTermAlt @rs @ci1 @ci2 t)
liftLTermAlt (TNaturalBuild witness t) =
  TNaturalBuild witness (liftLTermAlt @rs @ci1 @ci2 t)
liftLTermAlt (TApp2 f a b) =
  TApp2 f (liftLTermAlt @rs @ci1 @ci2 a) (liftLTermAlt @rs @ci1 @ci2 b)
liftLTermAlt (TFieldProj witness base) =
  TFieldProj witness $ case base of
    PBReg ix -> PBReg ix
    PBInp ic ix -> PBInp (leftInCtor ic) ix

-- | Lift a 'Term' from the right side's input alphabet to
-- @Either ci1 ci2@. Symmetric to 'liftLTermAlt'.
liftRTermAlt ::
  forall rs ci1 ci2 ifs r.
  Term rs ci2 ifs r -> Term rs (Either ci1 ci2) ifs r
liftRTermAlt (TLit r) = TLit r
liftRTermAlt (TOpaqueLit r) = TOpaqueLit r
liftRTermAlt (TReg ix) = TReg ix
liftRTermAlt (TInpCtorField ic ix) = TInpCtorField (rightInCtor ic) ix
liftRTermAlt (TApp1 f t) = TApp1 f (liftRTermAlt @rs @ci1 @ci2 t)
liftRTermAlt (TArith op a b) =
  TArith op (liftRTermAlt @rs @ci1 @ci2 a) (liftRTermAlt @rs @ci1 @ci2 b)
liftRTermAlt (TNaturalRead witness t) =
  TNaturalRead witness (liftRTermAlt @rs @ci1 @ci2 t)
liftRTermAlt (TNaturalBuild witness t) =
  TNaturalBuild witness (liftRTermAlt @rs @ci1 @ci2 t)
liftRTermAlt (TApp2 f a b) =
  TApp2 f (liftRTermAlt @rs @ci1 @ci2 a) (liftRTermAlt @rs @ci1 @ci2 b)
liftRTermAlt (TFieldProj witness base) =
  TFieldProj witness $ case base of
    PBReg ix -> PBReg ix
    PBInp ic ix -> PBInp (rightInCtor ic) ix

-- | Lift an 'HsPred' from the left side's input alphabet to
-- @Either ci1 ci2@. Walks the AST and recurses through every
-- 'Term' via 'liftLTermAlt'.
liftLPredAlt ::
  forall rs ci1 ci2.
  HsPred rs ci1 -> HsPred rs (Either ci1 ci2)
liftLPredAlt PTop = PTop
liftLPredAlt PBot = PBot
liftLPredAlt (PAnd p q) =
  PAnd
    (liftLPredAlt @rs @ci1 @ci2 p)
    (liftLPredAlt @rs @ci1 @ci2 q)
liftLPredAlt (POr p q) =
  POr
    (liftLPredAlt @rs @ci1 @ci2 p)
    (liftLPredAlt @rs @ci1 @ci2 q)
liftLPredAlt (PNot p) = PNot (liftLPredAlt @rs @ci1 @ci2 p)
liftLPredAlt (PEq a b) =
  PEq
    (liftLTermAlt @rs @ci1 @ci2 a)
    (liftLTermAlt @rs @ci1 @ci2 b)
liftLPredAlt (PInCtor ic) = PInCtor (leftInCtor ic)
liftLPredAlt PLeftArm = PInCtor (liftedArmInCtor "left" (\case Left value -> Just value; Right _ -> Nothing) True)
liftLPredAlt PRightArm = PInCtor (liftedArmInCtor "left" (\case Left value -> Just value; Right _ -> Nothing) False)
liftLPredAlt (PCmp op a b) =
  PCmp
    op
    (liftLTermAlt @rs @ci1 @ci2 a)
    (liftLTermAlt @rs @ci1 @ci2 b)

-- | Lift an 'HsPred' from the right side's input alphabet to
-- @Either ci1 ci2@. Symmetric to 'liftLPredAlt'.
liftRPredAlt ::
  forall rs ci1 ci2.
  HsPred rs ci2 -> HsPred rs (Either ci1 ci2)
liftRPredAlt PTop = PTop
liftRPredAlt PBot = PBot
liftRPredAlt (PAnd p q) =
  PAnd
    (liftRPredAlt @rs @ci1 @ci2 p)
    (liftRPredAlt @rs @ci1 @ci2 q)
liftRPredAlt (POr p q) =
  POr
    (liftRPredAlt @rs @ci1 @ci2 p)
    (liftRPredAlt @rs @ci1 @ci2 q)
liftRPredAlt (PNot p) = PNot (liftRPredAlt @rs @ci1 @ci2 p)
liftRPredAlt (PEq a b) =
  PEq
    (liftRTermAlt @rs @ci1 @ci2 a)
    (liftRTermAlt @rs @ci1 @ci2 b)
liftRPredAlt (PInCtor ic) = PInCtor (rightInCtor ic)
liftRPredAlt PLeftArm = PInCtor (liftedArmInCtor "right" (\case Left _ -> Nothing; Right value -> Just value) True)
liftRPredAlt PRightArm = PInCtor (liftedArmInCtor "right" (\case Left _ -> Nothing; Right value -> Just value) False)
liftRPredAlt (PCmp op a b) =
  PCmp
    op
    (liftRTermAlt @rs @ci1 @ci2 a)
    (liftRTermAlt @rs @ci1 @ci2 b)

liftedArmInCtor ::
  String ->
  (outer -> Maybe (Either inner1 inner2)) ->
  Bool ->
  InCtor outer '[]
liftedArmInCtor outerName project wantLeft =
  unavailableInCtor
    ("keiki#" <> outerName <> "#" <> (if wantLeft then "leftArm#lmapped" else "rightArm#lmapped"))
    ( \outer -> case project outer of
        Just (Left _) | wantLeft -> Just RNil
        Just (Right _) | not wantLeft -> Just RNil
        _ -> Nothing
    )
    (\_ -> error "Keiki.Composition: nested lifted arm predicates cannot rebuild inputs")

-- | Lift an 'Update' from the left side's input alphabet to
-- @Either ci1 ci2@. The slot-name index @w@ is preserved; only the
-- right-hand-side 'Term's are walked.
liftLUpdateAlt ::
  forall rs w ci1 ci2.
  Update rs w ci1 -> Update rs w (Either ci1 ci2)
liftLUpdateAlt UKeep = UKeep
liftLUpdateAlt (USet ix t) = USet ix (liftLTermAlt @rs @ci1 @ci2 t)
liftLUpdateAlt (UCombine a b) = UCombine (liftLUpdateAlt a) (liftLUpdateAlt b)

-- | Lift an 'Update' from the right side's input alphabet to
-- @Either ci1 ci2@. Symmetric to 'liftLUpdateAlt'.
liftRUpdateAlt ::
  forall rs w ci1 ci2.
  Update rs w ci2 -> Update rs w (Either ci1 ci2)
liftRUpdateAlt UKeep = UKeep
liftRUpdateAlt (USet ix t) = USet ix (liftRTermAlt @rs @ci1 @ci2 t)
liftRUpdateAlt (UCombine a b) = UCombine (liftRUpdateAlt a) (liftRUpdateAlt b)

-- | Lift an 'OutFields' chain from the left side's input alphabet to
-- @Either ci1 ci2@. Recurses on each 'Term' via 'liftLTermAlt'.
liftLOutFieldsAlt ::
  forall rs ci1 ci2 ifs fs.
  OutFields rs ci1 ifs fs -> OutFields rs (Either ci1 ci2) ifs fs
liftLOutFieldsAlt OFNil = OFNil
liftLOutFieldsAlt (OFCons t rest) =
  OFCons
    (liftLTermAlt @rs @ci1 @ci2 t)
    (liftLOutFieldsAlt @rs @ci1 @ci2 rest)

-- | Lift an 'OutFields' chain from the right side's input alphabet
-- to @Either ci1 ci2@. Symmetric to 'liftLOutFieldsAlt'.
liftROutFieldsAlt ::
  forall rs ci1 ci2 ifs fs.
  OutFields rs ci2 ifs fs -> OutFields rs (Either ci1 ci2) ifs fs
liftROutFieldsAlt OFNil = OFNil
liftROutFieldsAlt (OFCons t rest) =
  OFCons
    (liftRTermAlt @rs @ci1 @ci2 t)
    (liftROutFieldsAlt @rs @ci1 @ci2 rest)

-- | Lift an 'OutTerm' from the left side's alphabets to
-- @Either ci1 ci2@ on the input and @Either co1 co2@ on the output.
-- The 'OPack' is re-tagged: the 'InCtor' becomes 'leftInCtor', the
-- 'WireCtor' becomes 'leftWireCtor', and every 'Term' inside the
-- 'OutFields' is lifted via 'liftLTermAlt'.
liftLOutAlt ::
  forall rs ci1 ci2 co1 co2.
  OutTerm rs ci1 co1 ->
  OutTerm rs (Either ci1 ci2) (Either co1 co2)
liftLOutAlt (OPack ic wc fs) =
  OPack
    (leftInCtor ic)
    (leftWireCtor wc)
    (liftLOutFieldsAlt @rs @ci1 @ci2 fs)

-- | Lift an 'OutTerm' from the right side's alphabets to
-- @Either ci1 ci2@ on the input and @Either co1 co2@ on the output.
-- Symmetric to 'liftLOutAlt'.
liftROutAlt ::
  forall rs ci1 ci2 co1 co2.
  OutTerm rs ci2 co2 ->
  OutTerm rs (Either ci1 ci2) (Either co1 co2)
liftROutAlt (OPack ic wc fs) =
  OPack
    (rightInCtor ic)
    (rightWireCtor wc)
    (liftROutFieldsAlt @rs @ci1 @ci2 fs)

-- * N-ary coproduct injectors (EP-48) ------------------------------------

-- $naryInjectors
--
-- These inject one already-derived event family into a sum of /three/
-- families, represented as the right-nested @'Either' co1 ('Either' co2
-- co3)@ on the output side (and the analogous nest on the input side).
-- They are nothing more than the shipped binary lifts
-- ('leftWireCtor'\/'rightWireCtor', 'leftInCtor'\/'rightInCtor',
-- 'liftLOutAlt'\/'liftROutAlt') composed the right number of times, so
-- no new machinery — and no new @unsafeCoerce@ — is introduced.
--
-- == Beyond three families
--
-- The pattern generalizes to any arity by composing one more @right…@
-- per extra family. For a right-nested sum of @N@ families, family @k@
-- injects via @right…@ applied @k-1@ times then @left…@ once, and the
-- /last/ family @N@ via @right…@ applied @N-1@ times (no trailing
-- @left…@, since the innermost arm is the bare family type). The
-- arity-3 helpers below are the worked common case; for larger @N@,
-- compose 'leftWireCtor'\/'rightWireCtor' (etc.) directly.
--
-- == Name-uniqueness obligation
--
-- 'Keiki.Core.solveOutput' matches input constructors by @icName@
-- /string equality/ (and groups outputs by @wcName@). When several
-- families are summed into one alphabet, their constructor-name strings
-- must be pairwise distinct, or inversion can silently recover the wrong
-- command. The 'Either' wrapper keeps families structurally apart at the
-- match step, but the names are the human-facing contract — keep them
-- unique across summed families.

-- | Inject a family-1 'WireCtor' into a 3-family output sum
-- @'Either' co1 ('Either' co2 co3)@.
wireCtor3At1 :: WireCtor co1 fs -> WireCtor (Either co1 (Either co2 co3)) fs
wireCtor3At1 = leftWireCtor

-- | Inject a family-2 'WireCtor' into a 3-family output sum.
wireCtor3At2 :: WireCtor co2 fs -> WireCtor (Either co1 (Either co2 co3)) fs
wireCtor3At2 = rightWireCtor . leftWireCtor

-- | Inject a family-3 (last) 'WireCtor' into a 3-family output sum.
wireCtor3At3 :: WireCtor co3 fs -> WireCtor (Either co1 (Either co2 co3)) fs
wireCtor3At3 = rightWireCtor . rightWireCtor

-- | Inject a family-1 'InCtor' into a 3-family input sum
-- @'Either' ci1 ('Either' ci2 ci3)@.
inCtor3At1 :: InCtor ci1 ifs -> InCtor (Either ci1 (Either ci2 ci3)) ifs
inCtor3At1 = leftInCtor

-- | Inject a family-2 'InCtor' into a 3-family input sum.
inCtor3At2 :: InCtor ci2 ifs -> InCtor (Either ci1 (Either ci2 ci3)) ifs
inCtor3At2 = rightInCtor . leftInCtor

-- | Inject a family-3 (last) 'InCtor' into a 3-family input sum.
inCtor3At3 :: InCtor ci3 ifs -> InCtor (Either ci1 (Either ci2 ci3)) ifs
inCtor3At3 = rightInCtor . rightInCtor

-- | Re-home a whole family-1 edge output term into the 3-family
-- input/output sums. This is the function that lets an edge authored
-- against family 1 participate in a transducer over the summed alphabet;
-- 'Keiki.Core.solveOutput' inverts the summed event straight back to the
-- (injected) command.
outTerm3At1 ::
  OutTerm rs ci1 co1 ->
  OutTerm rs (Either ci1 (Either ci2 ci3)) (Either co1 (Either co2 co3))
outTerm3At1 = liftLOutAlt

-- | Re-home a whole family-2 edge output term into the 3-family sums.
outTerm3At2 ::
  OutTerm rs ci2 co2 ->
  OutTerm rs (Either ci1 (Either ci2 ci3)) (Either co1 (Either co2 co3))
outTerm3At2 = liftROutAlt . liftLOutAlt

-- | Re-home a whole family-3 (last) edge output term into the 3-family sums.
outTerm3At3 ::
  OutTerm rs ci3 co3 ->
  OutTerm rs (Either ci1 (Either ci2 ci3)) (Either co1 (Either co2 co3))
outTerm3At3 = liftROutAlt . liftROutAlt

-- * Multi-event composition (EP-19 M6) -----------------------------------

-- | A symbolic write performed by an earlier t2 step in a multi-event
-- composition path. The value term has already been substituted into the
-- composite register/input domain. Its input-field schema is existential
-- because updates never expose that schema.
data PendingWrite rs ci where
  PendingWrite ::
    (KnownSymbol s) =>
    IndexN s rs r ->
    Term rs ci ifs r ->
    PendingWrite rs ci

-- | Compare a slot-name-tagged update index with a positional register
-- index. Equal positions refine the stored value types to equality.
matchIndex :: IndexN s rs a -> Index rs b -> Maybe (a :~: b)
matchIndex IZ ZIdx = Just Refl
matchIndex (IS i) (SIdx j) = matchIndex i j
matchIndex _ _ = Nothing

-- | Look up the most recent symbolic write to a register. The environment
-- is newest-first; 'unsafeCoerceTerm' only realigns the existential input
-- field schema, under the same justification used by 'substTerm'.
lookupPending ::
  Index rs r ->
  [PendingWrite rs ci] ->
  Maybe (Term rs ci ifs r)
lookupPending _ [] = Nothing
lookupPending ix (PendingWrite pendingIx pendingTerm : rest) =
  case matchIndex pendingIx ix of
    Just Refl -> Just (unsafeCoerceTerm pendingTerm)
    Nothing -> lookupPending ix rest

-- | Inline earlier t2 writes so a later chain step observes the symbolic
-- register state that sequential execution would have produced.
applyEnvTerm ::
  [PendingWrite rs ci] ->
  Term rs ci ifs r ->
  Term rs ci ifs r
applyEnvTerm _ (TLit r) = TLit r
applyEnvTerm _ (TOpaqueLit r) = TOpaqueLit r
applyEnvTerm env (TReg ix) = maybe (TReg ix) id (lookupPending ix env)
applyEnvTerm _ (TInpCtorField ic ix) = TInpCtorField ic ix
applyEnvTerm env (TApp1 f term) = TApp1 f (applyEnvTerm env term)
applyEnvTerm env (TArith op a b) =
  TArith op (applyEnvTerm env a) (applyEnvTerm env b)
applyEnvTerm env (TApp2 f a b) =
  TApp2 f (applyEnvTerm env a) (applyEnvTerm env b)
applyEnvTerm env original@(TFieldProj witness (PBReg ix)) =
  maybe original (projectThroughTerm witness) (lookupPending ix env)
applyEnvTerm _ (TFieldProj witness (PBInp ic ix)) =
  TFieldProj witness (PBInp ic ix)
applyEnvTerm env (TNaturalRead witness term) =
  TNaturalRead witness (applyEnvTerm env term)
applyEnvTerm env (TNaturalBuild witness term) =
  TNaturalBuild witness (applyEnvTerm env term)

applyEnvPred ::
  [PendingWrite rs ci] ->
  HsPred rs ci ->
  HsPred rs ci
applyEnvPred _ PTop = PTop
applyEnvPred _ PBot = PBot
applyEnvPred env (PAnd a b) = PAnd (applyEnvPred env a) (applyEnvPred env b)
applyEnvPred env (POr a b) = POr (applyEnvPred env a) (applyEnvPred env b)
applyEnvPred env (PNot pred') = PNot (applyEnvPred env pred')
applyEnvPred env (PEq a b) = PEq (applyEnvTerm env a) (applyEnvTerm env b)
applyEnvPred env (PCmp op a b) =
  PCmp op (applyEnvTerm env a) (applyEnvTerm env b)
applyEnvPred _ (PInCtor ic) = PInCtor ic
applyEnvPred _ PLeftArm = PLeftArm
applyEnvPred _ PRightArm = PRightArm

applyEnvUpdate ::
  [PendingWrite rs ci] ->
  Update rs w ci ->
  Update rs w ci
applyEnvUpdate _ UKeep = UKeep
applyEnvUpdate env (USet ix term) = USet ix (applyEnvTerm env term)
applyEnvUpdate env (UCombine a b) =
  UCombine (applyEnvUpdate env a) (applyEnvUpdate env b)

applyEnvOutFields ::
  [PendingWrite rs ci] ->
  OutFields rs ci ifs fs ->
  OutFields rs ci ifs fs
applyEnvOutFields _ OFNil = OFNil
applyEnvOutFields env (OFCons term rest) =
  OFCons (applyEnvTerm env term) (applyEnvOutFields env rest)

applyEnvOut ::
  [PendingWrite rs ci] ->
  OutTerm rs ci co ->
  OutTerm rs ci co
applyEnvOut env (OPack ic wc fields) =
  OPack ic wc (applyEnvOutFields env fields)

-- | Collect one t2 step's writes newest-first. The right half is collected
-- before the left so an internal raw 'UCombine' that repeats a slot matches
-- 'runUpdate''s rightmost-write-wins application order.
pendingWrites :: Update rs w ci -> [PendingWrite rs ci]
pendingWrites UKeep = []
pendingWrites (USet ix term) = [PendingWrite ix term]
pendingWrites (UCombine a b) = pendingWrites b ++ pendingWrites a

-- | An in-progress t2-edge path through a multi-event 'compose'
-- expansion. Carries the accumulated guard (the lifted @e1@-guard
-- conjoined with each consumed t2-edge's substituted guard), the
-- chained update, the concatenation of t2-edge outputs (each
-- substituted against the corresponding mid-symbol), and the t2-
-- state after consuming all mid-symbols processed so far.
--
-- The existential @w@ closes over the chained 'Update''s slot-set
-- index — each step extends the chain via 'UCombine', so the
-- effective @w@ grows but is hidden from the surrounding code.
data PartialPath rs1 rs2 ci1 co s2
  = forall w.
    PartialPath
      !(HsPred (Append rs1 rs2) ci1) -- accumulated guard
      !(Update (Append rs1 rs2) w ci1) -- chained update (existential w)
      ![OutTerm (Append rs1 rs2) ci1 co] -- accumulated outputs in order
      ![PendingWrite (Append rs1 rs2) ci1] -- earlier t2 writes, newest first
      !s2 -- t2-state after consuming so far
      !EdgeMode -- accumulated mode: 'Live' iff every component edge is

-- * compose ----------------------------------------------------------------

-- | A conservative structural fact discovered at a composition boundary.
-- Constructor names in these warnings are diagnostic only: substitution and
-- guard discharge require typed input-to-wire schema alignment. Its reachability scan
-- is conservative, so exotic Boolean guards can produce warnings on a
-- semantically unreachable path or hide an expectation the structural walker
-- cannot expose. Every warning is a reviewable structural fact, but an empty
-- result is not a proof about arbitrary opaque guard logic.
data ComposeAlignmentWarning s1 s2
  = UnconsumedWireOutput
      { cawT1Edge :: EdgeRef s1,
        cawWireName :: String,
        cawT2Vertex :: s2
      }
  | UnmatchedInCtorExpectation
      { cawT2Edge :: EdgeRef s2,
        cawInCtorName :: String,
        cawT1Vertex :: s1
      }
  | FieldArityMismatch
      { cawT1EdgeA :: EdgeRef s1,
        cawT2EdgeA :: EdgeRef s2,
        cawSharedName :: String,
        cawReadPosition :: Int,
        cawAvailableFields :: Int
      }
  | StructurallyDifferentInputWire
      { cawStructuralT1Edge :: EdgeRef s1,
        cawStructuralT2Edge :: EdgeRef s2,
        cawStructuralWireName :: String,
        cawStructuralInCtorName :: String
      }
  | UnwitnessedInputWireAlignment
      { cawUnwitnessedT1Edge :: EdgeRef s1,
        cawUnwitnessedT2Edge :: EdgeRef s2,
        cawUnwitnessedWireName :: String,
        cawUnwitnessedInCtorName :: String
      }
  | PoisonedNameInComposition
      { cawName :: String,
        cawSide :: String
      }
  | NonStructuralProjectionBoundary
      { cawProjectionT1Edge :: EdgeRef s1,
        cawProjectionT2Edge :: EdgeRef s2,
        cawProjectionPath :: String,
        cawProjectionShape :: String,
        cawProjectionReason :: String
      }
  deriving stock (Eq, Show)

data EmittedName s = EmittedName
  { emittedEdge :: EdgeRef s,
    emittedName :: String,
    emittedArity :: Int
  }

data ExpectedName s = ExpectedName
  { expectedEdge :: EdgeRef s,
    expectedName :: String,
    expectedPosition :: Maybe Int
  }

data EmittedConstructor carrier s where
  EmittedConstructor :: EdgeRef s -> WireCtor carrier fields -> EmittedConstructor carrier s

data ExpectedConstructor carrier s where
  ExpectedConstructor :: EdgeRef s -> InCtor carrier fields -> ExpectedConstructor carrier s

outFieldsLength :: OutFields rs ci ifs fs -> Int
outFieldsLength OFNil = 0
outFieldsLength (OFCons _ rest) = 1 + outFieldsLength rest

edgeEmittedNames :: s -> Int -> Edge p rs ci co s -> [EmittedName s]
edgeEmittedNames source edgeIx edge =
  [ EmittedName
      { emittedEdge = EdgeRef source edgeIx,
        emittedName = wcName wc,
        emittedArity = outFieldsLength fields
      }
  | OPack _ wc fields <- output edge
  ]

edgeEmittedConstructors ::
  s ->
  Int ->
  Edge p rs ci carrier s ->
  [EmittedConstructor carrier s]
edgeEmittedConstructors source edgeIx edge =
  [ EmittedConstructor (EdgeRef source edgeIx) wireCtor
  | OPack _ wireCtor _ <- output edge
  ]

termExpectedReads :: Term rs ci ifs r -> [(String, Int)]
termExpectedReads (TLit _) = []
termExpectedReads (TOpaqueLit _) = []
termExpectedReads (TReg _) = []
termExpectedReads (TInpCtorField ic ix) = [(icName ic, indexInt ix)]
termExpectedReads (TApp1 _ term) = termExpectedReads term
termExpectedReads (TApp2 _ a b) = termExpectedReads a ++ termExpectedReads b
termExpectedReads (TArith _ a b) = termExpectedReads a ++ termExpectedReads b
termExpectedReads (TFieldProj _ (PBReg _)) = []
termExpectedReads (TFieldProj _ (PBInp ic ix)) =
  [(icName ic, indexPosition ix)]
termExpectedReads (TNaturalRead _ term) = termExpectedReads term
termExpectedReads (TNaturalBuild _ term) = termExpectedReads term

termExpectedConstructors :: Term rs ci ifs result -> [SomeInCtor ci]
termExpectedConstructors (TLit _) = []
termExpectedConstructors (TOpaqueLit _) = []
termExpectedConstructors (TReg _) = []
termExpectedConstructors (TInpCtorField inputCtor _) = [SomeInCtor inputCtor]
termExpectedConstructors (TApp1 _ term) = termExpectedConstructors term
termExpectedConstructors (TApp2 _ left right) =
  termExpectedConstructors left ++ termExpectedConstructors right
termExpectedConstructors (TArith _ left right) =
  termExpectedConstructors left ++ termExpectedConstructors right
termExpectedConstructors (TFieldProj _ (PBReg _)) = []
termExpectedConstructors (TFieldProj _ (PBInp inputCtor _)) = [SomeInCtor inputCtor]
termExpectedConstructors (TNaturalRead _ term) = termExpectedConstructors term
termExpectedConstructors (TNaturalBuild _ term) = termExpectedConstructors term

data SomeInCtor ci where
  SomeInCtor :: InCtor ci fields -> SomeInCtor ci

predCtorAtoms :: HsPred rs ci -> [String]
predCtorAtoms PTop = []
predCtorAtoms PBot = []
predCtorAtoms (PAnd a b) = predCtorAtoms a ++ predCtorAtoms b
predCtorAtoms (POr a b) = predCtorAtoms a ++ predCtorAtoms b
predCtorAtoms (PNot pred') = predCtorAtoms pred'
predCtorAtoms (PEq _ _) = []
predCtorAtoms (PInCtor ic) = [icName ic]
predCtorAtoms PLeftArm = []
predCtorAtoms PRightArm = []
predCtorAtoms (PCmp _ _ _) = []

predExpectedReads :: HsPred rs ci -> [(String, Int)]
predExpectedReads PTop = []
predExpectedReads PBot = []
predExpectedReads (PAnd a b) = predExpectedReads a ++ predExpectedReads b
predExpectedReads (POr a b) = predExpectedReads a ++ predExpectedReads b
predExpectedReads (PNot pred') = predExpectedReads pred'
predExpectedReads (PEq a b) = termExpectedReads a ++ termExpectedReads b
predExpectedReads (PInCtor _) = []
predExpectedReads PLeftArm = []
predExpectedReads PRightArm = []
predExpectedReads (PCmp _ a b) = termExpectedReads a ++ termExpectedReads b

predExpectedConstructors :: HsPred rs ci -> [SomeInCtor ci]
predExpectedConstructors PTop = []
predExpectedConstructors PBot = []
predExpectedConstructors (PAnd left right) =
  predExpectedConstructors left ++ predExpectedConstructors right
predExpectedConstructors (POr left right) =
  predExpectedConstructors left ++ predExpectedConstructors right
predExpectedConstructors (PNot predicate) = predExpectedConstructors predicate
predExpectedConstructors (PEq left right) =
  termExpectedConstructors left ++ termExpectedConstructors right
predExpectedConstructors (PInCtor inputCtor) = [SomeInCtor inputCtor]
predExpectedConstructors PLeftArm = []
predExpectedConstructors PRightArm = []
predExpectedConstructors (PCmp _ left right) =
  termExpectedConstructors left ++ termExpectedConstructors right

updateExpectedReads :: Update rs w ci -> [(String, Int)]
updateExpectedReads UKeep = []
updateExpectedReads (USet _ term) = termExpectedReads term
updateExpectedReads (UCombine a b) = updateExpectedReads a ++ updateExpectedReads b

updateExpectedConstructors :: Update rs writes ci -> [SomeInCtor ci]
updateExpectedConstructors UKeep = []
updateExpectedConstructors (USet _ term) = termExpectedConstructors term
updateExpectedConstructors (UCombine left right) =
  updateExpectedConstructors left ++ updateExpectedConstructors right

outFieldsExpectedReads :: OutFields rs ci ifs fs -> [(String, Int)]
outFieldsExpectedReads OFNil = []
outFieldsExpectedReads (OFCons term rest) =
  termExpectedReads term ++ outFieldsExpectedReads rest

outFieldsExpectedConstructors :: OutFields rs ci ifs fields -> [SomeInCtor ci]
outFieldsExpectedConstructors OFNil = []
outFieldsExpectedConstructors (OFCons term rest) =
  termExpectedConstructors term ++ outFieldsExpectedConstructors rest

outTermExpectedConstructors :: OutTerm rs ci co -> [SomeInCtor ci]
outTermExpectedConstructors (OPack _ _ fields) = outFieldsExpectedConstructors fields

edgeExpectedNames :: s -> Int -> Edge (HsPred rs ci) rs ci co s -> [ExpectedName s]
edgeExpectedNames source edgeIx Edge {guard = edgeGuard, update = edgeUpdate, output = edgeOutput} =
  [ ExpectedName (EdgeRef source edgeIx) name Nothing
  | name <- predCtorAtoms edgeGuard
  ]
    ++ [ ExpectedName (EdgeRef source edgeIx) name (Just position)
       | (name, position) <-
           predExpectedReads edgeGuard
             ++ updateExpectedReads edgeUpdate
             ++ concatMap (\(OPack _ _ fields) -> outFieldsExpectedReads fields) edgeOutput
       ]

edgeExpectedConstructors ::
  s ->
  Int ->
  Edge (HsPred rs ci) rs ci co s ->
  [ExpectedConstructor ci s]
edgeExpectedConstructors source edgeIx Edge {guard = edgeGuard, update = edgeUpdate, output = edgeOutput} =
  [ ExpectedConstructor (EdgeRef source edgeIx) inputCtor
  | SomeInCtor inputCtor <-
      predExpectedConstructors edgeGuard
        ++ updateExpectedConstructors edgeUpdate
        ++ concatMap outTermExpectedConstructors edgeOutput
  ]

edgeConsumesName :: String -> Edge (HsPred rs ci) rs ci co s -> Bool
edgeConsumesName name edge =
  null atoms || name `elem` atoms
  where
    atoms = predCtorAtoms (guard edge)

isPoisonedBoundaryName :: String -> Bool
isPoisonedBoundaryName name =
  "#lmapped" `isInfixOf` name
    || "#rmapped" `isInfixOf` name
    || "_first" `isSuffixOf` name

upstreamProjectionWarnings ::
  forall rs1 rs2 ci1 mid s1 s2.
  (WeakenR rs1) =>
  EdgeRef s1 ->
  EdgeRef s2 ->
  OutTerm rs1 ci1 mid ->
  HsPred rs2 mid ->
  [ComposeAlignmentWarning s1 s2]
upstreamProjectionWarnings edge1Ref edge2Ref midOutput = goPred
  where
    goPred PTop = []
    goPred PBot = []
    goPred (PAnd a b) = goPred a ++ goPred b
    goPred (POr a b) = goPred a ++ goPred b
    goPred (PNot predicate) = goPred predicate
    goPred (PEq a b) = goTerm a ++ goTerm b
    goPred (PInCtor _) = []
    goPred PLeftArm = []
    goPred PRightArm = []
    goPred (PCmp _ a b) = goTerm a ++ goTerm b

    goTerm :: forall ifs r. Term rs2 mid ifs r -> [ComposeAlignmentWarning s1 s2]
    goTerm (TLit _) = []
    goTerm (TOpaqueLit _) = []
    goTerm (TReg _) = []
    goTerm (TInpCtorField _ _) = []
    goTerm (TApp1 _ term) = goTerm term
    goTerm (TApp2 _ a b) = goTerm a ++ goTerm b
    goTerm (TArith _ a b) = goTerm a ++ goTerm b
    goTerm (TNaturalRead _ term) = goTerm term
    goTerm (TNaturalBuild _ term) = goTerm term
    goTerm (TFieldProj _ (PBReg _)) = []
    goTerm
      (TFieldProj (witness :: FieldWitness projection) base@(PBInp ic ix))
        | not (inputCtorAlignsOutTerm ic midOutput) = []
        | otherwise =
            let ownerTerm ::
                  Term
                    (Append rs1 rs2)
                    ci1
                    ifs
                    (FieldOwner projection)
                ownerTerm = substInputField @rs1 @rs2 ic ix midOutput
             in case snd (projectThroughTermWithStatus witness ownerTerm) of
                  ProjectionLowered ->
                    [ NonStructuralProjectionBoundary
                        { cawProjectionT1Edge = edge1Ref,
                          cawProjectionT2Edge = edge2Ref,
                          cawProjectionPath = fieldProjectionPath witness base,
                          cawProjectionShape = fieldShapeId (Proxy @projection),
                          cawProjectionReason = "upstream computed output"
                        }
                    ]
                  ProjectionPreserved -> []
                  ProjectionFolded -> []

pendingProjectionWarnings ::
  forall rs ci s1 s2.
  EdgeRef s1 ->
  EdgeRef s2 ->
  [PendingWrite rs ci] ->
  HsPred rs ci ->
  [ComposeAlignmentWarning s1 s2]
pendingProjectionWarnings edge1Ref edge2Ref env = goPred
  where
    goPred PTop = []
    goPred PBot = []
    goPred (PAnd a b) = goPred a ++ goPred b
    goPred (POr a b) = goPred a ++ goPred b
    goPred (PNot predicate) = goPred predicate
    goPred (PEq a b) = goTerm a ++ goTerm b
    goPred (PInCtor _) = []
    goPred PLeftArm = []
    goPred PRightArm = []
    goPred (PCmp _ a b) = goTerm a ++ goTerm b

    goTerm :: forall ifs r. Term rs ci ifs r -> [ComposeAlignmentWarning s1 s2]
    goTerm (TLit _) = []
    goTerm (TOpaqueLit _) = []
    goTerm (TReg _) = []
    goTerm (TInpCtorField _ _) = []
    goTerm (TApp1 _ term) = goTerm term
    goTerm (TApp2 _ a b) = goTerm a ++ goTerm b
    goTerm (TArith _ a b) = goTerm a ++ goTerm b
    goTerm (TNaturalRead _ term) = goTerm term
    goTerm (TNaturalBuild _ term) = goTerm term
    goTerm (TFieldProj _ (PBInp _ _)) = []
    goTerm
      (TFieldProj (witness :: FieldWitness projection) base@(PBReg ix)) =
        case lookupPending ix env of
          Nothing -> []
          Just ownerTerm ->
            case snd (projectThroughTermWithStatus witness ownerTerm) of
              ProjectionLowered ->
                [ NonStructuralProjectionBoundary
                    { cawProjectionT1Edge = edge1Ref,
                      cawProjectionT2Edge = edge2Ref,
                      cawProjectionPath = fieldProjectionPath witness base,
                      cawProjectionShape = fieldShapeId (Proxy @projection),
                      cawProjectionReason = "pending write"
                    }
                ]
              ProjectionPreserved -> []
              ProjectionFolded -> []

-- | Check constructor-name and field-position alignment before building a
-- composite. Reachable vertex pairs are expanded from the two initial
-- vertices; multi-event outputs advance the downstream machine one symbol
-- at a time, matching 'compose''s path expansion conservatively.
checkComposeAlignment ::
  forall rs1 rs2 s1 s2 ci1 mid co.
  ( WeakenR rs1,
    Bounded s1,
    Enum s1,
    Ord s1,
    Bounded s2,
    Enum s2,
    Ord s2
  ) =>
  SymTransducer (HsPred rs1 ci1) rs1 s1 ci1 mid ->
  SymTransducer (HsPred rs2 mid) rs2 s2 mid co ->
  [ComposeAlignmentWarning s1 s2]
checkComposeAlignment t1 t2 = nub (concatMap warningsAt reachablePairs)
  where
    reachablePairs = Set.toList (walk Set.empty [(initial t1, initial t2)])

    walk seen [] = seen
    walk seen (pair : rest)
      | pair `Set.member` seen = walk seen rest
      | otherwise =
          walk (Set.insert pair seen) (successors pair ++ rest)

    successors (v1, v2) =
      [ (target edge1, v2')
      | edge1 <- edgesOut t1 v1,
        v2' <- case output edge1 of
          [] -> [v2]
          mids -> advance v2 mids
      ]

    advance vertex [] = [vertex]
    advance vertex (OPack _ wc _ : rest) =
      [ end
      | edge2 <- edgesOut t2 vertex,
        edgeConsumesName (wcName wc) edge2,
        end <- advance (target edge2) rest
      ]

    warningsAt (v1, v2) =
      unconsumed ++ unmatched ++ arity ++ structural ++ poison ++ projection
      where
        t1Edges = zip [0 ..] (edgesOut t1 v1)
        t2Edges = zip [0 ..] (edgesOut t2 v2)
        emissions = concatMap (uncurry (edgeEmittedNames v1)) t1Edges
        expectations = concatMap (uncurry (edgeExpectedNames v2)) t2Edges
        emittedConstructors =
          concatMap (uncurry (edgeEmittedConstructors v1)) t1Edges
        expectedConstructors =
          concatMap (uncurry (edgeExpectedConstructors v2)) t2Edges
        emittedNames = map emittedName emissions
        expectedNames = map expectedName expectations

        unconsumed =
          [ UnconsumedWireOutput (emittedEdge emission) (emittedName emission) v2
          | emission <- emissions,
            not (any (edgeConsumesName (emittedName emission) . snd) t2Edges)
          ]

        unmatched =
          [ UnmatchedInCtorExpectation (expectedEdge expectation) name v1
          | expectation <- expectations,
            let name = expectedName expectation,
            name `notElem` emittedNames
          ]

        arity =
          [ FieldArityMismatch
              (emittedEdge emission)
              (expectedEdge expectation)
              name
              position
              (emittedArity emission)
          | emission <- emissions,
            expectation <- expectations,
            let name = expectedName expectation,
            emittedName emission == name,
            Just position <- [expectedPosition expectation],
            position >= emittedArity emission
          ]

        structural =
          concat
            [ case compareInCtorWireSchemas inputCtor.icSchema wireCtor.wcSchema of
                InWireSchemasEqual _ -> []
                InWireSchemasDifferent ->
                  [ StructurallyDifferentInputWire
                      emittedRef
                      expectedRef
                      (wcName wireCtor)
                      (icName inputCtor)
                  ]
                InWireSchemasUnwitnessed ->
                  [ UnwitnessedInputWireAlignment
                      emittedRef
                      expectedRef
                      (wcName wireCtor)
                      (icName inputCtor)
                  ]
            | EmittedConstructor emittedRef wireCtor <- emittedConstructors,
              ExpectedConstructor expectedRef inputCtor <- expectedConstructors,
              wcName wireCtor == icName inputCtor
            ]

        poison =
          [ PoisonedNameInComposition name side
          | (name, side) <-
              [(name, "upstream output") | name <- emittedNames]
                ++ [(name, "downstream input") | name <- expectedNames],
            isPoisonedBoundaryName name
          ]

        projection = concatMap projectionForEdge t1Edges

        projectionForEdge (edgeIx, edge1) =
          let edge1Ref = EdgeRef v1 edgeIx
           in case output edge1 of
                [] -> []
                [midOutput] ->
                  concat
                    [ upstreamProjectionWarnings
                        edge1Ref
                        (EdgeRef v2 edge2Ix)
                        midOutput
                        (guard edge2)
                    | (edge2Ix, edge2) <- t2Edges
                    ]
                midOutputs ->
                  projectionPathWarnings edge1Ref midOutputs [] v2

        projectionPathWarnings _ [] _ _ = []
        projectionPathWarnings edge1Ref (midOutput : rest) env vertex =
          concat
            [ case edge2 of
                Edge {update = edge2Update} ->
                  let edge2Ref = EdgeRef vertex edge2Ix
                      substitutedGuard = substPred @rs1 @rs2 (guard edge2) midOutput
                      upstreamWarnings =
                        upstreamProjectionWarnings
                          edge1Ref
                          edge2Ref
                          midOutput
                          (guard edge2)
                      pendingWarnings =
                        pendingProjectionWarnings edge1Ref edge2Ref env substitutedGuard
                      stepUpdate =
                        applyEnvUpdate
                          env
                          (substUpdate @rs1 @rs2 edge2Update midOutput)
                      nextEnv = pendingWrites stepUpdate ++ env
                   in upstreamWarnings
                        ++ pendingWarnings
                        ++ projectionPathWarnings edge1Ref rest nextEnv (target edge2)
            | (edge2Ix, edge2) <- zip [0 ..] (edgesOut t2 vertex)
            ]

-- | Checked entry point for validated aggregate pipelines. In addition to
-- name/arity and projection diagnostics, this requires every reachable mid-side
-- constructor use to have trusted, equal input-to-wire schemas. A diagnostic
-- name collision cannot authorize substitution. The unchecked 'compose'
-- primitive remains available for internal/experimental use, but a mismatched
-- or unwitnessed field read becomes a loud poison term if demanded.
composeChecked ::
  forall rs1 rs2 s1 s2 ci1 mid co.
  ( WeakenR rs1,
    Disjoint (Names rs1) (Names rs2),
    Bounded s1,
    Enum s1,
    Ord s1,
    Bounded s2,
    Enum s2,
    Ord s2
  ) =>
  SymTransducer (HsPred rs1 ci1) rs1 s1 ci1 mid ->
  SymTransducer (HsPred rs2 mid) rs2 s2 mid co ->
  Either
    [ComposeAlignmentWarning s1 s2]
    ( SymTransducer
        (HsPred (Append rs1 rs2) ci1)
        (Append rs1 rs2)
        (Composite s1 s2)
        ci1
        co
    )
composeChecked t1 t2 = case checkComposeAlignment t1 t2 of
  [] -> Right (compose t1 t2)
  warnings -> Left warnings

-- | Sequential composition of two 'SymTransducer's. The composite
-- consumes t1's input alphabet and produces t2's output alphabet,
-- threading t1's events through t2 transparently.
--
-- Semantics (see the design note for the full case analysis):
--
--   * For each ε-edge of t1 from @s1@: one composite edge that
--     advances @s1@ and leaves @s2@ unchanged.
--   * For each non-ε edge of t1 from @s1@, paired with each edge of
--     t2 from @s2@: one composite edge whose guard / update /
--     output are t2's structurally substituted against t1's edge
--     output, conjoined with t1's lifted guard / update.
--   * For a multi-event t1 edge, every t2 path is expanded in event
--     order. Earlier t2 writes are substituted into later guards,
--     updates, and outputs, so the collapsed edge observes the same
--     register snapshots as sequential t2 stepping.
--   * All writes in the final edge evaluate their right-hand sides
--     against the edge-entry snapshot; internal repeated writes are
--     applied left-to-right, making the last chain step win.
--   * A constructor-mismatched comparison leaf is unsatisfiable
--     regardless of Boolean operand order. Other mismatched term
--     positions remain structurally inert and fail only if evaluated.
--
-- The composite preserves the keiki guarantees:
--   * Mechanical inversion: 'solveOutput' on the composite
--     'OPack' walks t2's wire form back through t1's structural
--     reads, recovering @ci1@.
--   * Hidden-input check: 'checkHiddenInputs' surfaces
--     transitively-hidden fields (a field of @ci1@ that t1 keeps
--     in @mid@ but t2 drops on the wire is flagged at the
--     composite level).
--   * Symbolic single-valuedness: the composite is single-valued
--     when t1 and t2 are individually single-valued; the
--     substitution is a syntactic rewrite that preserves
--     unsatisfiability.
--
-- See the design note for the proofs / case analyses.
compose ::
  forall rs1 rs2 s1 s2 ci1 mid co.
  ( WeakenR rs1,
    Disjoint (Names rs1) (Names rs2)
  ) =>
  SymTransducer (HsPred rs1 ci1) rs1 s1 ci1 mid ->
  SymTransducer (HsPred rs2 mid) rs2 s2 mid co ->
  SymTransducer
    (HsPred (Append rs1 rs2) ci1)
    (Append rs1 rs2)
    (Composite s1 s2)
    ci1
    co
compose t1 t2 =
  SymTransducer
    { edgesOut = composedEdges,
      initial = Composite (initial t1) (initial t2),
      initialRegs = appendRegFile (initialRegs t1) (initialRegs t2),
      isFinal = \(Composite a b) -> isFinal t1 a && isFinal t2 b
    }
  where
    composedEdges ::
      Composite s1 s2 ->
      [ Edge
          (HsPred (Append rs1 rs2) ci1)
          (Append rs1 rs2)
          ci1
          co
          (Composite s1 s2)
      ]
    composedEdges (Composite s1 s2) =
      concatMap (composeEdge s1 s2) (edgesOut t1 s1)

    composeEdge ::
      s1 ->
      s2 ->
      Edge (HsPred rs1 ci1) rs1 ci1 mid s1 ->
      [ Edge
          (HsPred (Append rs1 rs2) ci1)
          (Append rs1 rs2)
          ci1
          co
          (Composite s1 s2)
      ]
    composeEdge _s1Source s2 e1 = case output e1 of
      [] -> [epsilonEdge e1 s2]
      [o1] -> map (productEdge e1 o1) (edgesOut t2 s2)
      mids ->
        -- EP-19 M6 library-side chain expansion: walk t2 through the
        -- N mid-symbols of e1's output list, gathering all paths
        -- (cartesian product of t2 edges per intermediate state).
        -- Each completed path becomes one length-N composite edge.
        -- See docs/research/gsm-widening-design.md §5.
        map (finalizePath e1) (expandPaths mids (initialPath e1 s2))

    epsilonEdge ::
      Edge (HsPred rs1 ci1) rs1 ci1 mid s1 ->
      s2 ->
      Edge
        (HsPred (Append rs1 rs2) ci1)
        (Append rs1 rs2)
        ci1
        co
        (Composite s1 s2)
    epsilonEdge e1 s2 = case e1 of
      Edge {update = u1} ->
        Edge
          { guard = weakenLPred @rs1 @rs2 (guard e1),
            update = weakenLUpdate @rs1 @rs2 u1,
            output = [],
            target = Composite (target e1) s2,
            mode = mode e1
          }

    productEdge ::
      Edge (HsPred rs1 ci1) rs1 ci1 mid s1 ->
      OutTerm rs1 ci1 mid ->
      Edge (HsPred rs2 mid) rs2 mid co s2 ->
      Edge
        (HsPred (Append rs1 rs2) ci1)
        (Append rs1 rs2)
        ci1
        co
        (Composite s1 s2)
    productEdge e1 o1 e2 = case (e1, e2) of
      -- Pattern-match brings each Edge's existential @w1@ / @w2@ into
      -- scope so that 'weakenLUpdate' / 'substUpdate' can pin their
      -- result types to the inputs' indices. The composite @w@
      -- becomes 'Concat w1 w2'; we use the raw 'UCombine' constructor
      -- (no 'Disjoint' constraint) because the structural
      -- disjointness here — left writes only into the rs1 prefix,
      -- right writes only into the rs2 suffix — cannot be promoted
      -- to a type-level constraint without carrying a @Subset w
      -- (Names rs)@ witness through 'Edge'\'s existential and a
      -- hand-written lemma function. External aggregate authors
      -- still get the static 'Disjoint' check via 'combine'; this
      -- internal call site is the documented exception. See EP-18's
      -- Decision Log entry dated 2026-05-02.
      (Edge {update = u1}, Edge {update = u2}) ->
        Edge
          { guard =
              PAnd
                (weakenLPred @rs1 @rs2 (guard e1))
                (substPred @rs1 @rs2 (guard e2) o1),
            update =
              UCombine
                (weakenLUpdate @rs1 @rs2 u1)
                (substUpdate @rs1 @rs2 u2 o1),
            output = map (\o2 -> substOut @rs1 @rs2 o2 o1) (output e2),
            target = Composite (target e1) (target e2),
            mode = mode e1 <> mode e2
          }

    -- \| The starting point for EP-19 M6's chain expansion. Carries
    -- t1's edge contribution (lifted guard, lifted update) into the
    -- accumulator; the recursion threads through it without re-
    -- referencing t1.
    initialPath ::
      Edge (HsPred rs1 ci1) rs1 ci1 mid s1 ->
      s2 ->
      PartialPath rs1 rs2 ci1 co s2
    initialPath e1 s2 = case e1 of
      Edge {update = u1} ->
        PartialPath
          (weakenLPred @rs1 @rs2 (guard e1))
          (weakenLUpdate @rs1 @rs2 u1)
          []
          []
          s2
          (mode e1)

    -- \| Enumerate all t2-edge paths that consume the supplied
    -- mid-symbol list in order, starting from the path's current
    -- t2-state. Each completed path's @ppEnd@ is the t2-state after
    -- the final mid-symbol; its @ppOutputs@ is the concatenation of
    -- t2-edge outputs (each substituted against the corresponding
    -- mid-symbol of t1's edge), in declaration order.
    --
    -- The base case (empty mid-symbol list) returns the path as-is —
    -- the recursion has consumed every mid-symbol.
    expandPaths ::
      [OutTerm rs1 ci1 mid] ->
      PartialPath rs1 rs2 ci1 co s2 ->
      [PartialPath rs1 rs2 ci1 co s2]
    expandPaths [] path = [path]
    expandPaths (o : rest) path =
      case path of
        PartialPath g u outs env s2 m ->
          concatMap
            (\e2 -> expandPaths rest (stepPath g u outs env m o s2 e2))
            (edgesOut t2 s2)

    -- \| Extend a path by one t2-edge consuming one mid-symbol.
    -- Pattern-matching @e2@ brings the edge's existential @w2@ into
    -- scope so the @UCombine@ can chain into the accumulator. The
    -- accumulator's existential @w@ comes from 'PartialPath'.
    stepPath ::
      forall w.
      HsPred (Append rs1 rs2) ci1 ->
      Update (Append rs1 rs2) w ci1 ->
      [OutTerm (Append rs1 rs2) ci1 co] ->
      [PendingWrite (Append rs1 rs2) ci1] ->
      EdgeMode ->
      OutTerm rs1 ci1 mid ->
      s2 ->
      Edge (HsPred rs2 mid) rs2 mid co s2 ->
      PartialPath rs1 rs2 ci1 co s2
    stepPath g u outs env m o _s2 e2 = case e2 of
      Edge {update = u2} ->
        let stepGuard =
              applyEnvPred env (substPred @rs1 @rs2 (guard e2) o)
            stepUpdate =
              applyEnvUpdate env (substUpdate @rs1 @rs2 u2 o)
            stepOutputs =
              map
                (applyEnvOut env . (\o2 -> substOut @rs1 @rs2 o2 o))
                (output e2)
            nextEnv = pendingWrites stepUpdate ++ env
         in PartialPath
              (PAnd g stepGuard)
              (UCombine u stepUpdate)
              (outs ++ stepOutputs)
              nextEnv
              (target e2)
              (m <> mode e2)

    -- \| Convert a fully-expanded path to a composite edge by
    -- borrowing t1's @target@ for the composite's target.
    finalizePath ::
      Edge (HsPred rs1 ci1) rs1 ci1 mid s1 ->
      PartialPath rs1 rs2 ci1 co s2 ->
      Edge
        (HsPred (Append rs1 rs2) ci1)
        (Append rs1 rs2)
        ci1
        co
        (Composite s1 s2)
    finalizePath e1 (PartialPath g u outs _env s2End m) =
      Edge
        { guard = g,
          update = u,
          output = outs,
          target = Composite (target e1) s2End,
          mode = m
        }

-- * alternative -----------------------------------------------------------

-- | Disjoint-input dispatch of two 'SymTransducer's. The composite
-- consumes @Either ci1 ci2@ and emits @Either co1 co2@: a @Left ci1@
-- advances @t1@ from its current sub-vertex (leaving t2's
-- sub-vertex unchanged) and emits @Left co1@; a @Right ci2@
-- advances @t2@ from its current sub-vertex (leaving t1's
-- sub-vertex unchanged) and emits @Right co2@. The two
-- sub-aggregates have **independent state** that evolves in
-- parallel as commands arrive for the appropriate arm.
--
-- Semantics:
--
--   * The composite vertex is 'Composite' s1 s2 (the same product
--     vertex 'compose' uses). At each composite vertex
--     @Composite s1 s2@, the outgoing edges are the union of:
--       - t1's edges from @s1@, lifted into the @Either ci1 ci2@
--         input alphabet (gated to fire only on @Left _@) with
--         target @Composite (target e1) s2@;
--       - t2's edges from @s2@, lifted symmetrically with target
--         @Composite s1 (target e2)@.
--   * Initial state is @Composite (initial t1) (initial t2)@.
--   * @isFinal@ requires both sub-aggregates to be final.
--
-- The composite preserves the keiki guarantees:
--
--   * Mechanical inversion: each composite output @OPack (leftInCtor
--     ic) (leftWireCtor wc) of_lifted@ runs the underlying
--     @icMatch@ / @icBuild@ unchanged after stripping the @Left@
--     wrapping; symmetric for @Right@.
--   * Hidden-input check: each side's per-edge check inherits via
--     the lifters (which preserve 'TInpCtorField' slot reads).
--   * Symbolic single-valuedness: every lifted t1 guard is conjoined
--     with 'PLeftArm' and every lifted t2 guard with 'PRightArm'. The
--     concrete and symbolic interpretations make these independent arm
--     predicates disjoint even when the original guard was 'PTop'. Within each arm,
--     single-valuedness reduces to the underlying sub-aggregate's
--     check at the relevant sub-vertex.
--
-- See 'docs/research/composition-combinators-design.md' under
-- "Combinators beyond `compose`" → "`alternative` — admitted" for
-- the full design record (signature, semantics, single-step
-- example, preservation arguments, limitations).
alternative ::
  forall rs1 rs2 s1 s2 ci1 ci2 co1 co2.
  ( WeakenR rs1,
    Disjoint (Names rs1) (Names rs2)
  ) =>
  SymTransducer (HsPred rs1 ci1) rs1 s1 ci1 co1 ->
  SymTransducer (HsPred rs2 ci2) rs2 s2 ci2 co2 ->
  SymTransducer
    (HsPred (Append rs1 rs2) (Either ci1 ci2))
    (Append rs1 rs2)
    (Composite s1 s2)
    (Either ci1 ci2)
    (Either co1 co2)
alternative t1 t2 =
  SymTransducer
    { edgesOut = altEdges,
      initial = Composite (initial t1) (initial t2),
      initialRegs = appendRegFile (initialRegs t1) (initialRegs t2),
      isFinal = \(Composite s1 s2) -> isFinal t1 s1 && isFinal t2 s2
    }
  where
    altEdges ::
      Composite s1 s2 ->
      [ Edge
          (HsPred (Append rs1 rs2) (Either ci1 ci2))
          (Append rs1 rs2)
          (Either ci1 ci2)
          (Either co1 co2)
          (Composite s1 s2)
      ]
    altEdges (Composite s1 s2) =
      map (liftEdgeL s2) (edgesOut t1 s1)
        ++ map (liftEdgeR s1) (edgesOut t2 s2)

    liftEdgeL ::
      s2 ->
      Edge (HsPred rs1 ci1) rs1 ci1 co1 s1 ->
      Edge
        (HsPred (Append rs1 rs2) (Either ci1 ci2))
        (Append rs1 rs2)
        (Either ci1 ci2)
        (Either co1 co2)
        (Composite s1 s2)
    liftEdgeL s2 e1 = case e1 of
      Edge {update = u1} ->
        Edge
          { guard =
              PAnd
                PLeftArm
                ( liftLPredAlt @(Append rs1 rs2) @ci1 @ci2
                    (weakenLPred @rs1 @rs2 (guard e1))
                ),
            update =
              liftLUpdateAlt @(Append rs1 rs2) @_ @ci1 @ci2
                (weakenLUpdate @rs1 @rs2 u1),
            output =
              map
                ( liftLOutAlt @(Append rs1 rs2) @ci1 @ci2 @co1 @co2
                    . weakenLOut @rs1 @rs2
                )
                (output e1),
            target = Composite (target e1) s2,
            mode = mode e1
          }

    liftEdgeR ::
      s1 ->
      Edge (HsPred rs2 ci2) rs2 ci2 co2 s2 ->
      Edge
        (HsPred (Append rs1 rs2) (Either ci1 ci2))
        (Append rs1 rs2)
        (Either ci1 ci2)
        (Either co1 co2)
        (Composite s1 s2)
    liftEdgeR s1 e2 = case e2 of
      Edge {update = u2} ->
        Edge
          { guard =
              PAnd
                PRightArm
                ( liftRPredAlt @(Append rs1 rs2) @ci1 @ci2
                    (weakenRPred @rs1 @rs2 (guard e2))
                ),
            update =
              liftRUpdateAlt @(Append rs1 rs2) @_ @ci1 @ci2
                (weakenRUpdate @rs1 @rs2 u2),
            output =
              map
                ( liftROutAlt @(Append rs1 rs2) @ci1 @ci2 @co1 @co2
                    . weakenROut @rs1 @rs2
                )
                (output e2),
            target = Composite s1 (target e2),
            mode = mode e2
          }

-- * feedback1 ------------------------------------------------------------

-- | Single-step two-copy cascade. It runs one round of an
-- aggregate-shaped transducer ↔ policy reaction: the first copy consumes an
-- external command, the policy observes the aggregate's emitted
-- event and emits a follow-up command, and the aggregate consumes
-- that follow-up. The composite emits the aggregate's *second*
-- event as its output.
--
-- Operationally, @feedback1 t f = compose t (compose f t)@:
--
--   * The inner @compose f t@ chains the policy's output (a
--     command for t) into a second invocation of t.
--   * The outer @compose t _@ feeds t's first event into that
--     inner pipeline.
--
-- This is /not shared-state aggregate feedback/. The composite vertex is
-- @Composite s1 (Composite s2 s1)@ —
-- "outer t state, then (policy state, inner t state)". Even though
-- the inner @s1@ is the same Haskell type as the outer, it occupies
-- a distinct state dimension and (when admitted by the constraints) a
-- distinct register segment. The policy-produced command therefore updates
-- the inner copy, not the aggregate state that handled the external command.
-- The regression in @Keiki.CompositionFeedback1Spec@ distinguishes this from
-- shared feedback with a toggle. Consequently there is deliberately no
-- @feedback1Checked@: alignment cannot make two copies share state.
--
-- 'Keiki.Symbolic.isSingleValuedSym''s per-vertex enumeration walks
-- 'Keiki.Symbolic.isSingleValuedSym''s per-vertex enumeration walks
-- all @|s1| * |s2| * |s1|@ combinations independently.
--
-- Multi-round patterns are expressed by nesting:
--
--     twoRounds = feedback1 (feedback1 t f) f
--
-- This nested form requires both @rs1 ~ '[]@ and @rs2 ~ '[]@: the
-- outer call's slot-disjointness check ranges over the first result's
-- @Append rs1 (Append rs2 rs1)@ register file, so the policy must be
-- stateless as well as the aggregate. A single unnested call only forces
-- @rs1 ~ '[]@.
--
-- The pure-core boundary holds because there is no loop — the
-- cascade runs exactly once per external command.
--
-- == Constraints and limitations
--
-- The constraint @'Disjoint' ('Names' rs1) ('Names' ('Append' rs2 rs1))@
-- is the outer 'compose''s slot-disjointness check applied to
-- @rs1@ versus @Append rs2 rs1@. Since @rs1@ appears on both sides,
-- the constraint is only satisfiable when @rs1 = '[]@ — i.e. when
-- t is **stateless** (its register file is empty). For non-empty
-- @rs1@, the call site fails with a slot-collision @TypeError@.
--
-- This restriction follows from the design's
-- "two-stacked-@compose@" reduction: t appears twice, and keiki's
-- register-file model gives each appearance its own copy of @rs1@.
-- A "shared-state" variant — where the second t reads/writes the
-- first t's registers via a custom edge construction — is
-- documented as a future extension and is not in scope for MP-8.
-- For one call, the "stateless policy" recommendation (single vertex,
-- empty @rs2@) is convention rather than enforced. Nesting the result in
-- another 'feedback1' does enforce empty @rs2@ through the next call's
-- 'Disjoint' constraint, as described above.
--
-- == Future extensions
--
-- A bounded-step variant @feedbackN n t f@ that iterates the
-- cascade @n@ times is documented in
-- 'docs/research/composition-combinators-design.md' but is not
-- shipped here.
--
-- See 'docs/research/composition-combinators-design.md' under
-- "Combinators beyond `compose`" → "`feedback1` — admitted
-- (single-step reduction)" for the full design record.
feedback1 ::
  forall rs1 rs2 s1 s2 ci co.
  ( WeakenR rs1,
    WeakenR rs2,
    Disjoint (Names rs2) (Names rs1),
    Disjoint (Names rs1) (Names (Append rs2 rs1))
  ) =>
  SymTransducer (HsPred rs1 ci) rs1 s1 ci co ->
  SymTransducer (HsPred rs2 co) rs2 s2 co ci ->
  SymTransducer
    (HsPred (Append rs1 (Append rs2 rs1)) ci)
    (Append rs1 (Append rs2 rs1))
    (Composite s1 (Composite s2 s1))
    ci
    co
feedback1 t f = compose t (compose f t)

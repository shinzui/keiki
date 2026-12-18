-- The legacy 'ExtractRegFile' instance below is deliberately an orphan: it
-- models a consumer instance that predates position-aware extraction.
{-# OPTIONS_GHC -Wno-orphans #-}

module Keiki.SymbolicSpec (spec) where

import Control.Monad (forM_)
import Data.Int (Int32, Int64)
import Data.Kind (Type)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (isJust, isNothing)
import Data.Proxy (Proxy (..))
import Data.SBV qualified as SBV
import Data.Text (Text)
import Data.Time (UTCTime)
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Data.Typeable (Typeable)
import Data.Word (Word16, Word32, Word64, Word8)
import GHC.Generics (Generic)
import Keiki.FieldProjSpec qualified as FieldProj
import Keiki.Generics (mkInCtorVia)
import Keiki.Symbolic
import Numeric.Natural (Natural)
import Test.Hspec

-- | A two-constructor input symbol for the 'PInCtor' tests.
data TinyCmd = TinyFoo Int | TinyBar Int deriving (Eq, Show)

data StructuralFooFields = StructuralFooFields
  { structuralFooValue :: Int
  }
  deriving stock (Eq, Show, Generic)

data StructuralBarFields = StructuralBarFields
  { structuralBarValue :: Int
  }
  deriving stock (Eq, Show, Generic)

data StructuralCmd
  = StructuralFoo StructuralFooFields
  | StructuralBar StructuralBarFields
  deriving stock (Eq, Show, Generic)

inCtorStructuralFoo :: InCtor StructuralCmd '[ '("structuralFooValue", Int)]
inCtorStructuralFoo =
  renameInCtor "Same diagnostic name" (mkInCtorVia @"StructuralFoo")

inCtorStructuralBar :: InCtor StructuralCmd '[ '("structuralBarValue", Int)]
inCtorStructuralBar =
  renameInCtor "Same diagnostic name" (mkInCtorVia @"StructuralBar")

instance KnownInCtors StructuralCmd where
  allInCtors =
    [ SomeInCtor inCtorStructuralFoo,
      SomeInCtor inCtorStructuralBar
    ]

data ConstructorIdentityState
  = ConstructorIdentityStart
  | ConstructorIdentityDone
  deriving stock (Bounded, Enum, Eq, Show)

constructorIdentityFixture ::
  InCtor ci leftFields ->
  InCtor ci rightFields ->
  SymTransducer (HsPred '[] ci) '[] ConstructorIdentityState ci ()
constructorIdentityFixture left right =
  SymTransducer
    { edgesOut = \case
        ConstructorIdentityStart ->
          [ Edge (PInCtor left) UKeep [] ConstructorIdentityDone Live,
            Edge (PInCtor right) UKeep [] ConstructorIdentityDone Live
          ]
        ConstructorIdentityDone -> [],
      initial = ConstructorIdentityStart,
      initialRegs = RNil,
      isFinal = (== ConstructorIdentityDone)
    }

data OpaqueCarrier = OpaqueLeft | OpaqueRight deriving (Eq, Show)

-- * Numeric-registry fixtures (EP-41 M1) ---------------------------------

-- | A single-slot register file whose value type is the money/count
-- carrier 'Word64'. Used to prove the EP-41 numeric instances make
-- fixed-width-integer slots solver-visible and witness-extractable.
type AmountRegs = '[ '("amount", Word64)]

-- | A one-constructor (empty-payload) input symbol for the numeric
-- fixture. The 'KnownInCtors' instance lets 'symSatExt' rebuild it.
data AmtCmd = AmtTick deriving (Eq, Show)

inCtorAmtTick :: InCtor AmtCmd '[]
inCtorAmtTick =
  unavailableInCtor "AmtTick" (\case AmtTick -> Just RNil) (\RNil -> AmtTick)

instance KnownInCtors AmtCmd where
  allInCtors = [SomeInCtor inCtorAmtTick]

-- | The 'amount' slot index, named once for reuse.
amountIdx :: Index AmountRegs Word64
amountIdx = ZIdx

-- | A small exact-bit-vector fixture whose overlapping guards are visible only
-- when Word8 arithmetic wraps as it does at runtime.
type ByteRegs = '[ '("byte", Word8)]

byteIdx :: Index ByteRegs Word8
byteIdx = ZIdx

byteWrapGuard, byteHighGuard :: HsPred ByteRegs AmtCmd
byteWrapGuard =
  PCmp
    CmpLe
    (TArith OpAdd (proj byteIdx) (TLit 6))
    (TLit 5)
byteHighGuard = PCmp CmpGe (proj byteIdx) (TLit 250)

byteWrapFixture ::
  SymTransducer
    (HsPred ByteRegs AmtCmd)
    ByteRegs
    Bool
    AmtCmd
    ()
byteWrapFixture =
  SymTransducer
    { edgesOut = \case
        False ->
          [ Edge byteWrapGuard UKeep [] True Live,
            Edge byteHighGuard UKeep [] True Live
          ]
        True -> [],
      initial = False,
      initialRegs = RCons (Proxy @"byte") 0 RNil,
      isFinal = (== True)
    }

-- | A picosecond-time fixture whose guards overlap between two sub-second
-- bounds. Whole-second rounding used to turn this into an empty interval.
type TimeRegs = '[ '("at", UTCTime)]

timeIdx :: Index TimeRegs UTCTime
timeIdx = ZIdx

timeLower, timeUpper, timeWitness :: UTCTime
timeLower = posixSecondsToUTCTime 0.2
timeUpper = posixSecondsToUTCTime 0.9
timeWitness = posixSecondsToUTCTime 0.5

timeAfterGuard, timeBeforeGuard :: HsPred TimeRegs AmtCmd
timeAfterGuard = PCmp CmpGt (proj timeIdx) (TLit timeLower)
timeBeforeGuard = PCmp CmpLt (proj timeIdx) (TLit timeUpper)

timePrecisionFixture ::
  SymTransducer
    (HsPred TimeRegs AmtCmd)
    TimeRegs
    Bool
    AmtCmd
    ()
timePrecisionFixture =
  SymTransducer
    { edgesOut = \case
        False ->
          [ Edge timeAfterGuard UKeep [] True Live,
            Edge timeBeforeGuard UKeep [] True Live
          ]
        True -> [],
      initial = False,
      initialRegs = RCons (Proxy @"at") (posixSecondsToUTCTime 0) RNil,
      isFinal = (== True)
    }

-- | Natural uses an unbounded SMT integer with a non-negative domain
-- constraint. It supports equality and ordering, but intentionally not the
-- generic arithmetic registry because Haskell subtraction throws Underflow
-- when its mathematical result would be negative.
type NaturalRegs = '[ '("count", Natural)]

naturalIdx :: Index NaturalRegs Natural
naturalIdx = ZIdx

-- | A two-edge transducer over a 'Word64' register. Both edges leave
-- the @False@ vertex; the second edge carries a constant 'Word64'
-- equality that is always false (@5 == 6@), so the pair is mutually
-- exclusive /iff/ the solver can see that @5 == 6@ is unsatisfiable
-- over 'Word64'. Before EP-41 added @Sym Word64@, that equality
-- translated to an opaque fresh 'SBool' and the verdict was @False@;
-- after EP-41 it is real SBV integer equality and the verdict is
-- @True@. Each guard reads the register at most once, so the verdict
-- does not depend on the deferred per-slot memoization.
amountFixture ::
  SymTransducer
    (HsPred AmountRegs AmtCmd)
    AmountRegs
    Bool
    AmtCmd
    ()
amountFixture =
  SymTransducer
    { edgesOut = \case
        False ->
          [ Edge
              { guard = PEq (proj amountIdx) (lit (0 :: Word64)),
                update = UKeep,
                output = [],
                target = True,
                mode = Live
              },
            Edge
              { guard = PEq (lit (5 :: Word64)) (lit (6 :: Word64)),
                update = UKeep,
                output = [],
                target = True,
                mode = Live
              }
          ]
        True -> [],
      initial = False,
      initialRegs = RCons (Proxy @"amount") 0 RNil,
      isFinal = (== True)
    }

-- | A two-edge transducer over the 'Word64' @amount@ register whose
-- /both/ guards read the register: @PEq #amount 0@ and @PEq #amount 1@.
-- Single-valuedness forms the conjunction @#amount == 0 ∧ #amount == 1@,
-- which is unsatisfiable only if the two reads of @#amount@ (one per
-- guard) share a single SBV variable. Before EP-42's per-slot
-- memoization the two reads were independent fresh variables, so the
-- conjunction stayed satisfiable and the verdict was @False@; after
-- EP-42 the shared variable makes it a real contradiction and the
-- verdict flips to @True@. Contrast 'amountFixture', whose second guard
-- is a /constant/ contradiction (@5 == 6@) that needs no memoization.
twoReadEdgeFixture ::
  SymTransducer
    (HsPred AmountRegs AmtCmd)
    AmountRegs
    Bool
    AmtCmd
    ()
twoReadEdgeFixture =
  SymTransducer
    { edgesOut = \case
        False ->
          [ Edge
              { guard = PEq (proj amountIdx) (lit (0 :: Word64)),
                update = UKeep,
                output = [],
                target = True,
                mode = Live
              },
            Edge
              { guard = PEq (proj amountIdx) (lit (1 :: Word64)),
                update = UKeep,
                output = [],
                target = True,
                mode = Live
              }
          ]
        True -> [],
      initial = False,
      initialRegs = RCons (Proxy @"amount") 0 RNil,
      isFinal = (== True)
    }

-- * Structural-arithmetic fixtures (EP-43) -------------------------------

-- | A four-slot 'Int' register file for structural-arithmetic proofs:
-- @#a@/@#b@ feed a sum, @#score@/@#req@ feed a multiply-cap.
type ArithRegs = '[ '("a", Int), '("b", Int), '("score", Int), '("req", Int)]

aIdx, bIdx, scoreIdx, reqIdx :: Index ArithRegs Int
aIdx = #a
bIdx = #b
scoreIdx = #score
reqIdx = #req

-- | A one-constructor (empty-payload) input for the arithmetic
-- fixtures. The 'KnownInCtors' instance lets 'symSatExt' rebuild it.
data ArithCmd = ArithTick deriving (Eq, Show)

inCtorArithTick :: InCtor ArithCmd '[]
inCtorArithTick =
  unavailableInCtor "ArithTick" (\case ArithTick -> Just RNil) (\RNil -> ArithTick)

instance KnownInCtors ArithCmd where
  allInCtors = [SomeInCtor inCtorArithTick]

-- | A full 'ArithRegs' register file from four 'Int' values, in slot
-- order @a, b, score, req@. Used by the @evalPred@/@evalTerm@ agreement
-- proof.
arithRegs :: Int -> Int -> Int -> Int -> RegFile ArithRegs
arithRegs a b s r =
  RCons
    (Proxy @"a")
    a
    ( RCons
        (Proxy @"b")
        b
        ( RCons
            (Proxy @"score")
            s
            (RCons (Proxy @"req") r RNil)
        )
    )

inCtorTinyFoo :: InCtor TinyCmd '[ '("a", Int)]
inCtorTinyFoo =
  unavailableInCtor
    "TinyFoo"
    ( \case
        TinyFoo a -> Just (RCons (Proxy @"a") a RNil)
        _ -> Nothing
    )
    (\(RCons _ a RNil) -> TinyFoo a)

inCtorTinyBar :: InCtor TinyCmd '[ '("b", Int)]
inCtorTinyBar =
  unavailableInCtor
    "TinyBar"
    ( \case
        TinyBar b -> Just (RCons (Proxy @"b") b RNil)
        _ -> Nothing
    )
    (\(RCons _ b RNil) -> TinyBar b)

-- * Slot identity fixtures (IR-10) ---------------------------------------

-- | Two register slots that share one diagnostic name. The builder rejects
-- duplicate names, but low-level terms can still address both slots through
-- 'ZIdx' and 'SIdx'. Solver identity must therefore come from structural
-- position and concrete type, never from the name alone.
type SameNameRegs = '[ '("n", Natural), '("n", Natural)]

sameNameFirst, sameNameSecond :: Index SameNameRegs Natural
sameNameFirst = ZIdx
sameNameSecond = SIdx ZIdx

sameNameRegs :: Natural -> Natural -> RegFile SameNameRegs
sameNameRegs first second =
  RCons (Proxy @"n") first (RCons (Proxy @"n") second RNil)

-- | Same names, different concrete types that share the integer encoding.
type MixedNameRegs = '[ '("n", Natural), '("n", Int)]

mixedNameNatural :: Index MixedNameRegs Natural
mixedNameNatural = ZIdx

mixedNameInt :: Index MixedNameRegs Int
mixedNameInt = SIdx ZIdx

-- | A legacy register list whose 'ExtractRegFile' instance only defines the
-- name-keyed 'extractRegFile', so it reaches the reader without positions.
type LegacyRegs = '[ '("legacy", Natural), '("legacy", Natural)]

instance {-# OVERLAPPING #-} ExtractRegFile LegacyRegs where
  extractRegFile reader =
    RCons
      (Proxy @"legacy")
      (reader "legacy")
      (RCons (Proxy @"legacy") (reader "legacy") RNil)

legacyFirst, legacySecond :: Index LegacyRegs Natural
legacyFirst = ZIdx
legacySecond = SIdx ZIdx

-- | A register list combining an exact field projection with a direct read.
type ProjectionAndDirectRegs = '[ '("owner", Bool), '("n", Natural)]

projectionOwnerIx :: Index ProjectionAndDirectRegs Bool
projectionOwnerIx = ZIdx

projectionDirectIx :: Index ProjectionAndDirectRegs Natural
projectionDirectIx = SIdx ZIdx

data SameFieldLeft = SameFieldLeft {level :: Natural}
  deriving stock (Eq, Show, Generic)

data SameFieldRight = SameFieldRight {level :: Natural}
  deriving stock (Eq, Show, Generic)

data SameFieldCmd
  = SameFieldA SameFieldLeft
  | SameFieldB SameFieldRight
  deriving stock (Eq, Show, Generic)

-- | Two trusted constructors whose diagnostic and field names coincide.
sameFieldA, sameFieldB :: InCtor SameFieldCmd '[ '("level", Natural)]
sameFieldA = renameInCtor "Same" (mkInCtorVia @"SameFieldA")
sameFieldB = renameInCtor "Same" (mkInCtorVia @"SameFieldB")

instance KnownInCtors SameFieldCmd where
  allInCtors = [SomeInCtor sameFieldA, SomeInCtor sameFieldB]

data HandCmd = HandA Natural | HandB Natural
  deriving stock (Eq, Show)

-- | Two hand-built constructors with the same field name. Neither carries
-- trusted structural evidence. Their diagnostic names differ because
-- 'PInCtor' fallback atoms for hand-built constructors are still shared by
-- name; 'renameInCtor' gives both one name where a test needs that.
handA, handB :: InCtor HandCmd '[ '("level", Natural)]
handA =
  unavailableInCtor
    "HandA"
    (\case HandA value -> Just (RCons (Proxy @"level") value RNil); _ -> Nothing)
    (\(RCons _ value RNil) -> HandA value)
handB =
  unavailableInCtor
    "HandB"
    (\case HandB value -> Just (RCons (Proxy @"level") value RNil); _ -> Nothing)
    (\(RCons _ value RNil) -> HandB value)

instance KnownInCtors HandCmd where
  allInCtors = [SomeInCtor handA, SomeInCtor handB]

-- | Run an 'HsPred' through the SBV translator and ask the solver
-- whether the conjunction of the predicate translation is
-- satisfiable. Returns 'True' if SBV reports a model; 'False' if it
-- reports unsat or unknown.
satP :: forall rs ci. HsPred rs ci -> IO Bool
satP p = do
  res <- SBV.sat $ do
    env <- mkSymEnv
    translatePred env p
  pure (SBV.modelExists res)

-- | Run an 'HsPred' as a /claim/ and ask the solver whether its
-- negation is unsatisfiable, i.e. the claim is a tautology.
proveP :: forall rs ci. HsPred rs ci -> IO Bool
proveP p = do
  res <- SBV.prove $ do
    env <- mkSymEnv
    translatePred env p
  pure (not (SBV.modelExists res))

spec :: Spec
spec = do
  describe "slot identity (IR-10)" $ do
    let twoSlots =
          PAnd
            (PEq (TReg sameNameFirst) (lit (2 :: Natural)))
            (PEq (TReg sameNameSecond) (lit 3)) ::
            HsPred SameNameRegs ()

    it "keeps two same-named Natural slots independent" $ do
      evalPred twoSlots (sameNameRegs 2 3) () `shouldBe` True
      verifyPredicate twoSlots `shouldReturn` VerifiedSatisfiable
      symIsBot twoSlots `shouldBe` False
      case symSatExt twoSlots of
        Nothing -> expectationFailure "expected a witness for two independent slots"
        Just (registers, ()) -> do
          registers ! sameNameFirst `shouldBe` 2
          registers ! sameNameSecond `shouldBe` 3

    it "keeps same-named slots of different types independent" $ do
      let predicate =
            PAnd
              (PEq (TReg mixedNameNatural) (lit (2 :: Natural)))
              (PEq (TReg mixedNameInt) (lit (3 :: Int))) ::
              HsPred MixedNameRegs ()
      verifyPredicate predicate `shouldReturn` VerifiedSatisfiable
      case symSatExt predicate of
        Nothing -> expectationFailure "expected a witness for two typed slots"
        Just (registers, ()) -> do
          registers ! mixedNameNatural `shouldBe` 2
          registers ! mixedNameInt `shouldBe` 3

    it "still shares one variable for a repeated read of one slot" $ do
      let predicate =
            PAnd
              (PEq (TReg sameNameFirst) (lit (2 :: Natural)))
              (PEq (TReg sameNameFirst) (lit 3)) ::
              HsPred SameNameRegs ()
      verifyPredicate predicate `shouldReturn` VerifiedUnsatisfiable
      symIsBot predicate `shouldBe` True
      isNothing (symSatExt predicate) `shouldBe` True

    it "keys trusted input reads by constructor path, not diagnostic name" $ do
      let predicate =
            PAnd
              (PInCtor sameFieldB)
              ( POr
                  (PAnd (PInCtor sameFieldA) (PEq (TInpCtorField sameFieldA ZIdx) (lit (2 :: Natural))))
                  (PEq (TInpCtorField sameFieldB ZIdx) (lit 3))
              ) ::
              HsPred '[] SameFieldCmd
      predicateTranslationReport predicate `shouldBe` ExactTranslation
      verifyPredicate predicate `shouldReturn` VerifiedSatisfiable
      snd <$> symSatExt predicate `shouldBe` Just (SameFieldB (SameFieldRight 3))

    it "shares one variable for repeated trusted input reads" $ do
      let read' = TInpCtorField sameFieldA ZIdx :: Term '[] SameFieldCmd '[ '("level", Natural)] Natural
          predicate = PAnd (PInCtor sameFieldA) (PNot (PEq read' read')) :: HsPred '[] SameFieldCmd
      verifyPredicate predicate `shouldReturn` VerifiedUnsatisfiable

    it "reports a hand-built constructor read as conservative" $ do
      let predicate = PEq (TInpCtorField handA ZIdx) (lit (7 :: Natural)) :: HsPred '[] HandCmd
      predicateTranslationReport predicate
        `shouldBe` ConservativeOverApproximation
          (UnwitnessedInputConstructorIdentity "HandA" :| [])

    it "never shares a variable between same-named hand-built constructor reads" $ do
      let sameA = renameInCtor "Same" handA
          sameB = renameInCtor "Same" handB
          predicate =
            PAnd
              (PEq (TInpCtorField sameA ZIdx) (lit (2 :: Natural)))
              (PEq (TInpCtorField sameB ZIdx) (lit 3)) ::
              HsPred '[] HandCmd
      -- Concrete evaluation cannot read both constructors at once, so this
      -- checks the solver encoding directly: the two reads stay independent.
      satP predicate `shouldReturn` True
      symIsBot predicate `shouldBe` False

    it "extracts a single hand-built read and rebuilds its constructor" $ do
      let predicate =
            PAnd (PInCtor handB) (PEq (TInpCtorField handB ZIdx) (lit (7 :: Natural))) ::
              HsPred '[] HandCmd
      verifyPredicate predicate `shouldReturn` UnverifiedOpaque
      snd <$> symSatExt predicate `shouldBe` Just (HandB 7)

    it "gives repeated hand-built reads independent variables" $ do
      let read' = TInpCtorField handA ZIdx :: Term '[] HandCmd '[ '("level", Natural)] Natural
          predicate = PAnd (PInCtor handA) (PNot (PEq read' read')) :: HsPred '[] HandCmd
      -- Widening loses the proof but cannot manufacture one.
      symIsBot predicate `shouldBe` False
      verifyPredicate predicate `shouldReturn` UnverifiedOpaque
      -- No single read owns the field, so extraction falls back and the
      -- concrete recheck discards the candidate.
      isNothing (symSatExt predicate) `shouldBe` True

    it "resolves a legacy name-only extraction when one key carries the name" $ do
      let predicate = PEq (TReg legacyFirst) (lit (5 :: Natural)) :: HsPred LegacyRegs ()
      case symSatExt predicate of
        Nothing -> expectationFailure "expected a legacy witness"
        Just (registers, ()) -> registers ! legacyFirst `shouldBe` 5

    it "falls back for an ambiguous legacy name-only extraction" $ do
      let predicate =
            PAnd
              (PEq (TReg legacyFirst) (lit (5 :: Natural)))
              (PEq (TReg legacySecond) (lit 6)) ::
              HsPred LegacyRegs ()
      symIsBot predicate `shouldBe` False
      isNothing (symSatExt predicate) `shouldBe` True

    it "extracts a projection owner alongside a direct read" $ do
      let predicate =
            PAnd
              (regProj FieldProj.exactBoolKeyW projectionOwnerIx .== TLit "enabled")
              (PEq (TReg projectionDirectIx) (lit (4 :: Natural))) ::
              HsPred ProjectionAndDirectRegs ()
      verifyPredicate predicate `shouldReturn` VerifiedSatisfiable
      case symSatExt predicate of
        Nothing -> expectationFailure "expected projection and direct witness"
        Just (registers, ()) -> do
          registers ! projectionOwnerIx `shouldBe` True
          registers ! projectionDirectIx `shouldBe` 4

  describe "satResultIsProvablyUnsat" $ do
    it "treats Unknown as not provably empty" $ do
      let unknown = SBV.SatResult (SBV.Unknown SBV.z3 SBV.UnknownTimeOut)
      -- The old implementation negated modelExists, which turns Unknown into
      -- the unsound "provably empty" verdict pinned by this contrast.
      not (SBV.modelExists unknown) `shouldBe` True
      satResultIsProvablyUnsat unknown `shouldBe` False

    it "treats ProofError as not provably empty" $ do
      let proofError = SBV.SatResult (SBV.ProofError SBV.z3 ["boom"] Nothing)
      satResultIsProvablyUnsat proofError `shouldBe` False

    it "trusts a definite unsatisfiable result and rejects a satisfiable one" $ do
      unsatisfiable <- SBV.sat (pure SBV.sFalse :: SBV.Symbolic SBV.SBool)
      satisfiable <- SBV.sat (pure SBV.sTrue :: SBV.Symbolic SBV.SBool)
      satResultIsProvablyUnsat unsatisfiable `shouldBe` True
      satResultIsProvablyUnsat satisfiable `shouldBe` False

  describe "Either-arm predicates" $ do
    let leftTinyFoo :: InCtor (Either TinyCmd Bool) '[]
        leftTinyFoo =
          unavailableInCtor
            "TinyFoo"
            (\case Left (TinyFoo _) -> Just RNil; _ -> Nothing)
            (\RNil -> Left (TinyFoo 0))

    it "proves Left and Right arms mutually exclusive" $
      symIsBot
        (PAnd PLeftArm PRightArm :: HsPred '[] (Either TinyCmd Bool))
        `shouldBe` True

    it "keeps an arm test satisfiable alongside a constructor test" $
      symIsBot
        (PAnd PLeftArm (PInCtor leftTinyFoo) :: HsPred '[] (Either TinyCmd Bool))
        `shouldBe` False

  describe "discoverSym (curated registry)" $ do
    it "discovers Sym Bool" $ symKnown (Proxy @Bool) `shouldBe` True
    it "discovers Sym Int" $ symKnown (Proxy @Int) `shouldBe` True
    it "discovers Sym Integer" $ symKnown (Proxy @Integer) `shouldBe` True
    it "discovers Sym Natural" $ symKnown (Proxy @Natural) `shouldBe` True
    it "discovers Sym Text" $ symKnown (Proxy @Text) `shouldBe` True
    it "discovers Sym UTCTime" $ symKnown (Proxy @UTCTime) `shouldBe` True
    -- EP-41: fixed-width integers (money + counts).
    it "discovers Sym Word64" $ symKnown (Proxy @Word64) `shouldBe` True
    it "discovers Sym Word32" $ symKnown (Proxy @Word32) `shouldBe` True
    it "discovers Sym Word16" $ symKnown (Proxy @Word16) `shouldBe` True
    it "discovers Sym Word8" $ symKnown (Proxy @Word8) `shouldBe` True
    it "discovers Sym Int64" $ symKnown (Proxy @Int64) `shouldBe` True
    it "discovers Sym Int32" $ symKnown (Proxy @Int32) `shouldBe` True
    it "rejects unknown types" $ symKnown (Proxy @()) `shouldBe` False

  describe "numeric Sym registry (EP-41 M1)" $ do
    it "Word64 equality is solver-visible: isBot (PEq lit5 lit6) is True" $
      -- Before M1 this was False (opaque 'neq' fallback); after M1 it is
      -- a real SBV integer contradiction.
      isBot (SymPred (PEq (TLit (5 :: Word64)) (TLit 6)) :: SymPred '[] ())
        `shouldBe` True
    it "Word64 equality stays sat when consistent: isBot (PEq lit5 lit5) is False" $
      isBot (SymPred (PEq (TLit (5 :: Word64)) (TLit 5)) :: SymPred '[] ())
        `shouldBe` False
    it "Word32 equality is solver-visible: isBot (PEq lit10 lit11) is True" $
      isBot (SymPred (PEq (TLit (10 :: Word32)) (TLit 11)) :: SymPred '[] ())
        `shouldBe` True
    it "isSingleValuedSym sees a now-visible constant Word64 contradiction" $
      -- The amountFixture's second edge guard is the always-false
      -- Word64 equality 5 == 6, which only becomes solver-visible with
      -- the EP-41 'Sym Word64' instance. Verdict flips False -> True.
      isSingleValuedSym (withSymPred amountFixture) `shouldBe` True
    it "symSatExt round-trips a Word64 slot (amount == 7)" $ do
      -- Single read of #amount (memoization-safe); PInCtor pins the
      -- input constructor so witness reconstruction succeeds.
      let p =
            PAnd
              (PInCtor inCtorAmtTick)
              (PEq (proj amountIdx) (lit (7 :: Word64))) ::
              HsPred AmountRegs AmtCmd
      case symSatExt p of
        Nothing -> expectationFailure "Word64 equality reported unsat"
        Just (regs, cmd) -> do
          (regs ! amountIdx) `shouldBe` (7 :: Word64)
          cmd `shouldBe` AmtTick
          evalPred p regs cmd `shouldBe` True

  describe "exact fixed-width and picosecond encodings" $ do
    it "finds a Word8 overlap that exists only through modular wraparound" $ do
      let runtimeRegs = RCons (Proxy @"byte") 255 RNil
      evalPred byteWrapGuard runtimeRegs AmtTick `shouldBe` True
      evalPred byteHighGuard runtimeRegs AmtTick `shouldBe` True
      checkTransitionDeterminismSym byteWrapFixture `shouldSatisfy` (not . null)
      isSingleValuedSym (withSymPred byteWrapFixture) `shouldBe` False

    it "round-trips UTCTime at sub-second precision" $ do
      fromSym (toSym timeWitness) `shouldBe` timeWitness

    it "finds an overlap between sub-second UTCTime bounds" $ do
      let runtimeRegs = RCons (Proxy @"at") timeWitness RNil
      evalPred timeAfterGuard runtimeRegs AmtTick `shouldBe` True
      evalPred timeBeforeGuard runtimeRegs AmtTick `shouldBe` True
      checkTransitionDeterminismSym timePrecisionFixture `shouldSatisfy` (not . null)
      isSingleValuedSym (withSymPred timePrecisionFixture) `shouldBe` False

    it "constrains Natural register variables to non-negative values" $
      symIsBot
        (PCmp CmpLt (proj naturalIdx) (lit (0 :: Natural)) :: HsPred NaturalRegs AmtCmd)
        `shouldBe` True

    it "keeps Natural equality and ordering solver-visible" $ do
      symIsBot
        (PEq (lit (1 :: Natural)) (lit 2) :: HsPred '[] AmtCmd)
        `shouldBe` True
      symIsBot
        (PCmp CmpGt (lit (1 :: Natural)) (lit 2) :: HsPred '[] AmtCmd)
        `shouldBe` True

    it "extracts a valid Natural witness and exposes total arithmetic" $ do
      case symSatExt
        ( PAnd
            (PInCtor inCtorAmtTick)
            (PCmp CmpGe (proj naturalIdx) (lit (3 :: Natural))) ::
            HsPred NaturalRegs AmtCmd
        ) of
        Nothing -> expectationFailure "expected a Natural witness"
        Just (registers, command) -> do
          registers ! naturalIdx `shouldSatisfy` (>= 3)
          command `shouldBe` AmtTick
      isJust (discoverSymNum @Natural) `shouldBe` True

    it "gives Natural subtraction the same total monus meaning concretely and symbolically" $ do
      let underflowing = tsub (lit (2 :: Natural)) (lit 5)
          ordinary = tsub (lit (9 :: Natural)) (lit 4)
      evalTerm underflowing RNil AmtTick `shouldBe` 0
      evalTerm ordinary RNil AmtTick `shouldBe` 5
      verifyPredicate (underflowing .== lit 0 :: HsPred '[] AmtCmd)
        `shouldReturn` VerifiedSatisfiable
      proveP (underflowing .== lit 0 :: HsPred '[] AmtCmd)
        `shouldReturn` True

    it "never upgrades opaque predicate terms to verified" $ do
      let opaque =
            PEq (TApp1 id (lit (1 :: Integer))) (lit 1) :: HsPred '[] AmtCmd
      predicateTranslationExact opaque `shouldBe` False
      verifyPredicate opaque `shouldReturn` UnverifiedOpaque

  describe "predicate verification classification" $ do
    it "keeps unsupported projection results unverified" $ do
      let unsupported =
            FieldProj.docNumbersW `regProj` FieldProj.docIx .== TLit [] ::
              HsPred FieldProj.DocRegs ()
      predicateTranslationExact unsupported `shouldBe` False
      verifyPredicate unsupported `shouldReturn` UnverifiedOpaque

    it "keeps supported but unconstrained projection results unverified" $ do
      predicateTranslationExact FieldProj.exhaustiveProjectionPredicate
        `shouldBe` False
      verifyPredicate FieldProj.exhaustiveProjectionPredicate
        `shouldReturn` UnverifiedOpaque

    it "keeps opaque applications unverified and rejects their fabricated witness" $ do
      let opaque =
            PEq (TApp1 (const False) (TLit ())) (TLit True) :: HsPred '[] ()
      predicateTranslationExact opaque `shouldBe` False
      verifyPredicate opaque `shouldReturn` UnverifiedOpaque
      isNothing (symSatExt opaque) `shouldBe` True

    it "rejects a fabricated non-Sym equality witness" $ do
      let fallback =
            PEq (TLit OpaqueLeft) (TLit OpaqueRight) :: HsPred '[] ()
      predicateTranslationExact fallback `shouldBe` False
      verifyPredicate fallback `shouldReturn` UnverifiedOpaque
      isNothing (symSatExt fallback) `shouldBe` True

    it "verifies ordinary exact scalars in both solver directions" $ do
      let satisfiable = PEq (TLit True) (TLit True) :: HsPred '[] ()
          unsatisfiable = PEq (TLit True) (TLit False) :: HsPred '[] ()
      predicateTranslationExact satisfiable `shouldBe` True
      predicateTranslationExact unsatisfiable `shouldBe` True
      verifyPredicate satisfiable `shouldReturn` VerifiedSatisfiable
      verifyPredicate unsatisfiable `shouldReturn` VerifiedUnsatisfiable

    it "keeps every readable/opaque literal equality pairing exact" $ do
      let readable value = lit value :: Term '[] () '[] Bool
          hidden value = opaqueLit value :: Term '[] () '[] Bool
          equalPairs =
            [ (readable True, readable True),
              (readable True, hidden True),
              (hidden True, readable True),
              (hidden True, hidden True)
            ]
          unequalPairs =
            [ (readable True, readable False),
              (readable True, hidden False),
              (hidden True, readable False),
              (hidden True, hidden False)
            ]
      forM_ equalPairs $ \(left, right) -> do
        let predicate = PEq left right :: HsPred '[] ()
        predicateTranslationReport predicate `shouldBe` ExactTranslation
        verifyPredicate predicate `shouldReturn` VerifiedSatisfiable
        detail <- verifyPredicateDetailed predicate
        detail `shouldSatisfy` \case
          PredicateSatisfiable ExactTranslation [] -> True
          _ -> False
      forM_ unequalPairs $ \(left, right) -> do
        let predicate = PEq left right :: HsPred '[] ()
        predicateTranslationReport predicate `shouldBe` ExactTranslation
        verifyPredicate predicate `shouldReturn` VerifiedUnsatisfiable

    it "keeps every readable/opaque literal ordering pairing exact" $ do
      let readable value = lit value :: Term '[] () '[] Int
          hidden value = opaqueLit value :: Term '[] () '[] Int
          pairings =
            [ (readable 3, readable 5),
              (readable 3, hidden 5),
              (hidden 3, readable 5),
              (hidden 3, hidden 5)
            ]
      forM_ pairings $ \(left, right) -> do
        let predicate = PCmp CmpLt left right :: HsPred '[] ()
        predicateTranslationReport predicate `shouldBe` ExactTranslation
        verifyPredicate predicate `shouldReturn` VerifiedSatisfiable

    it "verifies supported structural arithmetic" $ do
      let arithmetic =
            PEq (tadd (TLit (2 :: Int)) (TLit 3)) (TLit 5) :: HsPred '[] ()
      predicateTranslationExact arithmetic `shouldBe` True
      verifyPredicate arithmetic `shouldReturn` VerifiedSatisfiable

  describe "ordering predicate PCmp (EP-41 M2)" $ do
    it "constant contradiction 5 >= 10 over Word64 is symIsBot" $
      -- Before M2 this guard could only be written via TApp (opaque)
      -- and would be symIsBot == False.
      symIsBot
        ( PAnd (PCmp CmpGe (TLit (5 :: Word64)) (TLit 10)) PTop ::
            HsPred '[] ()
        )
        `shouldBe` True
    it "satisfiable constant 10 >= 5 over Word64 is not symIsBot" $
      symIsBot (PCmp CmpGe (TLit (10 :: Word64)) (TLit 5) :: HsPred '[] ())
        `shouldBe` False
    it "symSatExt witness respects amount >= 1000" $ do
      let p =
            PAnd
              (PInCtor inCtorAmtTick)
              (PCmp CmpGe (proj amountIdx) (lit (1000 :: Word64))) ::
              HsPred AmountRegs AmtCmd
      case symSatExt p of
        Nothing -> expectationFailure "amount >= 1000 reported unsat"
        Just (regs, cmd) -> do
          (regs ! amountIdx >= 1000) `shouldBe` True
          evalPred p regs cmd `shouldBe` True
    it "evalPred agrees with Haskell comparison for every Cmp direction" $ do
      let vals = [3, 5, 5, 7] :: [Int]
          chk op f =
            and
              [ evalPred
                  (PCmp op (TLit x) (TLit y) :: HsPred '[] ())
                  RNil
                  ()
                  == f x y
              | x <- vals,
                y <- vals
              ]
      chk CmpLt (<) `shouldBe` True
      chk CmpLe (<=) `shouldBe` True
      chk CmpGt (>) `shouldBe` True
      chk CmpGe (>=) `shouldBe` True

  describe "memoization (EP-42)" $ do
    -- All four assertions exercise repeated reads of the same register
    -- #amount. Before EP-42 each read minted a fresh SBV variable, so
    -- the solver believed two reads of #amount could disagree; after
    -- EP-42 they share one variable. Recorded before-values (M0 repl,
    -- mirrored on #x): F1 symIsBot (x /= x) = False, symSatExt = Just;
    -- F3 the two-edge fixture verdict = False. See the plan's
    -- Surprises & Discoveries.
    let pNeq =
          PNot (PEq (proj amountIdx) (proj amountIdx)) ::
            HsPred AmountRegs AmtCmd
        pEq =
          PEq (proj amountIdx) (proj amountIdx) ::
            HsPred AmountRegs AmtCmd

    it "x /= x is empty: symIsBot (PNot (PEq #amount #amount)) is True" $
      symIsBot pNeq `shouldBe` True

    it "x /= x is unsat via symSatExt: symSatExt (PNot (PEq #amount #amount)) is Nothing" $
      isJust (symSatExt pNeq) `shouldBe` False

    it "x == x stays satisfiable: symIsBot (PEq #amount #amount) is False (sanity)" $
      symIsBot pEq `shouldBe` False

    it "a repeated typed field projection is one symbolic variable" $
      symIsBot
        ( FieldProj.docHashW
            `regProj` FieldProj.docIx
            ./= FieldProj.docHashW
            `regProj` FieldProj.docIx ::
            HsPred FieldProj.DocRegs ()
        )
        `shouldBe` True

    it "different typed fields of one mapped owner remain independent" $
      symIsBot
        ( PAnd
            (FieldProj.docHashW `regProj` FieldProj.docIx .== TLit "hash")
            (FieldProj.docTitleW `regProj` FieldProj.docIx .== TLit "title") ::
            HsPred FieldProj.DocRegs ()
        )
        `shouldBe` False

    it "two edges PEq #amount 0 / PEq #amount 1 are single-valued" $
      -- The single-valuedness conjunction is #amount == 0 ∧ #amount == 1,
      -- a contradiction only when the two reads share one variable.
      isSingleValuedSym (withSymPred twoReadEdgeFixture) `shouldBe` True

    it "a repeated-read contradiction has no witness: symSatExt (#amount==0 ∧ #amount==1) is Nothing" $ do
      -- Same conjunction as the single-valuedness gate, surfaced through
      -- symSatExt. Before EP-42 the independent reads let the solver
      -- satisfy #amount==0 and #amount==1 separately, so symSatExt
      -- returned a Just whose by-name witness failed models; after EP-42
      -- the shared variable makes it a true contradiction (Nothing).
      let pContra =
            PAnd
              (PInCtor inCtorAmtTick)
              ( PAnd
                  (PEq (proj amountIdx) (lit (0 :: Word64)))
                  (PEq (proj amountIdx) (lit (1 :: Word64)))
              ) ::
              HsPred AmountRegs AmtCmd
      isNothing (symSatExt pContra) `shouldBe` True

    it "symSatExt witness over a repeated read satisfies models" $ do
      -- Positive round-trip: a satisfiable repeated-read predicate. The
      -- by-name witness now coincides with the single shared variable,
      -- so it satisfies models. (PInCtor pins the constructor so witness
      -- reconstruction succeeds.)
      let p =
            PAnd
              (PInCtor inCtorAmtTick)
              (PEq (proj amountIdx) (proj amountIdx)) ::
              HsPred AmountRegs AmtCmd
      case symSatExt p of
        Nothing -> expectationFailure "repeated-read predicate reported unsat"
        Just (regs, cmd) -> models (SymPred p) (regs, cmd) `shouldBe` True

  describe "structural arithmetic (EP-43)" $ do
    -- Before EP-43 a computed operand could only be written through an
    -- opaque TApp, so the solver saw a fresh unconstrained variable and
    -- a constant arithmetic contradiction was reported satisfiable.

    it "constant 2 + 3 > 10 is symIsBot (empty)" $
      symIsBot
        ( PCmp CmpGt (tadd (lit (2 :: Int)) (lit 3)) (lit 10) ::
            HsPred '[] ()
        )
        `shouldBe` True

    it "constant 2 + 3 >= 5 is not symIsBot (satisfiable)" $
      symIsBot
        ( PCmp CmpGe (tadd (lit (2 :: Int)) (lit 3)) (lit 5) ::
            HsPred '[] ()
        )
        `shouldBe` False

    it "constant 10 - 3 == 8 is symIsBot (contradiction)" $
      symIsBot
        ( PEq (tsub (lit (10 :: Int)) (lit 3)) (lit 8) ::
            HsPred '[] ()
        )
        `shouldBe` True

    it "constant 4 * 3 == 12 is not symIsBot (consistent)" $
      symIsBot
        ( PEq (tmul (lit (4 :: Int)) (lit 3)) (lit 12) ::
            HsPred '[] ()
        )
        `shouldBe` False

    it "symSatExt witness respects #a + #b >= 10" $ do
      -- #a and #b are distinct registers, so this needs no memoization;
      -- the witness sum must actually clear the bound.
      let p =
            PAnd
              (PInCtor inCtorArithTick)
              (PCmp CmpGe (tadd (proj aIdx) (proj bIdx)) (lit 10)) ::
              HsPred ArithRegs ArithCmd
      case symSatExt p of
        Nothing -> expectationFailure "#a + #b >= 10 reported unsat"
        Just (regs, cmd) -> do
          ((regs ! aIdx) + (regs ! bIdx) >= 10) `shouldBe` True
          evalPred p regs cmd `shouldBe` True

    it "symSatExt witness respects #req <= #score * 1000" $ do
      let p =
            PAnd
              (PInCtor inCtorArithTick)
              (PCmp CmpLe (proj reqIdx) (tmul (proj scoreIdx) (lit 1000))) ::
              HsPred ArithRegs ArithCmd
      case symSatExt p of
        Nothing -> expectationFailure "#req <= #score * 1000 reported unsat"
        Just (regs, cmd) -> do
          ((regs ! reqIdx) <= (regs ! scoreIdx) * 1000) `shouldBe` True
          evalPred p regs cmd `shouldBe` True

    it "evalTerm/evalPred over tadd/tsub/tmul matches Haskell arithmetic" $ do
      let vals = [-2, 0, 3, 7] :: [Int]
          chk f mk =
            and
              [ evalPred
                  ( PEq (mk (proj aIdx) (proj bIdx)) (lit (f a b)) ::
                      HsPred ArithRegs ArithCmd
                  )
                  (arithRegs a b 0 0)
                  ArithTick
              | a <- vals,
                b <- vals
              ]
      chk (+) tadd `shouldBe` True
      chk (-) tsub `shouldBe` True
      chk (*) tmul `shouldBe` True

  describe "translatePred (boolean skeleton)" $ do
    it "PTop is a tautology" $ do
      proveP (PTop :: HsPred '[] ()) `shouldReturn` True
    it "PBot is unsatisfiable" $ do
      satP (PBot :: HsPred '[] ()) `shouldReturn` False
    it "PAnd PTop PTop is a tautology" $ do
      proveP (PAnd PTop PTop :: HsPred '[] ()) `shouldReturn` True
    it "POr PBot PBot is unsatisfiable" $ do
      satP (POr PBot PBot :: HsPred '[] ()) `shouldReturn` False
    it "PNot PTop is unsatisfiable" $ do
      satP (PNot PTop :: HsPred '[] ()) `shouldReturn` False

  describe "translatePred over PEq (SBV-supported types)" $ do
    it "PEq (TLit 5) (TLit 5) is a tautology" $ do
      proveP (PEq (TLit (5 :: Int)) (TLit 5) :: HsPred '[] ())
        `shouldReturn` True
    it "PEq (TLit 5) (TLit 6) is unsatisfiable" $ do
      satP (PEq (TLit (5 :: Int)) (TLit 6) :: HsPred '[] ())
        `shouldReturn` False

  describe "translatePred over PInCtor (constructor mutual exclusion)" $ do
    it "PInCtor inCtorTinyFoo is satisfiable in isolation" $ do
      satP (PInCtor inCtorTinyFoo :: HsPred '[] TinyCmd)
        `shouldReturn` True

    it "does not derive exclusion from unequal names without structural evidence" $ do
      satP
        ( PAnd
            (PInCtor inCtorTinyFoo)
            (PInCtor inCtorTinyBar) ::
            HsPred '[] TinyCmd
        )
        `shouldReturn` True

      predicateTranslationReport (PInCtor inCtorTinyFoo :: HsPred '[] TinyCmd)
        `shouldBe` ConservativeOverApproximation
          (UnwitnessedInputConstructorIdentity "TinyFoo" :| [])

      checkTransitionDeterminismSym
        (constructorIdentityFixture inCtorTinyFoo inCtorTinyBar)
        `shouldSatisfy` (not . null)

    it "retains name-keyed conflation on the unwitnessed fallback" $ do
      let sameNamedBar = renameInCtor "TinyFoo" inCtorTinyBar
      satP
        ( PAnd
            (PInCtor inCtorTinyFoo)
            (PNot (PInCtor sameNamedBar)) ::
            HsPred '[] TinyCmd
        )
        `shouldReturn` False

    it "separates same-named trusted constructors by structural path" $ do
      let conjunction =
            PAnd
              (PInCtor inCtorStructuralFoo)
              (PInCtor inCtorStructuralBar) ::
              HsPred '[] StructuralCmd
      predicateTranslationReport conjunction `shouldBe` ExactTranslation
      satP conjunction `shouldReturn` False
      verifyPredicate conjunction `shouldReturn` VerifiedUnsatisfiable
      checkTransitionDeterminismSym
        (constructorIdentityFixture inCtorStructuralFoo inCtorStructuralBar)
        `shouldBe` []

      case symSatExt (PInCtor inCtorStructuralBar :: HsPred '[] StructuralCmd) of
        Just (RNil, StructuralBar _) -> pure ()
        Just (_, command) ->
          expectationFailure ("reconstructed wrong same-named constructor: " <> show command)
        Nothing -> expectationFailure "failed to reconstruct trusted constructor"

    it "PInCtor inCtorTinyFoo AND PInCtor inCtorTinyFoo is satisfiable" $ do
      satP
        ( PAnd
            (PInCtor inCtorTinyFoo)
            (PInCtor inCtorTinyFoo) ::
            HsPred '[] TinyCmd
        )
        `shouldReturn` True

  describe "SymPred BoolAlg structural ops (M4)" $ do
    it "top wraps PTop" $
      isPTop (unSymPred (top :: SymPred '[] ())) `shouldBe` True
    it "bot wraps PBot" $
      isPBot (unSymPred (bot :: SymPred '[] ())) `shouldBe` True
    it "conj p q wraps PAnd" $
      isPAnd (unSymPred (conj (top :: SymPred '[] ()) bot))
        `shouldBe` True
    it "disj p q wraps POr" $
      isPOr (unSymPred (disj (top :: SymPred '[] ()) bot))
        `shouldBe` True
    it "neg p wraps PNot" $
      isPNot (unSymPred (neg (top :: SymPred '[] ())))
        `shouldBe` True
    it "models delegates to evalPred (top is True)" $
      models (top :: SymPred '[] ()) (RNil, ())
        `shouldBe` True
    it "models delegates to evalPred (bot is False)" $
      models (bot :: SymPred '[] ()) (RNil, ())
        `shouldBe` False

  describe "SymPred BoolAlg solver-backed methods (M5)" $ do
    it "isBot bot is True" $
      isBot (bot :: SymPred '[] ()) `shouldBe` True
    it "isBot top is False" $
      isBot (top :: SymPred '[] ()) `shouldBe` False
    it "isBot (PEq lit5 lit6) is True (SBV unsat)" $
      isBot (SymPred (PEq (TLit (5 :: Int)) (TLit 6)) :: SymPred '[] ())
        `shouldBe` True
    it "isBot (PEq lit5 lit5) is False (SBV sat)" $
      isBot (SymPred (PEq (TLit (5 :: Int)) (TLit 5)) :: SymPred '[] ())
        `shouldBe` False
    it "isBot trusts structurally divergent constructors, even with equal names" $
      isBot
        ( SymPred
            ( PAnd
                (PInCtor inCtorStructuralFoo)
                (PInCtor inCtorStructuralBar)
            ) ::
            SymPred '[] StructuralCmd
        )
        `shouldBe` True
    it "sat top is Just _" $ do
      let result = sat (top :: SymPred '[] ()) :: Maybe (RegFile '[], ())
      isJust result `shouldBe` True
    it "sat bot is Nothing" $ do
      let result = sat (bot :: SymPred '[] ()) :: Maybe (RegFile '[], ())
      isJust result `shouldBe` False
    it "sat (PEq lit5 lit5) is Just _" $ do
      let result =
            sat
              ( SymPred (PEq (TLit (5 :: Int)) (TLit 5)) ::
                  SymPred '[] ()
              ) ::
              Maybe (RegFile '[], ())
      isJust result `shouldBe` True
    it "sat (PEq lit5 lit6) is Nothing" $ do
      let result =
            sat
              ( SymPred (PEq (TLit (5 :: Int)) (TLit 6)) ::
                  SymPred '[] ()
              ) ::
              Maybe (RegFile '[], ())
      isJust result `shouldBe` False

  describe "real BoolAlg.sat witness (EP-44)" $ do
    -- Before EP-44 'sat' on 'SymPred' returned a placeholder whose
    -- components crash when forced, so 'models' on the returned witness
    -- threw. These tests force the witness (via 'models', or by pattern-
    -- matching it), so each crashes before M1 and passes after.
    let pAmt =
          PEq (proj amountIdx) (lit (7 :: Word64)) ::
            HsPred AmountRegs AmtCmd
        pCtor =
          PInCtor inCtorAmtTick ::
            HsPred AmountRegs AmtCmd

    it "sat's witness is forceable and satisfies models (register guard)" $
      case sat (SymPred pAmt) of
        Nothing -> expectationFailure "expected pAmt satisfiable"
        Just w -> models (SymPred pAmt) w `shouldBe` True

    it "sat's witness reconstructs the command and satisfies models (PInCtor)" $
      case sat (SymPred pCtor) of
        Nothing -> expectationFailure "expected pCtor satisfiable"
        Just w -> models (SymPred pCtor) w `shouldBe` True

    it "sat on an unsatisfiable predicate is Nothing" $
      isNothing (sat (bot :: SymPred AmountRegs AmtCmd)) `shouldBe` True

    it "sat agrees with symSatExt on satisfiability" $ do
      isJust (sat (SymPred pAmt)) `shouldBe` isJust (symSatExt pAmt)
      isJust (sat (SymPred pCtor)) `shouldBe` isJust (symSatExt pCtor)

    it "sat over SymPred '[] () yields a real () witness (not a crashing placeholder)" $
      -- No 'PInCtor' pins the constructor; the EP-44 'seInputCtor' domain
      -- constraint + 'KnownInCtors ()' still reconstruct a real '()'.
      -- Forcing @c@ would have thrown the placeholder error before M1.
      case sat (top :: SymPred '[] ()) of
        Nothing -> expectationFailure "expected top satisfiable"
        Just (_, c) -> c `shouldBe` ()

  describe "isSingleValuedSym (M6)" $ do
    it "synthetic 2-edge with structurally exclusive guards is single-valued" $
      isSingleValuedSym synth2Mutex `shouldBe` True
    it "synthetic 2-edge with overlapping guards is not single-valued" $
      isSingleValuedSym synth2Overlap `shouldBe` False

-- | 'True' iff a 'Sym' instance is discoverable for @r@ at runtime
-- via the curated registry.
symKnown :: forall (r :: Type). (Typeable r) => Proxy r -> Bool
symKnown _ = case discoverSym :: Maybe (SymDict r) of
  Just _ -> True
  Nothing -> False

-- | Constructor-shape predicates for the M4 SymPred wrapper tests.
-- Each one is 'True' iff the supplied 'HsPred' has the named outermost
-- constructor.
isPTop, isPBot :: HsPred rs ci -> Bool
isPTop PTop = True; isPTop _ = False
isPBot PBot = True; isPBot _ = False

isPAnd, isPOr, isPNot :: HsPred rs ci -> Bool
isPAnd (PAnd _ _) = True; isPAnd _ = False
isPOr (POr _ _) = True; isPOr _ = False
isPNot (PNot _) = True; isPNot _ = False

-- * Synthetic transducers for isSingleValuedSym tests --------------------

-- | A two-edge transducer from @False@ whose guards are mutually
-- exclusive despite their equal diagnostic names. The vertex
-- 'True' has no outgoing edges. The expected verdict is
-- 'isSingleValuedSym == True'.
synth2Mutex :: SymTransducer (SymPred '[] StructuralCmd) '[] Bool StructuralCmd ()
synth2Mutex =
  SymTransducer
    { edgesOut = \case
        False ->
          [ Edge
              { guard = SymPred (PInCtor inCtorStructuralFoo),
                update = UKeep,
                output = [],
                target = True,
                mode = Live
              },
            Edge
              { guard = SymPred (PInCtor inCtorStructuralBar),
                update = UKeep,
                output = [],
                target = True,
                mode = Live
              }
          ]
        True -> [],
      initial = False,
      initialRegs = RNil,
      isFinal = (== True)
    }

-- | A two-edge transducer with overlapping ('PTop') guards. The
-- expected verdict is 'isSingleValuedSym == False'.
synth2Overlap :: SymTransducer (SymPred '[] TinyCmd) '[] Bool TinyCmd ()
synth2Overlap =
  SymTransducer
    { edgesOut = \case
        False ->
          [ Edge
              { guard = SymPred PTop,
                update = UKeep,
                output = [],
                target = True,
                mode = Live
              },
            Edge
              { guard = SymPred PTop,
                update = UKeep,
                output = [],
                target = True,
                mode = Live
              }
          ]
        True -> [],
      initial = False,
      initialRegs = RNil,
      isFinal = (== True)
    }

{-# LANGUAGE TypeFamilies #-}

-- | IR-10: a consumer-owned 'Natural' wrapper supports exact arithmetic
-- through execution, replay, and the solver. Everything here uses only the
-- exposed modules, and the wrappers come from a separate defining module that
-- hides their constructors ("Keiki.Fixtures.NaturalWrappers").
module Keiki.NaturalWrapperSpec
  ( spec,

    -- * Level and gap machine, reused by the replay and composition specs
    LevelRegs,
    LevelCmd (..),
    LevelEvent (..),
    LevelVertex (..),
    levelMachine,
    levelRegs,
    acceptedIx,
    gapIx,
    assessCtor,
    acceptCtor,
    gapTerm,
  )
where

import Control.Exception (ArithException (..), evaluate, try)
import Data.Either (isLeft)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Proxy (Proxy (..))
import GHC.Generics (Generic)
import Keiki.Fixtures.NaturalHistory qualified as History
import Keiki.Fixtures.NaturalWrappers
import Keiki.Generics (mkInCtorRecordVia, mkWireCtor0Via, mkWireCtorRecordVia)
import Keiki.Shape (regFileShapeHash)
import Keiki.Symbolic
import Numeric.Natural (Natural)
import Test.Hspec
import Test.QuickCheck (choose, forAll, property)

-- * Count machine (Milestone 2) ------------------------------------------

type CountRegs = '[ '("count", Count)]

data CounterCmd = Increment | Reset
  deriving stock (Eq, Show, Generic)

data CounterEvent = Incremented Count | WasReset
  deriving stock (Eq, Show, Generic)

data CounterVertex = Counting
  deriving stock (Eq, Ord, Show, Bounded, Enum)

incrementCtor :: InCtor CounterCmd '[]
incrementCtor = mkInCtorRecordVia @"Increment"

resetCtor :: InCtor CounterCmd '[]
resetCtor = mkInCtorRecordVia @"Reset"

instance KnownInCtors CounterCmd where
  allInCtors = [SomeInCtor incrementCtor, SomeInCtor resetCtor]

incrementedWire :: WireCtor CounterEvent (Count, ())
incrementedWire = mkWireCtorRecordVia @"Incremented"

wasResetWire :: WireCtor CounterEvent ()
wasResetWire = mkWireCtor0Via @"WasReset"

countIx :: Index CountRegs Count
countIx = ZIdx

-- | The one increment term. It is written to the register, emitted as a
-- derived event field, and observed in the proofs below.
incrementTerm :: Term CountRegs ci ifs Count
incrementTerm = addNatural countWitness (TReg countIx) (lit (count 1))

counterMachine ::
  SymTransducer
    (HsPred CountRegs CounterCmd)
    CountRegs
    CounterVertex
    CounterCmd
    CounterEvent
counterMachine =
  SymTransducer
    { edgesOut = \Counting ->
        [ Edge
            (PInCtor incrementCtor)
            (USet IZ incrementTerm)
            [pack incrementCtor incrementedWire (incrementTerm *: oNil)]
            Counting
            Live,
          Edge
            (PInCtor resetCtor)
            (USet IZ (buildNatural countWitness (lit 0)))
            [pack resetCtor wasResetWire oNil]
            Counting
            Live
        ],
      initial = Counting,
      initialRegs = countRegs 0,
      isFinal = const True
    }

countRegs :: Natural -> RegFile CountRegs
countRegs value = RCons (Proxy @"count") (count value) RNil

-- | Run a command sequence forward, returning each settled count and every
-- emitted event. Values are forced so a delayed exception fails the test.
runCounter :: [CounterCmd] -> IO ([Count], [CounterEvent])
runCounter = go (initial counterMachine, initialRegs counterMachine) [] []
  where
    go _ counts events [] = pure (reverse counts, events)
    go seed counts events (command : rest) =
      case stepEither counterMachine seed command of
        Left failure -> fail ("step failed: " <> show failure)
        Right (vertex, registers, emitted) -> do
          value <- evaluate (registers ! countIx)
          _ <- evaluate (length (show emitted))
          go (vertex, registers) (value : counts) (events ++ emitted) rest

-- * Level and gap machine (Milestone 3) ---------------------------------

-- | The accepted level and the last computed gap. The gap is a distinct
-- wrapper built explicitly from two levels.
type LevelRegs = '[ '("accepted", Level), '("gap", Gap)]

data LevelCmd
  = Assess {target :: Level}
  | Accept {target :: Level}
  deriving stock (Eq, Show, Generic)

data LevelEvent
  = Assessed {target :: Level, computedGap :: Gap}
  | Accepted {target :: Level, computedGap :: Gap}
  deriving stock (Eq, Show, Generic)

data LevelVertex = Tracking
  deriving stock (Eq, Ord, Show, Bounded, Enum)

type TargetFields = '[ '("target", Level)]

assessCtor :: InCtor LevelCmd TargetFields
assessCtor = mkInCtorRecordVia @"Assess"

acceptCtor :: InCtor LevelCmd TargetFields
acceptCtor = mkInCtorRecordVia @"Accept"

instance KnownInCtors LevelCmd where
  allInCtors = [SomeInCtor assessCtor, SomeInCtor acceptCtor]

assessedWire :: WireCtor LevelEvent (Level, (Gap, ()))
assessedWire = mkWireCtorRecordVia @"Assessed"

acceptedWire :: WireCtor LevelEvent (Level, (Gap, ()))
acceptedWire = mkWireCtorRecordVia @"Accepted"

acceptedIx :: Index LevelRegs Level
acceptedIx = ZIdx

gapIx :: Index LevelRegs Gap
gapIx = SIdx ZIdx

targetIx :: Index TargetFields Level
targetIx = ZIdx

targetOf :: InCtor LevelCmd TargetFields -> Term LevelRegs LevelCmd TargetFields Level
targetOf inputCtor = TInpCtorField inputCtor targetIx

-- | The one gap write: the guarded command target minus the accepted level,
-- floored at zero, explicitly constructed as a 'Gap'.
gapTerm :: InCtor LevelCmd TargetFields -> Term LevelRegs LevelCmd TargetFields Gap
gapTerm inputCtor =
  buildNatural
    gapWitness
    ( tsub
        (readNatural levelWitness (targetOf inputCtor))
        (readNatural levelWitness (TReg acceptedIx))
    )

-- | 'Assess' records the gap. 'Accept' also moves the accepted level in the
-- same grouped write; its gap must still read the level it replaces.
levelMachine ::
  SymTransducer (HsPred LevelRegs LevelCmd) LevelRegs LevelVertex LevelCmd LevelEvent
levelMachine =
  SymTransducer
    { edgesOut = \Tracking ->
        [ Edge
            (PInCtor assessCtor)
            (USet (IS IZ) (gapTerm assessCtor))
            [pack assessCtor assessedWire (targetOf assessCtor *: gapTerm assessCtor *: oNil)]
            Tracking
            Live,
          Edge
            (PInCtor acceptCtor)
            (combine (USet IZ (targetOf acceptCtor)) (USet (IS IZ) (gapTerm acceptCtor)))
            [pack acceptCtor acceptedWire (targetOf acceptCtor *: gapTerm acceptCtor *: oNil)]
            Tracking
            Live
        ],
      initial = Tracking,
      initialRegs = levelRegs 0 0,
      isFinal = const True
    }

levelRegs :: Natural -> Natural -> RegFile LevelRegs
levelRegs accepted current =
  RCons (Proxy @"accepted") (level accepted) (RCons (Proxy @"gap") (gap current) RNil)

-- | Independent oracle: unbounded integer difference floored at zero.
flooredDifference :: Natural -> Natural -> Natural
flooredDifference targetValue acceptedValue =
  fromInteger (max 0 (toInteger targetValue - toInteger acceptedValue))

-- | Assess one target against one accepted level, forward and by replay, and
-- return the forced forward gap. Fails unless replay reaches the same state.
assessAndReplay :: Natural -> Natural -> IO Gap
assessAndReplay targetValue acceptedValue = do
  let seed = (Tracking, levelRegs acceptedValue 0)
  case stepEither levelMachine seed (Assess (level targetValue)) of
    Left failure -> fail ("step failed: " <> show failure)
    Right (vertex, registers, events) -> do
      forward <- evaluate (registers ! gapIx)
      _ <- evaluate (registers ! acceptedIx)
      _ <- evaluate (length (show events))
      case applyEventsEither levelMachine seed events of
        Left failure -> fail ("replay failed: " <> show failure)
        Right (replayedVertex, replayed) -> do
          replayedVertex `shouldBe` vertex
          replayed ! gapIx `shouldBe` forward
          replayed ! acceptedIx `shouldBe` registers ! acceptedIx
      pure forward

-- * Controls (Milestone 3) -------------------------------------------------

-- | A bounded smart-constructor type. Its owner could call 'naturalWitness'
-- here, because the constructor is in scope, but the type cannot satisfy the
-- declaration contract: the conformance check rejects it.
newtype Percent = Percent Natural
  deriving stock (Eq, Show)

validPercent :: Percent -> Bool
validPercent (Percent value) = value <= 100

wronglyDeclaredPercent :: NaturalWitness Percent
wronglyDeclaredPercent = naturalWitness

-- | A type with only a 'Num' instance and no 'Natural' representation.
newtype Score = Score Int
  deriving stock (Eq, Ord, Show)
  deriving newtype (Num)

-- | A one-hop projection whose result is a 'Natural', used to check that a
-- projected write stays rejected when wrapped in a conversion.
data FlagWeight

instance FieldProjection FlagWeight where
  type FieldName FlagWeight = "weight"
  type FieldOwner FlagWeight = Bool
  type FieldResult FlagWeight = Natural
  fieldShapeId _ = "test.flag-weight.v1"
  projectFieldValue _ flag = if flag then 1 else 0

type ProjectedRegs = '[ '("flag", Bool), '("gap", Gap)]

projectedWriteMachine ::
  SymTransducer (HsPred ProjectedRegs LevelCmd) ProjectedRegs LevelVertex LevelCmd LevelEvent
projectedWriteMachine =
  SymTransducer
    { edgesOut = \Tracking ->
        [ Edge
            (PInCtor assessCtor)
            ( USet
                (IS IZ)
                (buildNatural gapWitness (regProj (fieldWitness @FlagWeight) ZIdx))
            )
            []
            Tracking
            Live
        ],
      initial = Tracking,
      initialRegs = RCons (Proxy @"flag") False (RCons (Proxy @"gap") (gap 0) RNil),
      isFinal = const True
    }

-- | Assert that evaluation raises 'Underflow'.
shouldUnderflow :: (Show a) => a -> Expectation
shouldUnderflow value = do
  result <- try (evaluate value)
  case result of
    Left Underflow -> pure ()
    Left other -> expectationFailure ("expected Underflow, got " <> show other)
    Right forced -> expectationFailure ("expected Underflow, got " <> show forced)

spec :: Spec
spec = do
  levelSpec
  controlSpec
  historySpec
  describe "Count increment end to end (IR-10)" $ do
    it "validates with default options" $
      validateTransducer defaultValidationOptions counterMachine `shouldSatisfy` null

    it "counts 0, 1, 2, 0 across increment, increment, reset" $ do
      (counts, events) <- runCounter [Increment, Increment, Reset]
      (count 0 : counts) `shouldBe` map count [0, 1, 2, 0]
      events `shouldBe` [Incremented (count 1), Incremented (count 2), WasReset]

    it "replays every prefix of the history to the forward state" $ do
      (counts, events) <- runCounter [Increment, Increment, Reset]
      let expected = count 0 : counts
      sequence_
        [ case applyEventsEither counterMachine (Counting, countRegs 0) (take prefix events) of
            Left failure -> expectationFailure ("prefix " <> show prefix <> ": " <> show failure)
            Right (vertex, registers) -> do
              vertex `shouldBe` Counting
              registers ! countIx `shouldBe` expected !! prefix
        | prefix <- [0 .. length events]
        ]

    it "rejects a tampered derived count on replay" $
      isLeft (applyEventsEither counterMachine (Counting, countRegs 0) [Incremented (count 7)])
        `shouldBe` True

    it "proves for every count that the written value is greater" $ do
      let claim =
            PCmp
              CmpGt
              (readNatural countWitness incrementTerm)
              (readNatural countWitness (TReg countIx)) ::
              HsPred CountRegs CounterCmd
      predicateTranslationReport claim `shouldBe` ExactTranslation
      verifyPredicate claim `shouldReturn` VerifiedSatisfiable
      verifyPredicate (PNot claim) `shouldReturn` VerifiedUnsatisfiable

    it "proves for every count that the written value differs by exactly one" $ do
      let claim =
            PEq
              (readNatural countWitness incrementTerm)
              (tadd (readNatural countWitness (TReg countIx)) (lit 1)) ::
              HsPred CountRegs CounterCmd
      verifyPredicate claim `shouldReturn` VerifiedSatisfiable
      verifyPredicate (PNot claim) `shouldReturn` VerifiedUnsatisfiable

    it "rebuilds a wrapper register and command from a solver witness" $ do
      let predicate =
            PAnd
              (PInCtor incrementCtor)
              (PEq (readNatural countWitness (TReg countIx)) (lit (5 :: Natural))) ::
              HsPred CountRegs CounterCmd
      case symSatExt predicate of
        Nothing -> expectationFailure "expected a witness"
        Just (registers, command) -> do
          registers ! countIx `shouldBe` count 5
          command `shouldBe` Increment
          case stepEither counterMachine (Counting, registers) command of
            Left failure -> expectationFailure (show failure)
            Right (_, stepped, _) -> stepped ! countIx `shouldBe` count 6

levelSpec :: Spec
levelSpec = describe "Level subtraction and explicit gap (IR-10)" $ do
  let assessed = PInCtor assessCtor :: HsPred LevelRegs LevelCmd
      t = readNatural levelWitness (targetOf assessCtor)
      h = readNatural levelWitness (TReg acceptedIx)
      g = readNatural gapWitness (gapTerm assessCtor)
      zero = lit (0 :: Natural)
      exact predicate = do
        predicateTranslationReport (PAnd assessed predicate) `shouldBe` ExactTranslation
        verifyPredicate (PAnd assessed predicate) `shouldReturn` VerifiedUnsatisfiable

  it "validates with default options" $
    validateTransducer defaultValidationOptions levelMachine `shouldSatisfy` null

  it "computes 5 - 3, 3 - 3, 2 - 3, zero and a 2^130 operand forward and by replay" $ do
    let big = 2 ^ (130 :: Int) :: Natural
        cases = [(5, 3), (3, 3), (2, 3), (0, 0), (0, 5), (big, 3), (2, big), (big, big)]
    sequence_
      [ do
          forward <- assessAndReplay targetValue acceptedValue
          forward `shouldBe` gap (flooredDifference targetValue acceptedValue)
      | (targetValue, acceptedValue) <- cases
      ]

  it "agrees with unbounded Integer arithmetic floored at zero for random pairs" $
    property $
      forAll ((,) <$> choose (0, 2 ^ (140 :: Int)) <*> choose (0, 2 ^ (140 :: Int))) $
        \(targetInteger, acceptedInteger) -> do
          let targetValue = fromInteger targetInteger
              acceptedValue = fromInteger acceptedInteger
          forward <- assessAndReplay targetValue acceptedValue
          forward `shouldBe` gap (fromInteger (max 0 (targetInteger - acceptedInteger)))

  it "proves every operand and the result nonnegative" $
    exact (POr (PCmp CmpLt t zero) (POr (PCmp CmpLt h zero) (PCmp CmpLt g zero)))

  it "proves the gap is zero whenever the target does not exceed the accepted level" $ do
    exact (PAnd (PCmp CmpLe t h) (PNot (PEq g zero)))
    verifyPredicate (PAnd assessed (PAnd (PCmp CmpLe t h) (PEq g zero)))
      `shouldReturn` VerifiedSatisfiable

  it "proves gap plus accepted level is the target whenever the target is higher" $ do
    exact (PAnd (PCmp CmpGt t h) (PNot (PEq (tadd g h) t)))
    verifyPredicate (PAnd assessed (PAnd (PCmp CmpGt t h) (PEq (tadd g h) t)))
      `shouldReturn` VerifiedSatisfiable

  it "falsifies a positive gap for 2 - 3 with a witness that replays to Gap 0" $ do
    let counterexample =
          PAnd
            assessed
            ( PAnd
                (PEq t (lit 2))
                (PAnd (PEq h (lit 3)) (PNot (PCmp CmpGt g zero)))
            )
    verifyPredicate counterexample `shouldReturn` VerifiedSatisfiable
    case symSatExt counterexample of
      Nothing -> expectationFailure "expected a concrete counterexample"
      Just (registers, command) -> do
        command `shouldBe` Assess (level 2)
        registers ! acceptedIx `shouldBe` level 3
        evalPred counterexample registers command `shouldBe` True
        evalTerm (gapTerm assessCtor) registers command `shouldBe` gap 0
        case stepEither levelMachine (Tracking, registers) command of
          Left failure -> expectationFailure (show failure)
          Right (_, stepped, events) -> do
            stepped ! gapIx `shouldBe` gap 0
            events `shouldBe` [Assessed (level 2) (gap 0)]
            case applyEventsEither levelMachine (Tracking, registers) events of
              Left failure -> expectationFailure (show failure)
              Right (_, replayed) -> replayed ! gapIx `shouldBe` gap 0

controlSpec :: Spec
controlSpec = describe "unsupported representations stay conservative (IR-10)" $ do
  it "keeps a derived Num wrapper's own subtraction partial" $ do
    shouldUnderflow (level 2 - level 3)
    shouldUnderflow (evalTerm (tsub (lit (level 2)) (lit (level 3)) :: Term '[] () '[] Level) RNil ())

  it "keeps plain Natural floored and signed Integer subtraction negative" $ do
    evalTerm (tsub (lit (2 :: Natural)) (lit 3) :: Term '[] () '[] Natural) RNil () `shouldBe` 0
    evalTerm (tsub (lit (2 :: Integer)) (lit 3) :: Term '[] () '[] Integer) RNil () `shouldBe` (-1)
    verifyPredicate (PNot (PEq (tsub (lit (2 :: Natural)) (lit 3)) (lit 0)) :: HsPred '[] ())
      `shouldReturn` VerifiedUnsatisfiable
    verifyPredicate (PNot (PEq (tsub (lit (2 :: Integer)) (lit 3)) (lit (-1))) :: HsPred '[] ())
      `shouldReturn` VerifiedUnsatisfiable

  it "does not reinterpret wrapper Num arithmetic as Natural arithmetic" $ do
    let predicate =
          PEq
            (readNatural levelWitness (tsub (TReg acceptedIx) (lit (level 1))))
            (lit 0) ::
            HsPred LevelRegs LevelCmd
    predicateTranslationReport predicate
      `shouldBe` ConservativeOverApproximation
        ( UnsupportedNaturalObservation (naturalWitnessTypeRep levelWitness)
            :| [UnsupportedArithmetic (naturalWitnessTypeRep levelWitness)]
        )
    verifyPredicate predicate `shouldReturn` UnverifiedOpaque

  it "keeps an undeclared Revision and a Num-only Score outside exact arithmetic" $ do
    shouldUnderflow (evalTerm (tsub (lit (revision 2)) (lit (revision 3)) :: Term '[] () '[] Revision) RNil ())
    verifyPredicate
      (PCmp CmpGe (tsub (lit (Score 2)) (lit (Score 3))) (lit (Score 0)) :: HsPred '[] ())
      `shouldReturn` UnverifiedOpaque

  it "keeps an opaque conversion opaque" $ do
    let predicate =
          PEq
            (TApp1 (naturalWitnessToNatural levelWitness) (TReg acceptedIx))
            (lit (3 :: Natural)) ::
            HsPred LevelRegs LevelCmd
    verifyPredicate predicate `shouldReturn` UnverifiedOpaque

  it "accepts the declared wrappers and rejects a bounded type in conformance checks" $ do
    checkNaturalWitnessValue levelWitness (level 7) `shouldBe` Right ()
    checkNaturalWitnessNatural gapWitness (const True) (2 ^ (130 :: Int)) `shouldBe` Right (gap (2 ^ (130 :: Int)))
    checkNaturalWitnessNatural wronglyDeclaredPercent validPercent 50 `shouldBe` Right (Percent 50)
    checkNaturalWitnessNatural wronglyDeclaredPercent validPercent 101
      `shouldBe` Left NaturalWitnessRejectedNatural

  it "still rejects a projected write wrapped in a conversion" $
    validateTransducer defaultValidationOptions projectedWriteMachine
      `shouldSatisfy` any isProjectionPlacementWarning
  where
    isProjectionPlacementWarning warning = case warning of
      ProjectionOutsideGuard {} -> True
      _ -> False

-- * Replay compatibility with plain Natural (Milestone 4) ------------------

-- | The commands that produce 'History.frozenHistory'.
historyCommands :: [History.LedgerCmd]
historyCommands =
  [ History.Deposit 10,
    History.Deposit 5,
    History.Withdraw 7,
    History.Withdraw 20,
    History.Deposit 3
  ]

-- | Replay a log from a seed state and normalize the final registers.
replayNormalized ::
  SymTransducer (HsPred rs History.LedgerCmd) rs History.LedgerVertex History.LedgerCmd History.LedgerEvent ->
  (RegFile rs -> (Natural, Natural)) ->
  (History.LedgerVertex, RegFile rs) ->
  [History.LedgerEvent] ->
  Either String (Natural, Natural)
replayNormalized machine normalize seed events =
  case applyEventsEither machine seed events of
    Left failure -> Left (show failure)
    Right (_, registers) -> Right (normalize registers)

-- | Replay every prefix of the frozen history, then resume each saved prefix
-- state with the remaining suffix.
checkFrozenHistory ::
  SymTransducer (HsPred rs History.LedgerCmd) rs History.LedgerVertex History.LedgerCmd History.LedgerEvent ->
  (RegFile rs -> (Natural, Natural)) ->
  Expectation
checkFrozenHistory machine normalize = do
  let seed = (initial machine, initialRegs machine)
      prefixes = [take size History.frozenHistory | size <- [0 .. length History.frozenHistory]]
  map (replayNormalized machine normalize seed) prefixes
    `shouldBe` map Right History.frozenStates
  sequence_
    [ case applyEventsEither machine seed (take size History.frozenHistory) of
        Left failure -> expectationFailure (show failure)
        Right snapshot ->
          replayNormalized machine normalize snapshot (drop size History.frozenHistory)
            `shouldBe` Right (last History.frozenStates)
    | size <- [0 .. length History.frozenHistory]
    ]

-- | Run the history commands forward and return the emitted log.
forwardLog ::
  SymTransducer (HsPred rs History.LedgerCmd) rs History.LedgerVertex History.LedgerCmd History.LedgerEvent ->
  Either String [History.LedgerEvent]
forwardLog machine = go (initial machine, initialRegs machine) historyCommands
  where
    go _ [] = Right []
    go current (command : rest) =
      case stepEither machine current command of
        Left failure -> Left (show failure)
        Right (vertex, registers, events) -> (events <>) <$> go (vertex, registers) rest

historySpec :: Spec
historySpec = describe "replay compatibility with plain Natural (IR-10)" $ do
  it "confirms the frozen history against the plain machine first" $ do
    forwardLog History.plainLedger `shouldBe` Right History.frozenHistory
    checkFrozenHistory History.plainLedger History.plainNormalize

  it "replays the same history through the wrapped machine to the same values" $ do
    validateTransducer defaultValidationOptions History.wrappedLedger `shouldSatisfy` null
    forwardLog History.wrappedLedger `shouldBe` Right History.frozenHistory
    checkFrozenHistory History.wrappedLedger History.wrappedNormalize

  it "keeps snapshots apart by shape, so a mismatch replays the log instead" $ do
    let plainShape = regFileShapeHash (Proxy @History.PlainRegs)
        wrappedShape = regFileShapeHash (Proxy @History.WrappedRegs)
    plainShape `shouldSatisfy` (/= wrappedShape)
    -- A snapshot saved by the plain machine carries 'plainShape'. The wrapped
    -- machine discards it and replays the whole log instead.
    replayNormalized
      History.wrappedLedger
      History.wrappedNormalize
      (initial History.wrappedLedger, initialRegs History.wrappedLedger)
      History.frozenHistory
      `shouldBe` Right (last History.frozenStates)

  it "verifies a wrapped register output that the plain machine accepts as observed" $ do
    let tampered = case History.frozenHistory of
          first : History.Deposited depositAmount _ : rest -> first : History.Deposited depositAmount 11 : rest
          other -> other
    tampered `shouldSatisfy` (/= History.frozenHistory)
    replayNormalized
      History.plainLedger
      History.plainNormalize
      (initial History.plainLedger, initialRegs History.plainLedger)
      tampered
      `shouldBe` Right (last History.frozenStates)
    case applyEventsEither History.wrappedLedger (initial History.wrappedLedger, initialRegs History.wrappedLedger) tampered of
      Left failure -> replayFailedIndex failure `shouldBe` 1
      Right _ -> expectationFailure "the wrapped machine accepted a tampered register output"

  it "keeps a legacy type's own subtraction" $ do
    let seed = (initial History.legacyMachine, initialRegs History.legacyMachine)
    case stepEither History.legacyMachine seed (History.Deposit 6) of
      Left failure -> expectationFailure (show failure)
      Right (_, registers, events) -> do
        registers ! ZIdx `shouldBe` History.Legacy 2
        fmap ((! ZIdx) . snd) (applyEventsEither History.legacyMachine seed events)
          `shouldBe` Right (History.Legacy 2)

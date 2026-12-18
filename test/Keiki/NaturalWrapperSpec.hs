-- | IR-10: a consumer-owned 'Natural' wrapper supports exact arithmetic
-- through execution, replay, and the solver. Everything here uses only the
-- exposed modules, and the wrappers come from a separate defining module that
-- hides their constructors ("Keiki.Fixtures.NaturalWrappers").
module Keiki.NaturalWrapperSpec (spec) where

import Control.Exception (evaluate)
import Data.Either (isLeft)
import Data.Proxy (Proxy (..))
import GHC.Generics (Generic)
import Keiki.Fixtures.NaturalWrappers
import Keiki.Generics (mkInCtorRecordVia, mkWireCtor0Via, mkWireCtorRecordVia)
import Keiki.Symbolic
import Numeric.Natural (Natural)
import Test.Hspec

-- * Count machine (Milestone 2) ------------------------------------------

type CountRegs = '[ '("count", Count)]

data CounterCmd = Increment | Reset
  deriving stock (Eq, Show, Generic)

data CounterEvent = Incremented {newCount :: Count} | WasReset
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

spec :: Spec
spec = do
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
            Right (_, after, _) -> after ! countIx `shouldBe` count 6

module Keiki.CompositionStatefulSpec (spec) where

import Control.Exception (evaluate)
import Data.Proxy (Proxy (..))
import Data.Text qualified as Text
import GHC.Generics (Generic)
import Keiki.Composition (Composite (..), compose, composeChecked)
import Keiki.Core
import Keiki.Fixtures.ComposeStateful
import Keiki.Fixtures.NaturalWrappers (Gap, Level, gap, gapWitness, level)
import Keiki.Generics (mkInCtorRecordVia, mkWireCtorRecordVia)
import Keiki.NaturalWrapperSpec (LevelCmd (..), LevelEvent (..), LevelVertex (..), levelMachine)
import Keiki.Render.Pretty (prettyPred)
import Keiki.Symbolic (isSingleValuedSym, withSymPred)
import Test.Hspec

showFailure :: (Show e) => Either e a -> Either String a
showFailure = either (Left . show) Right

foldlM' :: (Monad m) => (b -> a -> m b) -> b -> [a] -> m b
foldlM' _ acc [] = pure acc
foldlM' f acc (x : xs) = f acc x >>= \acc' -> foldlM' f acc' xs

-- * Declared Natural wrappers (IR-10) ------------------------------------

-- | A sink that totals the gaps a 'levelMachine' reports, with the same
-- declared wrapper addition the source uses.
type TotalRegs = '[ '("total", Gap)]

data TotalVertex = Totalling
  deriving stock (Eq, Ord, Show, Bounded, Enum)

data TotalOut = Totalled {runningTotal :: Gap}
  deriving stock (Eq, Show, Generic)

type ReportFields = '[ '("target", Level), '("computedGap", Gap)]

assessedIn :: InCtor LevelEvent ReportFields
assessedIn = mkInCtorRecordVia @"Assessed"

acceptedIn :: InCtor LevelEvent ReportFields
acceptedIn = mkInCtorRecordVia @"Accepted"

totalledWire :: WireCtor TotalOut (Gap, ())
totalledWire = mkWireCtorRecordVia @"Totalled"

totalSink :: SymTransducer (HsPred TotalRegs LevelEvent) TotalRegs TotalVertex LevelEvent TotalOut
totalSink =
  SymTransducer
    { edgesOut = \Totalling -> [totalEdge assessedIn, totalEdge acceptedIn],
      initial = Totalling,
      initialRegs = RCons (Proxy @"total") (gap 0) RNil,
      isFinal = const True
    }
  where
    totalEdge inputCtor =
      let total = addNatural gapWitness (TReg ZIdx) (TInpCtorField inputCtor (SIdx ZIdx))
       in Edge
            (PInCtor inputCtor)
            (USet IZ total)
            [pack inputCtor totalledWire (total *: oNil)]
            Totalling
            Live

spec :: Spec
spec = do
  describe "composeChecked levelMachine totalSink (IR-10)" $
    it "agrees with running the source and then the sink after every command" $ do
      let commands = [Assess (level 5), Accept (level 2), Assess (level 1), Accept (level 9), Assess (level 4)]
          runSequentially _ [] = pure []
          runSequentially ((sourceVertex, sourceRegs), (sinkVertex, sinkRegs)) (command : rest) = do
            (sourceVertex', sourceRegs', middle) <- showFailure (stepEither levelMachine (sourceVertex, sourceRegs) command)
            let feed (vertex, regs, outputs) event = do
                  (vertex', regs', emitted) <- showFailure (stepEither totalSink (vertex, regs) event)
                  pure (vertex', regs', outputs <> emitted)
            (sinkVertex', sinkRegs', outputs) <- foldlM' feed (sinkVertex, sinkRegs, []) middle
            later <- runSequentially ((sourceVertex', sourceRegs'), (sinkVertex', sinkRegs')) rest
            pure ((Composite sourceVertex' sinkVertex', sourceRegs' ! SIdx ZIdx, sinkRegs' ! ZIdx, outputs) : later)
          composedRun pipeline = go (initial pipeline, initialRegs pipeline)
            where
              go _ [] = pure []
              go current (command : rest) = do
                (vertex, regs, outputs) <- showFailure (stepEither pipeline current command)
                later <- go (vertex, regs) rest
                pure ((vertex, regs ! SIdx ZIdx, regs ! SIdx (SIdx ZIdx), outputs) : later)
      case composeChecked levelMachine totalSink of
        Left warnings -> expectationFailure ("composition rejected: " <> show warnings)
        Right pipeline -> do
          let expected = runSequentially ((Tracking, initialRegs levelMachine), (Totalling, initialRegs totalSink)) commands
          composedRun pipeline commands `shouldBe` expected
          fmap (map (\(_, _, total, _) -> total)) expected
            `shouldBe` Right [gap 5, gap 7, gap 7, gap 14, gap 14]

  describe "compose counterSource lastValueSink" $
    it "stores the pre-increment count in the sink" $ do
      let pipeline = compose counterSource lastValueSink
      case step pipeline (initial pipeline, initialRegs pipeline) Tick of
        Just (_, regs, outputs) -> do
          readSourceCount regs `shouldBe` 1
          readSinkLast regs `shouldBe` 0
          outputs `shouldBe` [OutVal 0]
        Nothing -> expectationFailure "expected the composed counter step to succeed"

  describe "compose pairSource twoPhaseSink" $
    it "fires phase 1 then phase 2 and ends at phase 2" $ do
      let pipeline = compose pairSource twoPhaseSink
      case step pipeline (initial pipeline, initialRegs pipeline) Go of
        Just (_, regs, outputs) -> do
          readPhase regs `shouldBe` 2
          outputs `shouldBe` [Stage1 10, Stage2 20]
        Nothing -> expectationFailure "expected the composed two-phase step to succeed"

  describe "compose m2aSource wrongOrderSink" $ do
    it "steps via the M2A edge without raising" $ do
      let pipeline = compose m2aSource wrongOrderSink
      result <- evaluate (step pipeline (initial pipeline, initialRegs pipeline) ProduceA)
      case result of
        Just (_, _, outputs) -> outputs `shouldBe` [SawA 5]
        Nothing -> expectationFailure "expected the matching M2A edge to fire"

    it "is safe for symbolic, pretty-printing, and replay walkers" $ do
      let pipeline = compose m2aSource wrongOrderSink
          renderedGuards = map (prettyPred . guard) (edgesOut pipeline (initial pipeline))
      isSingleValuedSym (withSymPred pipeline) `shouldBe` True
      sum (map Text.length renderedGuards) `shouldSatisfy` (> 0)
      case reconstitute pipeline [SawA 5] of
        Just _ -> pure ()
        Nothing -> expectationFailure "expected the valid SawA event to replay"

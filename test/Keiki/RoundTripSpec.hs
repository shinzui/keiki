{-# LANGUAGE BlockArguments #-}

module Keiki.RoundTripSpec (spec) where

import Data.Text (Text)
import Data.Text qualified as Text
import Keiki.Core
import Keiki.Fixtures.BrokenTailCoverage qualified as Broken
import Keiki.Fixtures.CounterPipeline qualified as Counter
import Keiki.Fixtures.EmailDelivery qualified as Email
import Keiki.Fixtures.GapLedger qualified as Ledger
import Keiki.Fixtures.NaturalWrappers (gap, level)
import Keiki.Fixtures.RegisterEmission qualified as Register
import Keiki.Fixtures.SplitCoverage qualified as Split
import Keiki.Fixtures.UserRegistration qualified as User
import Keiki.RoundTrip
import Test.Hspec (Expectation, Spec, describe, expectationFailure, it, shouldBe, shouldSatisfy)
import Test.QuickCheck (Gen, elements, frequency)

spec :: Spec
spec = do
  mapM_ roundTripSpec allFixtures
  teethSpec stateChangingEpsilonFixture
  teethSpec brokenTailCoverageFixture
  teethSpec counterPipelineFixture
  gapLedgerSpec
  describe "validator/teeth agreement" do
    it "classifies the silent transition as StateChangingEpsilon" $
      validateTransducer defaultValidationOptions stateChangingEpsilon
        `shouldSatisfy` any isStateChangingEpsilon
    it "classifies BrokenTailCoverage as HeadUnrecoverable" $
      validateTransducer defaultValidationOptions Broken.brokenTailCoverage
        `shouldSatisfy` any isHeadUnrecoverable

allFixtures :: [RoundTripFixture]
allFixtures =
  [ emailDeliveryFixture,
    userRegistrationFixture,
    registerEmissionFixture,
    splitCoverageFixture,
    gapLedgerFixture
  ]

emailDeliveryFixture :: RoundTripFixture
emailDeliveryFixture =
  RoundTripFixture
    { rtName = "EmailDelivery",
      rtTransducer = Email.emailDelivery,
      rtGenCommand = \_ _ -> Email.SendEmail <$> genSendEmailData,
      rtObserve = observeEmail,
      rtTamperCases = emailTamperCases
    }

genSendEmailData :: Gen Email.SendEmailData
genSendEmailData =
  Email.SendEmailData
    <$> genShortText
    <*> genShortText
    <*> genUTCTime

observeEmail :: Email.EmailVertex -> RegFile Email.EmailRegs -> Text
observeEmail Email.EmailPending _ = "(no slots)"
observeEmail Email.EmailSentVertex regs =
  Text.pack $
    "recipient="
      <> show (regs ! #emailRecipient)
      <> " subject="
      <> show (regs ! #emailSubject)
      <> " sentAt="
      <> show (regs ! #emailSentAt)

emailTamperCases :: [TamperCase Email.EmailEvent]
emailTamperCases =
  [ TamperCase
      { tcName = "drop only event",
        tcMutate = \case
          [_] -> Just []
          _ -> Nothing,
        tcExpect = MustNotSilentlyMatch
      },
    TamperCase
      { tcName = "duplicate event",
        tcMutate = \case
          [event] -> Just [event, event]
          _ -> Nothing,
        tcExpect = MustFailReplay
      }
  ]

userRegistrationFixture :: RoundTripFixture
userRegistrationFixture =
  RoundTripFixture
    { rtName = "UserRegistration",
      rtTransducer = User.userReg,
      rtGenCommand = genUserCommand,
      rtObserve = observeUser,
      rtTamperCases = userTamperCases
    }

genUserCommand :: User.Vertex -> RegFile User.UserRegRegs -> Gen User.UserCmd
genUserCommand User.PotentialCustomer _ =
  frequency
    [ (8, User.StartRegistration <$> genStartRegistrationData),
      (1, User.ConfirmAccount <$> genConfirmAccountData "wrong"),
      (1, User.FulfillGDPRRequest . User.FulfillGDPRRequestData <$> genUTCTime)
    ]
genUserCommand User.RequiresConfirmation regs =
  frequency
    [ (5, User.ConfirmAccount <$> genConfirmAccountData (regs ! #confirmCode)),
      (2, User.ConfirmAccount <$> genConfirmAccountData "wrong"),
      (4, User.ResendConfirmation <$> genResendConfirmationData),
      (2, User.FulfillGDPRRequest . User.FulfillGDPRRequestData <$> genUTCTime)
    ]
genUserCommand User.Confirmed _ =
  frequency
    [ (8, User.FulfillGDPRRequest . User.FulfillGDPRRequestData <$> genUTCTime),
      (1, User.StartRegistration <$> genStartRegistrationData)
    ]
genUserCommand User.Deleted _ = arbitraryUserCommand

genStartRegistrationData :: Gen User.StartRegistrationData
genStartRegistrationData =
  User.StartRegistrationData
    <$> genShortText
    <*> genFromPool ["alpha", "beta", "gamma"]
    <*> genUTCTime

genConfirmAccountData :: Text -> Gen User.ConfirmAccountData
genConfirmAccountData code = User.ConfirmAccountData code <$> genUTCTime

genResendConfirmationData :: Gen User.ResendConfirmationData
genResendConfirmationData =
  User.ResendConfirmationData
    <$> genFromPool ["alpha", "beta", "gamma"]
    <*> genUTCTime

arbitraryUserCommand :: Gen User.UserCmd
arbitraryUserCommand =
  elements [User.FulfillGDPRRequest (User.FulfillGDPRRequestData epoch)]
  where
    epoch = read "1970-01-01 00:00:00 UTC"

observeUser :: User.Vertex -> RegFile User.UserRegRegs -> Text
observeUser User.PotentialCustomer _ = "(no slots)"
observeUser User.RequiresConfirmation regs =
  Text.pack $
    "email="
      <> show (regs ! #email)
      <> " confirmCode="
      <> show (regs ! #confirmCode)
      <> " registeredAt="
      <> show (regs ! #registeredAt)
observeUser User.Confirmed regs =
  observeUser User.RequiresConfirmation regs
    <> Text.pack (" confirmedAt=" <> show (regs ! #confirmedAt))
observeUser User.Deleted regs =
  Text.pack $
    "email="
      <> show (regs ! #email)
      <> " confirmCode="
      <> show (regs ! #confirmCode)
      <> " registeredAt="
      <> show (regs ! #registeredAt)
      <> " deletedAt="
      <> show (regs ! #deletedAt)

userTamperCases :: [TamperCase User.UserEvent]
userTamperCases =
  [ TamperCase
      { tcName = "drop chain tail",
        tcMutate = removeFirstConfirmationEmail,
        tcExpect = MustFailReplay
      },
    TamperCase
      { tcName = "swap chain events",
        tcMutate = swapRegistrationChain,
        tcExpect = MustFailReplay
      },
    TamperCase
      { tcName = "truncate mid-chain",
        tcMutate = truncateAfterRegistrationStarted,
        tcExpect = MustFailReplay
      },
    TamperCase
      { tcName = "duplicate chain head",
        tcMutate = duplicateRegistrationStarted,
        tcExpect = MustFailReplay
      },
    TamperCase
      { tcName = "foreign splice",
        tcMutate = \events -> Just (foreignAccountConfirmed : events),
        tcExpect = MustFailReplay
      }
  ]

removeFirstConfirmationEmail :: [User.UserEvent] -> Maybe [User.UserEvent]
removeFirstConfirmationEmail = \case
  [] -> Nothing
  User.ConfirmationEmailSent _ : rest -> Just rest
  event : rest -> (event :) <$> removeFirstConfirmationEmail rest

swapRegistrationChain :: [User.UserEvent] -> Maybe [User.UserEvent]
swapRegistrationChain = \case
  first@(User.RegistrationStarted _) : second@(User.ConfirmationEmailSent _) : rest ->
    Just (second : first : rest)
  event : rest -> (event :) <$> swapRegistrationChain rest
  [] -> Nothing

truncateAfterRegistrationStarted :: [User.UserEvent] -> Maybe [User.UserEvent]
truncateAfterRegistrationStarted = go []
  where
    go _ [] = Nothing
    go prefix (event@(User.RegistrationStarted _) : _) =
      Just (reverse (event : prefix))
    go prefix (event : rest) = go (event : prefix) rest

duplicateRegistrationStarted :: [User.UserEvent] -> Maybe [User.UserEvent]
duplicateRegistrationStarted = \case
  first@(User.RegistrationStarted _) : second@(User.ConfirmationEmailSent _) : rest ->
    Just (first : second : first : rest)
  event : rest -> (event :) <$> duplicateRegistrationStarted rest
  [] -> Nothing

foreignAccountConfirmed :: User.UserEvent
foreignAccountConfirmed =
  User.AccountConfirmed
    User.AccountConfirmedData
      { email = "foreign@example.test",
        confirmCode = "foreign-code",
        at = read "1970-01-01 00:00:00 UTC"
      }

brokenTailCoverageFixture :: RoundTripFixture
brokenTailCoverageFixture =
  RoundTripFixture
    { rtName = "BrokenTailCoverage",
      rtTransducer = Broken.brokenTailCoverage,
      rtGenCommand = \_ _ ->
        Broken.Provision
          <$> (Broken.ProvisionData <$> genShortText <*> elements [0 .. 20]),
      rtObserve = observeBrokenTailCoverage,
      rtTamperCases = []
    }

observeBrokenTailCoverage :: Broken.BrokenVertex -> RegFile Broken.BrokenRegs -> Text
observeBrokenTailCoverage Broken.BtcIdle _ = "(no slots)"
observeBrokenTailCoverage Broken.BtcProvisioned regs =
  Text.pack $
    "owner="
      <> show (regs ! #owner)
      <> " quota="
      <> show (regs ! #quota)

registerEmissionFixture :: RoundTripFixture
registerEmissionFixture =
  RoundTripFixture
    { rtName = "RegisterEmission",
      rtTransducer = Register.registerEmission,
      rtGenCommand = genRegisterCommand,
      rtObserve = observeRegister,
      rtTamperCases =
        [ TamperCase
            { tcName = "truncate mid-chain",
              tcMutate = truncateAfterClosed,
              tcExpect = MustFailReplay
            }
        ]
    }

genRegisterCommand :: Register.RegisterVertex -> RegFile Register.RegisterEmissionRegs -> Gen Register.RegisterCmd
genRegisterCommand Register.Fresh _ =
  frequency
    [ (8, Register.Open <$> genShortText),
      (1, Register.Add <$> elements [-10 .. 10]),
      (1, pure Register.Close)
    ]
genRegisterCommand Register.Active _ =
  frequency
    [ (5, Register.Add <$> elements [-10 .. 10]),
      (5, pure Register.Close),
      (1, Register.Open <$> genShortText)
    ]
genRegisterCommand Register.Finished _ = pure Register.Close

observeRegister :: Register.RegisterVertex -> RegFile Register.RegisterEmissionRegs -> Text
observeRegister Register.Fresh _ = "(initial)"
observeRegister state regs =
  Text.pack $
    show state
      <> " owner="
      <> show (regs ! #owner)
      <> " total="
      <> show (regs ! #total)

truncateAfterClosed :: [Register.RegisterEvent] -> Maybe [Register.RegisterEvent]
truncateAfterClosed = go []
  where
    go _ [] = Nothing
    go prefix (event@(Register.Closed _) : _) = Just (reverse (event : prefix))
    go prefix (event : rest) = go (event : prefix) rest

splitCoverageFixture :: RoundTripFixture
splitCoverageFixture =
  RoundTripFixture
    { rtName = "SplitCoverage.fixed",
      rtTransducer = Split.splitCoverageFixed,
      rtGenCommand = \_ _ ->
        Split.Begin
          <$> elements [-10 .. 10]
          <*> elements [-10 .. 10]
          <*> elements [-10 .. 10],
      rtObserve = \state _ -> Text.pack (show state),
      rtTamperCases =
        [ TamperCase
            { tcName = "truncate mid-chain",
              tcMutate = \case
                Split.OutABC a b c : _ -> Just [Split.OutABC a b c]
                _ -> Nothing,
              tcExpect = MustFailReplay
            }
        ]
    }

counterPipelineFixture :: RoundTripFixture
counterPipelineFixture =
  RoundTripFixture
    { rtName = "CounterPipeline.stageA (derived-only output)",
      rtTransducer = Counter.stageA,
      rtGenCommand = \_ _ -> Counter.MsgA <$> elements [0 .. 20],
      rtObserve = \Counter.StageVertex regs ->
        Text.pack ("regA=" <> show (regs ! #regA)),
      rtTamperCases = []
    }

isStateChangingEpsilon :: TransducerValidationWarning s -> Bool
isStateChangingEpsilon StateChangingEpsilon {} = True
isStateChangingEpsilon _ = False

isHeadUnrecoverable :: TransducerValidationWarning s -> Bool
isHeadUnrecoverable HeadUnrecoverable {} = True
isHeadUnrecoverable _ = False

data EpsilonVertex = EpsilonStart | EpsilonDone
  deriving (Eq, Ord, Show, Enum, Bounded)

data EpsilonCommand = EpsilonAdvance
  deriving (Eq, Show)

stateChangingEpsilonFixture :: RoundTripFixture
stateChangingEpsilonFixture =
  RoundTripFixture
    { rtName = "StateChangingEpsilon",
      rtTransducer = stateChangingEpsilon,
      rtGenCommand = \_ _ -> pure EpsilonAdvance,
      rtObserve = \state _ -> Text.pack (show state),
      rtTamperCases = []
    }

stateChangingEpsilon :: SymTransducer (HsPred '[] EpsilonCommand) '[] EpsilonVertex EpsilonCommand ()
stateChangingEpsilon =
  SymTransducer
    { initial = EpsilonStart,
      initialRegs = RNil,
      isFinal = (== EpsilonDone),
      edgesOut = \case
        EpsilonStart ->
          [ Edge
              { guard = PTop,
                update = UKeep,
                output = [],
                target = EpsilonDone,
                mode = Live
              }
          ]
        EpsilonDone -> []
    }

-- * Declared Natural wrappers (IR-10) ------------------------------------

gapLedgerFixture :: RoundTripFixture
gapLedgerFixture =
  RoundTripFixture
    { rtName = "GapLedger (IR-10)",
      rtTransducer = Ledger.gapLedger,
      rtGenCommand = \_ _ -> do
        targetValue <- elements ([0 .. 6] <> [2 ^ (70 :: Int)])
        elements [Ledger.Assess (level targetValue), Ledger.Accept (level targetValue)],
      rtObserve = observeLedger,
      rtTamperCases =
        [ TamperCase
            { tcName = "corrupt the head gap",
              tcMutate = \case
                Ledger.Assessed target computed : rest -> Just (Ledger.Assessed target (computed + 1) : rest)
                _ -> Nothing,
              tcExpect = MustFailReplay
            }
        ]
    }

observeLedger :: Ledger.LedgerVertex -> RegFile Ledger.LedgerRegs -> Text
observeLedger Ledger.Tracking regs =
  Text.pack
    ( "accepted="
        <> show (regs ! Ledger.acceptedIx)
        <> " gap="
        <> show (regs ! Ledger.gapIx)
    )

-- | Forward-run a command list and return every complete command boundary:
-- the events emitted so far and the settled forward state.
ledgerBoundaries ::
  [Ledger.LedgerCmd] ->
  Either String [([Ledger.LedgerEvent], Ledger.LedgerVertex, RegFile Ledger.LedgerRegs)]
ledgerBoundaries = go (Ledger.Tracking, Ledger.ledgerRegs 0 0) []
  where
    go _ _ [] = Right []
    go seed events (command : rest) =
      case stepEither Ledger.gapLedger seed command of
        Left failure -> Left (show failure)
        Right (vertex, registers, emitted) -> do
          let events' = events <> emitted
          later <- go (vertex, registers) events' rest
          Right ((events', vertex, registers) : later)

-- | Consume events one at a time with streaming replay.
streamLedger ::
  (Ledger.LedgerVertex, RegFile Ledger.LedgerRegs) ->
  [Ledger.LedgerEvent] ->
  Either (Int, ReplayStepFailure Ledger.LedgerVertex Ledger.LedgerEvent) (InFlight Ledger.LedgerVertex Ledger.LedgerEvent, RegFile Ledger.LedgerRegs)
streamLedger (vertex, registers) = go 0 (Settled vertex, registers)
  where
    go _ state [] = Right state
    go index (wrapper, regs) (event : rest) =
      case applyEventStreamingEither Ledger.gapLedger wrapper regs event of
        Left failure -> Left (index, failure)
        Right next -> go (index + 1) next rest

shouldObserveLedger :: RegFile Ledger.LedgerRegs -> RegFile Ledger.LedgerRegs -> Expectation
shouldObserveLedger actual expected =
  observeLedger Ledger.Tracking actual `shouldBe` observeLedger Ledger.Tracking expected

gapLedgerSpec :: Spec
gapLedgerSpec = describe "GapLedger replay boundaries (IR-10)" do
  let commands =
        [ Ledger.Assess (level 5),
          Ledger.Accept (level 2),
          Ledger.Assess (level 1),
          Ledger.Accept (level 7),
          Ledger.Assess (level 9)
        ]
      seed = (Ledger.Tracking, Ledger.ledgerRegs 0 0)

  it "matches strict and streaming replay at every complete command boundary" $
    case ledgerBoundaries commands of
      Left failure -> expectationFailure failure
      Right boundaries ->
        sequence_
          [ do
              case applyEventsEither Ledger.gapLedger seed events of
                Left failure -> expectationFailure (show failure)
                Right (replayedVertex, replayed) -> do
                  replayedVertex `shouldBe` vertex
                  replayed `shouldObserveLedger` registers
              case streamLedger seed events of
                Left failure -> expectationFailure (show failure)
                Right (wrapper, replayed) -> do
                  wrapper `shouldBe` Settled vertex
                  replayed `shouldObserveLedger` registers
          | (events, vertex, registers) <- boundaries
          ]

  it "computes the grouped write's gap from the level it replaces" $
    case ledgerBoundaries [Ledger.Accept (level 2), Ledger.Accept (level 5)] of
      Right [_, (events, _, registers)] -> do
        events `shouldBe` [Ledger.Accepted (level 2) (gap 2), Ledger.Accepted (level 5) (gap 3)]
        registers ! Ledger.acceptedIx `shouldBe` level 5
        registers ! Ledger.gapIx `shouldBe` gap 3
        fmap (observeLedger Ledger.Tracking . snd) (applyEventsEither Ledger.gapLedger seed events)
          `shouldBe` Right (observeLedger Ledger.Tracking registers)
      other -> expectationFailure ("unexpected forward run: " <> show (fmap (fmap (\(e, _, _) -> e)) other))

  it "holds a split multi-event output in flight and rejects it as truncated" $ do
    let head' = [Ledger.Assessed (level 5) (gap 5)]
    fmap fst (streamLedger seed head')
      `shouldBe` Right (InFlight Ledger.Tracking [Ledger.GapNoted (gap 5)])
    case applyEventsEither Ledger.gapLedger seed head' of
      Left failure -> do
        replayFailedIndex failure `shouldBe` 1
        replayFailureReason failure `shouldBe` ReplayLogTruncated [Ledger.GapNoted (gap 5)]
      Right _ -> expectationFailure "a truncated multi-event output replayed"

  it "rejects a corrupted derived gap at the head event" $
    case applyEventsEither Ledger.gapLedger seed [Ledger.Assessed (level 5) (gap 4), Ledger.GapNoted (gap 4)] of
      Left failure -> do
        replayFailedIndex failure `shouldBe` 0
        replayFailureReason failure `shouldSatisfy` \case
          ReplayEventFailed (ReplayNoInvertingEdge Ledger.Tracking _) -> True
          _ -> False
      Right _ -> expectationFailure "a corrupted gap replayed"

  it "rejects a corrupted tail gap at the tail event" $
    case applyEventsEither Ledger.gapLedger seed [Ledger.Assessed (level 5) (gap 5), Ledger.GapNoted (gap 6)] of
      Left failure -> do
        replayFailedIndex failure `shouldBe` 1
        replayFailureReason failure
          `shouldBe` ReplayEventFailed
            (ReplayQueueMismatch Ledger.Tracking (Ledger.GapNoted (gap 6)) [Ledger.GapNoted (gap 5)])
      Right _ -> expectationFailure "a corrupted tail replayed"

  it "flags and fails a command recoverable only from its gap or tail" $ do
    validateTransducer defaultValidationOptions Ledger.gapLedgerHeadUnrecoverable
      `shouldSatisfy` any isHeadUnrecoverable
    case stepEither Ledger.gapLedgerHeadUnrecoverable seed (Ledger.Assess (level 5)) of
      Left failure -> expectationFailure (show failure)
      Right (_, _, events) ->
        case applyEventsEither Ledger.gapLedgerHeadUnrecoverable seed events of
          Left failure -> do
            replayFailedIndex failure `shouldBe` 0
            replayFailureReason failure `shouldSatisfy` \case
              ReplayEventFailed (ReplayNoInvertingEdge Ledger.Tracking _) -> True
              _ -> False
          Right _ -> expectationFailure "an unrecoverable command replayed"

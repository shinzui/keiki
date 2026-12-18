-- | IR-10 replay-compatibility fixture: one command type, one event type and a
-- frozen event history, replayed through a plain 'Natural' machine and through
-- a machine whose registers are declared wrappers.
--
-- Every command and event field is 'Natural'. The wrapped machine converts
-- only at the register boundary: 'buildNatural' when it writes a register and
-- 'readNatural' when an output needs a register's value. The frozen history
-- and the expected state after every prefix are literals written by hand and
-- first confirmed against the plain machine.
module Keiki.Fixtures.NaturalHistory
  ( -- * Shared command and event types
    LedgerCmd (..),
    LedgerEvent (..),
    LedgerVertex (..),

    -- * Plain Natural machine
    PlainRegs,
    plainLedger,
    plainNormalize,

    -- * Wrapped machine
    WrappedRegs,
    wrappedLedger,
    wrappedNormalize,

    -- * Frozen history
    frozenHistory,
    frozenStates,

    -- * Legacy custom Num regression
    Legacy (..),
    LegacyRegs,
    legacyMachine,
  )
where

import Data.Proxy (Proxy (..))
import Data.Text qualified as Text
import GHC.Generics (Generic)
import Keiki.Core
import Keiki.Fixtures.NaturalWrappers
import Keiki.Generics (mkInCtorRecordVia, mkWireCtorRecordVia)
import Keiki.Shape (CanonicalTypeName (..))
import Numeric.Natural (Natural)

data LedgerCmd
  = Deposit {amount :: Natural}
  | Withdraw {amount :: Natural}
  deriving stock (Eq, Show, Generic)

-- | Each event repeats the command amount and reports the balance before the
-- command, read from a register.
data LedgerEvent
  = Deposited {amount :: Natural, previousBalance :: Natural}
  | Withdrew {amount :: Natural, previousBalance :: Natural}
  deriving stock (Eq, Show, Generic)

data LedgerVertex = Open
  deriving stock (Eq, Ord, Show, Bounded, Enum)

type AmountFields = '[ '("amount", Natural)]

depositCtor :: InCtor LedgerCmd AmountFields
depositCtor = mkInCtorRecordVia @"Deposit"

withdrawCtor :: InCtor LedgerCmd AmountFields
withdrawCtor = mkInCtorRecordVia @"Withdraw"

depositedWire :: WireCtor LedgerEvent (Natural, (Natural, ()))
depositedWire = mkWireCtorRecordVia @"Deposited"

withdrewWire :: WireCtor LedgerEvent (Natural, (Natural, ()))
withdrewWire = mkWireCtorRecordVia @"Withdrew"

amountOf :: InCtor LedgerCmd AmountFields -> Term rs LedgerCmd AmountFields Natural
amountOf inputCtor = TInpCtorField inputCtor ZIdx

-- * Plain Natural machine ---------------------------------------------------

type PlainRegs = '[ '("balance", Natural), '("withdrawn", Natural)]

plainLedger :: SymTransducer (HsPred PlainRegs LedgerCmd) PlainRegs LedgerVertex LedgerCmd LedgerEvent
plainLedger =
  SymTransducer
    { edgesOut = \Open ->
        [ Edge
            (PInCtor depositCtor)
            (USet IZ (tadd (TReg balance) (amountOf depositCtor)))
            [pack depositCtor depositedWire (amountOf depositCtor *: TReg balance *: oNil)]
            Open
            Live,
          Edge
            (PInCtor withdrawCtor)
            ( combine
                (USet IZ (tsub (TReg balance) (amountOf withdrawCtor)))
                (USet (IS IZ) (tadd (TReg withdrawn) (amountOf withdrawCtor)))
            )
            [pack withdrawCtor withdrewWire (amountOf withdrawCtor *: TReg balance *: oNil)]
            Open
            Live
        ],
      initial = Open,
      initialRegs = RCons (Proxy @"balance") 0 (RCons (Proxy @"withdrawn") 0 RNil),
      isFinal = const True
    }
  where
    balance = ZIdx
    withdrawn = SIdx ZIdx

plainNormalize :: RegFile PlainRegs -> (Natural, Natural)
plainNormalize registers = (registers ! ZIdx, registers ! SIdx ZIdx)

-- * Wrapped machine ---------------------------------------------------------

type WrappedRegs = '[ '("balance", Level), '("withdrawn", Count)]

wrappedLedger :: SymTransducer (HsPred WrappedRegs LedgerCmd) WrappedRegs LedgerVertex LedgerCmd LedgerEvent
wrappedLedger =
  SymTransducer
    { edgesOut = \Open ->
        [ Edge
            (PInCtor depositCtor)
            (USet IZ (buildNatural levelWitness (tadd balance (amountOf depositCtor))))
            [pack depositCtor depositedWire (amountOf depositCtor *: balance *: oNil)]
            Open
            Live,
          Edge
            (PInCtor withdrawCtor)
            ( combine
                (USet IZ (buildNatural levelWitness (tsub balance (amountOf withdrawCtor))))
                (USet (IS IZ) (buildNatural countWitness (tadd withdrawn (amountOf withdrawCtor))))
            )
            [pack withdrawCtor withdrewWire (amountOf withdrawCtor *: balance *: oNil)]
            Open
            Live
        ],
      initial = Open,
      initialRegs = RCons (Proxy @"balance") (level 0) (RCons (Proxy @"withdrawn") (count 0) RNil),
      isFinal = const True
    }
  where
    balance :: Term WrappedRegs LedgerCmd ifs Natural
    balance = readNatural levelWitness (TReg ZIdx)
    withdrawn :: Term WrappedRegs LedgerCmd ifs Natural
    withdrawn = readNatural countWitness (TReg (SIdx ZIdx))

wrappedNormalize :: RegFile WrappedRegs -> (Natural, Natural)
wrappedNormalize registers =
  ( naturalWitnessToNatural levelWitness (registers ! ZIdx),
    naturalWitnessToNatural countWitness (registers ! SIdx ZIdx)
  )

-- * Frozen history ----------------------------------------------------------

-- | Written by hand. Do not regenerate it from either machine.
frozenHistory :: [LedgerEvent]
frozenHistory =
  [ Deposited 10 0,
    Deposited 5 10,
    Withdrew 7 15,
    Withdrew 20 8,
    Deposited 3 0
  ]

-- | The expected @(balance, withdrawn)@ after each prefix of 'frozenHistory',
-- starting with the empty prefix. The fourth event withdraws more than the
-- balance, so the balance floors at zero.
frozenStates :: [(Natural, Natural)]
frozenStates = [(0, 0), (10, 0), (15, 0), (8, 7), (0, 27), (3, 27)]

-- * Legacy custom Num regression -------------------------------------------

-- | A legacy type whose own 'Num' subtraction is the absolute difference. It is
-- never declared, so Keiki keeps using its own instance: the arithmetic of an
-- existing machine over this type must not change silently.
newtype Legacy = Legacy Natural
  deriving stock (Eq, Ord, Show)

instance Num Legacy where
  Legacy left + Legacy right = Legacy (left + right)
  Legacy left - Legacy right
    | left >= right = Legacy (left - right)
    | otherwise = Legacy (right - left)
  Legacy left * Legacy right = Legacy (left * right)
  abs = id
  signum (Legacy value) = Legacy (signum value)
  fromInteger = Legacy . fromInteger

instance CanonicalTypeName Legacy where
  canonicalTypeName _ = Text.pack "Legacy-v1"

type LegacyRegs = '[ '("distance", Legacy)]

data LegacyEvent = Moved {movedBy :: Natural, distance :: Legacy}
  deriving stock (Eq, Show, Generic)

legacyMachine :: SymTransducer (HsPred LegacyRegs LedgerCmd) LegacyRegs LedgerVertex LedgerCmd LegacyEvent
legacyMachine =
  SymTransducer
    { edgesOut = \Open ->
        [ Edge
            (PInCtor depositCtor)
            (USet IZ (tsub (TReg ZIdx) (TApp1 Legacy (amountOf depositCtor))))
            [pack depositCtor movedWire (amountOf depositCtor *: tsub (TReg ZIdx) (TApp1 Legacy (amountOf depositCtor)) *: oNil)]
            Open
            Live
        ],
      initial = Open,
      initialRegs = RCons (Proxy @"distance") (Legacy 4) RNil,
      isFinal = const True
    }
  where
    movedWire :: WireCtor LegacyEvent (Natural, (Legacy, ()))
    movedWire = mkWireCtorRecordVia @"Moved"

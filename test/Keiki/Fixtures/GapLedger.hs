-- | IR-10 replay fixture: a declared 'Level' and 'Gap' machine with a
-- multi-event output, a grouped write, and a deliberately unrecoverable
-- variant.
--
-- 'Assess' emits a head event carrying the target and the computed gap, then a
-- tail event repeating the gap. 'Accept' moves the accepted level and records
-- the gap against the level it replaces in one grouped write, so a replay that
-- read the updated level would compute a zero gap instead.
module Keiki.Fixtures.GapLedger
  ( LedgerRegs,
    LedgerCmd (..),
    LedgerEvent (..),
    LedgerVertex (..),
    gapLedger,
    gapLedgerHeadUnrecoverable,
    ledgerRegs,
    acceptedIx,
    gapIx,
  )
where

import Data.Proxy (Proxy (..))
import GHC.Generics (Generic)
import Keiki.Core
import Keiki.Fixtures.NaturalWrappers
import Keiki.Generics (mkInCtorRecordVia, mkWireCtorRecordVia)
import Numeric.Natural (Natural)

type LedgerRegs = '[ '("accepted", Level), '("gap", Gap)]

data LedgerCmd
  = Assess {target :: Level}
  | Accept {target :: Level}
  deriving stock (Eq, Show, Generic)

data LedgerEvent
  = Assessed Level Gap
  | GapNoted Gap
  | Accepted Level Gap
  | GapOnly Gap
  | TargetNoted Level
  deriving stock (Eq, Show, Generic)

data LedgerVertex = Tracking
  deriving stock (Eq, Ord, Show, Bounded, Enum)

type TargetFields = '[ '("target", Level)]

assessCtor :: InCtor LedgerCmd TargetFields
assessCtor = mkInCtorRecordVia @"Assess"

acceptCtor :: InCtor LedgerCmd TargetFields
acceptCtor = mkInCtorRecordVia @"Accept"

assessedWire :: WireCtor LedgerEvent (Level, (Gap, ()))
assessedWire = mkWireCtorRecordVia @"Assessed"

gapNotedWire :: WireCtor LedgerEvent (Gap, ())
gapNotedWire = mkWireCtorRecordVia @"GapNoted"

acceptedWire :: WireCtor LedgerEvent (Level, (Gap, ()))
acceptedWire = mkWireCtorRecordVia @"Accepted"

gapOnlyWire :: WireCtor LedgerEvent (Gap, ())
gapOnlyWire = mkWireCtorRecordVia @"GapOnly"

targetNotedWire :: WireCtor LedgerEvent (Level, ())
targetNotedWire = mkWireCtorRecordVia @"TargetNoted"

acceptedIx :: Index LedgerRegs Level
acceptedIx = ZIdx

gapIx :: Index LedgerRegs Gap
gapIx = SIdx ZIdx

targetOf :: InCtor LedgerCmd TargetFields -> Term LedgerRegs LedgerCmd TargetFields Level
targetOf inputCtor = TInpCtorField inputCtor ZIdx

gapTerm :: InCtor LedgerCmd TargetFields -> Term LedgerRegs LedgerCmd TargetFields Gap
gapTerm inputCtor =
  buildNatural
    gapWitness
    ( tsub
        (readNatural levelWitness (targetOf inputCtor))
        (readNatural levelWitness (TReg acceptedIx))
    )

acceptEdge :: Edge (HsPred LedgerRegs LedgerCmd) LedgerRegs LedgerCmd LedgerEvent LedgerVertex
acceptEdge =
  Edge
    (PInCtor acceptCtor)
    (combine (USet IZ (targetOf acceptCtor)) (USet (IS IZ) (gapTerm acceptCtor)))
    [pack acceptCtor acceptedWire (targetOf acceptCtor *: gapTerm acceptCtor *: oNil)]
    Tracking
    Live

gapLedger ::
  SymTransducer (HsPred LedgerRegs LedgerCmd) LedgerRegs LedgerVertex LedgerCmd LedgerEvent
gapLedger =
  SymTransducer
    { edgesOut = \Tracking ->
        [ Edge
            (PInCtor assessCtor)
            (USet (IS IZ) (gapTerm assessCtor))
            [ pack assessCtor assessedWire (targetOf assessCtor *: gapTerm assessCtor *: oNil),
              pack assessCtor gapNotedWire (gapTerm assessCtor *: oNil)
            ]
            Tracking
            Live,
          acceptEdge
        ],
      initial = Tracking,
      initialRegs = ledgerRegs 0 0,
      isFinal = const True
    }

-- | The same machine with 'Assess' recoverable only from its derived gap and
-- its tail: the head no longer carries the target directly.
gapLedgerHeadUnrecoverable ::
  SymTransducer (HsPred LedgerRegs LedgerCmd) LedgerRegs LedgerVertex LedgerCmd LedgerEvent
gapLedgerHeadUnrecoverable =
  gapLedger
    { edgesOut = \Tracking ->
        [ Edge
            (PInCtor assessCtor)
            (USet (IS IZ) (gapTerm assessCtor))
            [ pack assessCtor gapOnlyWire (gapTerm assessCtor *: oNil),
              pack assessCtor targetNotedWire (targetOf assessCtor *: oNil)
            ]
            Tracking
            Live,
          acceptEdge
        ]
    }

ledgerRegs :: Natural -> Natural -> RegFile LedgerRegs
ledgerRegs accepted current =
  RCons (Proxy @"accepted") (level accepted) (RCons (Proxy @"gap") (gap current) RNil)

-- | Consumer-owned 'Natural' wrappers for the IR-10 tests. This module plays
-- the role of the wrappers' defining module: it keeps every data constructor
-- private and exports only the types, their declared 'NaturalWitness' values,
-- and smart functions. Code outside this module therefore cannot issue a
-- second declaration, because GHC solves @Coercible Count Natural@ only where
-- the constructor is in scope.
--
-- 'Sym' is derived through 'Natural' with @deriving newtype@, which needs
-- @UndecidableInstances@ (a default extension of this package), so
-- 'Keiki.Symbolic.symSatExt' can rebuild registers holding these wrappers.
module Keiki.Fixtures.NaturalWrappers
  ( Count,
    countWitness,
    count,
    Level,
    levelWitness,
    level,
    Gap,
    gapWitness,
    gap,
    Revision,
    revision,
  )
where

import Data.Text qualified as Text
import Keiki.Shape (CanonicalTypeName (..))
import Keiki.Symbolic (NaturalWitness, Sym, naturalWitness)
import Numeric.Natural (Natural)

-- Snapshot shape names are application-owned. Each wrapper gets its own name,
-- so a register file of 'Level' never matches one of plain 'Natural' or 'Gap'.

instance CanonicalTypeName Count where
  canonicalTypeName _ = Text.pack "Count-v1"

instance CanonicalTypeName Level where
  canonicalTypeName _ = Text.pack "Level-v1"

instance CanonicalTypeName Gap where
  canonicalTypeName _ = Text.pack "Gap-v1"

-- | A criterion count. Its derived 'Num' is the ordinary partial 'Natural'
-- arithmetic, which Keiki deliberately never consults for exact proofs.
newtype Count = Count Natural
  deriving stock (Eq, Ord, Show)
  deriving newtype (Num, Sym)

countWitness :: NaturalWitness Count
countWitness = naturalWitness

count :: Natural -> Count
count = Count

-- | A capability level. Subtracting two levels yields a distinct 'Gap'.
newtype Level = Level Natural
  deriving stock (Eq, Ord, Show)
  deriving newtype (Num, Sym)

levelWitness :: NaturalWitness Level
levelWitness = naturalWitness

level :: Natural -> Level
level = Level

-- | The capability gap between a target and an accepted level.
newtype Gap = Gap Natural
  deriving stock (Eq, Ord, Show)
  deriving newtype (Num, Sym)

gapWitness :: NaturalWitness Gap
gapWitness = naturalWitness

gap :: Natural -> Gap
gap = Gap

-- | An unrelated revision number with the same storage. It is deliberately
-- left undeclared, so no 'NaturalWitness' exists for it outside this module.
newtype Revision = Revision Natural
  deriving stock (Eq, Ord, Show)
  deriving newtype (Num)

revision :: Natural -> Revision
revision = Revision

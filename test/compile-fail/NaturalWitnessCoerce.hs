-- | IR-10: the witness's nominal role forbids reusing one wrapper's evidence
-- for another wrapper with the same storage.
module NaturalWitnessCoerce where

import Data.Coerce (coerce)
import Keiki.Core (NaturalWitness, naturalWitness)
import Numeric.Natural (Natural)

newtype Count = Count Natural

newtype Revision = Revision Natural

countWitness :: NaturalWitness Count
countWitness = naturalWitness

revisionWitness :: NaturalWitness Revision
revisionWitness = coerce countWitness

-- | IR-10: same-type wrapper arithmetic rejects operands of another wrapper,
-- even when both share Natural storage and are declared.
module NaturalMixedOperands where

import Keiki.Core (NaturalWitness, Term, addNatural, lit, naturalWitness)
import Numeric.Natural (Natural)

newtype Count = Count Natural
  deriving stock (Show)

newtype Revision = Revision Natural
  deriving stock (Show)

countWitness :: NaturalWitness Count
countWitness = naturalWitness

mixed :: Term '[] () '[] Count
mixed = addNatural countWitness (lit (Count 1)) (lit (Revision 2))

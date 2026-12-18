-- | IR-10: a newtype over a type other than Natural has no Natural
-- representation, so it cannot be declared.
module NaturalWitnessNonNatural where

import Keiki.Core (NaturalWitness, naturalWitness)

newtype Balance = Balance Integer

balanceWitness :: NaturalWitness Balance
balanceWitness = naturalWitness

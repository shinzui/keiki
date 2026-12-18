-- | IR-10: an abstract Natural newtype cannot be declared outside its defining
-- module, because @Coercible Count Natural@ needs the hidden constructor.
module NaturalWitnessOutsideOwner where

import AbstractCount (Count)
import Keiki.Core (NaturalWitness, naturalWitness)

secondDeclaration :: NaturalWitness Count
secondDeclaration = naturalWitness

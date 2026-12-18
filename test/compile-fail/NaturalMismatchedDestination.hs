-- | IR-10: a constructed wrapper can only be written to a register of the
-- same wrapper type. A gap cannot silently stand in for a count.
module NaturalMismatchedDestination where

import Keiki.Core (NaturalWitness, Term, Update (..), buildNatural, lit, naturalWitness)
import Keiki.Internal.Slots (IndexN (..))
import Numeric.Natural (Natural)

newtype Count = Count Natural

newtype Gap = Gap Natural

gapWitness :: NaturalWitness Gap
gapWitness = naturalWitness

gapTerm :: Term '[ '("count", Count)] () '[] Gap
gapTerm = buildNatural gapWitness (lit 0)

misdirected :: Update '[ '("count", Count)] '["count"] ()
misdirected = USet IZ gapTerm

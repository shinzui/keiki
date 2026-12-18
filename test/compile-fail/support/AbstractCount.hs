-- | Support module for the IR-10 compile-failure fixtures. It plays the role
-- of a wrapper's defining module: the 'Count' constructor stays private, so
-- no other module can solve @Coercible Count Natural@ and declare a second
-- 'NaturalWitness'. The fixture glob @test/compile-fail/*.hs@ does not match
-- this directory, so the module is never treated as a fixture itself.
module AbstractCount (Count, countWitness) where

import Keiki.Core (NaturalWitness, naturalWitness)
import Numeric.Natural (Natural)

newtype Count = Count Natural

countWitness :: NaturalWitness Count
countWitness = naturalWitness

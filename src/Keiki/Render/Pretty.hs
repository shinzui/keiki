{-# LANGUAGE TypeAbstractions #-}

-- | Pure, domain-readable pretty-printer for keiki's predicate, term,
-- and update syntax trees ('HsPred', 'Term', 'Update'). Produces
-- 'Data.Text.Text'. No solver, no IO. Shared by the Mermaid behavioral
-- renderer ('Keiki.Render.Mermaid') and the sibling edge-inspector /
-- multiline-label renderers.
--
-- Two things are deliberately marked rather than invented: applied opaque
-- Haskell functions render as @<fn>(...)@, and explicit display-opaque literal
-- values render as @<lit>@. Ordinary 'TLit' values use their retained 'Show'
-- evidence.
module Keiki.Render.Pretty
  ( indexName,
    prettyTerm,
    prettyPred,
    prettyUpdate,
  )
where

import Data.Proxy (Proxy (..))
import Data.Text (Text)
import Data.Text qualified as T
import GHC.TypeLits (symbolVal)
import Keiki.Core
  ( Cmp (..),
    HsPred (..),
    InCtor (..),
    Index (..),
    NumOp (..),
    Term (..),
    Update (..),
    fieldProjectionPath,
    naturalWitnessTypeRep,
  )
import Keiki.Internal.Slots (indexNName)

-- | Recover the slot name an 'Index' points at, by walking 'SIdx' down
-- to the 'ZIdx' and reading its 'KnownSymbol'. No extra class
-- constraint is needed: 'ZIdx' carries the slot's symbol. The @ZIdx \@s@
-- type-application pattern binds the existential symbol directly.
indexName :: Index rs r -> String
indexName (ZIdx @s) = symbolVal (Proxy @s)
indexName (SIdx i) = indexName i

-- | Render a 'Term' as domain-readable 'Text'. Register reads render by
-- slot name, input-field reads as @ctor.field@, arithmetic structurally
-- with @+ - *@. A declared 'Natural' wrapper reads transparently, and its
-- explicit construction renders as @Wrapper(expr)@. Opaque applied functions render @<fn>(...)@. Ordinary
-- literals use their value's 'Show' instance; explicit opaque literals render
-- as @<lit>@.
prettyTerm :: Term rs ci ifs r -> Text
prettyTerm (TLit value) = T.pack (show value)
prettyTerm (TOpaqueLit _) = T.pack "<lit>"
prettyTerm (TReg ix) = T.pack (indexName ix)
prettyTerm (TInpCtorField ic ix) =
  T.pack (icName ic) <> T.pack "." <> T.pack (indexName ix)
prettyTerm (TApp1 _ a) = T.pack "<fn>(" <> prettyTerm a <> T.pack ")"
prettyTerm (TApp2 _ a b) =
  T.pack "<fn>(" <> prettyTerm a <> T.pack ", " <> prettyTerm b <> T.pack ")"
prettyTerm (TArith op a b) =
  T.pack "("
    <> prettyTerm a
    <> T.pack " "
    <> numOpSym op
    <> T.pack " "
    <> prettyTerm b
    <> T.pack ")"
  where
    numOpSym OpAdd = T.pack "+"
    numOpSym OpSub = T.pack "-"
    numOpSym OpMul = T.pack "*"
prettyTerm (TFieldProj witness base) =
  T.pack (fieldProjectionPath witness base)
-- A declared wrapper's scalar reads as the wrapped value itself; an explicit
-- construction names the wrapper type, so a distinct result such as a gap
-- stays visible. Nested literals keep their own redaction.
prettyTerm (TNaturalRead _ term) = prettyTerm term
prettyTerm (TNaturalBuild witness term) =
  T.pack (show (naturalWitnessTypeRep witness))
    <> T.pack "("
    <> prettyTerm term
    <> T.pack ")"

-- | Render an 'HsPred' guard as domain-readable 'Text'. Boolean
-- structure renders with @&& || !@ and parentheses; @PInCtor@ renders
-- the constructor name; @PEq@/@PCmp@ render their operand 'Term's around
-- @== < <= > >=@.
prettyPred :: HsPred rs ci -> Text
prettyPred PTop = T.pack "true"
prettyPred PBot = T.pack "false"
prettyPred (PAnd a b) =
  T.pack "(" <> prettyPred a <> T.pack " && " <> prettyPred b <> T.pack ")"
prettyPred (POr a b) =
  T.pack "(" <> prettyPred a <> T.pack " || " <> prettyPred b <> T.pack ")"
prettyPred (PNot p) = T.pack "!(" <> prettyPred p <> T.pack ")"
prettyPred (PEq l r) = prettyTerm l <> T.pack " == " <> prettyTerm r
prettyPred (PInCtor ic) = T.pack (icName ic)
prettyPred PLeftArm = T.pack "Left"
prettyPred PRightArm = T.pack "Right"
prettyPred (PCmp c l r) =
  prettyTerm l <> T.pack " " <> cmpSym c <> T.pack " " <> prettyTerm r
  where
    cmpSym CmpLt = T.pack "<"
    cmpSym CmpLe = T.pack "<="
    cmpSym CmpGt = T.pack ">"
    cmpSym CmpGe = T.pack ">="

-- | Render an 'Update' as domain-readable 'Text'. @UKeep@ renders
-- @(keep)@; @USet@ renders @slot := term@ (the slot name comes from the
-- name-tagged 'IndexN' via 'indexNName'); @UCombine@ joins comma-separated.
prettyUpdate :: Update rs w ci -> Text
prettyUpdate UKeep = T.pack "(keep)"
prettyUpdate (USet ix t) = T.pack (indexNName ix) <> T.pack " := " <> prettyTerm t
prettyUpdate (UCombine a b) = prettyUpdate a <> T.pack ", " <> prettyUpdate b

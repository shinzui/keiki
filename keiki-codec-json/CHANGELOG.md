# Changelog

All notable changes to this package are documented in this file.
The format follows [Keep a Changelog](https://keepachangelog.com/),
and this project adheres to the
[Haskell PVP](https://pvp.haskell.org).


## [Unreleased]


## [0.10.0.0] — 2026-12-18

### Changed

- Co-released with `keiki-0.10.0.0`; internal dependency bounds move to the
  `^>=0.10` PVP major range, which follows keiki's breaking `Term` and
  `SymEnv` changes. The JSON wire format and this package's API are
  unchanged.


## [0.9.1.0] — 2026-08-20

### Changed

- Co-released with `keiki-0.9.1.0`; internal dependency bounds continue to
  target the `^>=0.9` PVP range, which now contains the exact `Bool`
  finite-domain disjointness proof in the default inversion-ambiguity pass.
  The JSON wire format and this package's API are unchanged.


## [0.9.0.0] — 2026-08-04

### Changed

- Co-released with `keiki-0.9.0.0`; internal dependency bounds now target the
  `^>=0.9` PVP range containing the sealed `WireCtor` / `InCtor` evidence
  boundaries, structural constructor schemas, and typed input-to-wire
  composition alignment. The JSON wire format is unchanged.


## [0.8.0.0] — 2026-08-02

### Changed

- Co-released with `keiki-0.8.0.0`; internal dependency bounds now target the
  `^>=0.8` PVP range containing the readable-literal (`TOpaqueLit`) and
  readable-by-default Mermaid rendering changes. The JSON wire format is
  unchanged.


## [0.7.0.0] — 2026-08-01

### Changed

- Co-released with `keiki-0.7.0.0`; internal dependency bounds now target the
  `^>=0.7` PVP range containing the corrected projection-exactness and
  `symSatExt` witness semantics. The JSON wire format is unchanged.


## [0.6.0.0] — 2026-07-31

### Changed

- Co-released with `keiki-0.6.0.0`; internal dependency bounds now target the
  `^>=0.6` PVP range containing total structural `Natural` arithmetic.


## [0.5.0.0] — 2026-07-31

### Added

- `Natural` registers are supported on the wire alongside `keiki`'s new
  `Natural` symbolic domain. A `Natural` slot round-trips as a JSON number,
  and decoding rejects negative and fractional numbers rather than truncating
  them. The property suite pins both directions.


## [0.4.0.0] — 2026-07-28

### Changed

- Co-released with `keiki-0.4.0.0`; internal `keiki` and
  `keiki-codec-json` dependency bounds now target the new `^>=0.4` PVP major
  range introduced by Keiki's typed field-projection API.


## [0.3.1.0] — 2026-07-23

### Changed

- Co-released with `keiki-0.3.1.0`; the existing `keiki ^>=0.3` bound admits
  the new additive `Keiki.Shape` API without widening the PVP major range.


## [0.3.0.0] — 2026-07-23

### Changed

- Updated the internal `keiki` and `keiki-codec-json` dependency bounds to
  co-release with `keiki-0.3.0.0`.


## [0.2.0.0] — 2026-07-13

### Added

- Event-codec schema evolution through pinned constructor wire kinds,
  default-on-missing payload decoding, and a compile-time-complete chain of
  one-envelope-to-one-envelope upcasters.
- `fieldCodec`, a strict smart constructor for `FieldCodec`, plus generated
  `<prefix>SchemaVersion` bindings.

### Changed

- **Breaking for invalid schemas:** `RegFileToJSON` now rejects duplicate slot
  names at compile time through keiki's canonical `DistinctNames` invariant,
  preventing Value-path data loss and duplicate streaming keys.
- Encoding now documents and pins the existing fully-initialized-register
  precondition. Unwritten `emptyRegFile` slots throw a slot-named `ErrorCall`;
  keiro already snapshots only fully populated register files, so it needs no
  source change.
- **Breaking:** snapshot shape hashes now use keiki's pinned built-in type names.
  Every non-empty shape hash changes once; stores keyed by an old hash ignore that
  snapshot and replay from the event log. Keiro already treats this mismatch as a
  benign cache miss.
- Container slot types now require their arguments to have
  `CanonicalTypeName`, not merely `Typeable`, so user-defined types may need to
  derive or define that class. This makes application overrides propagate through
  `Maybe`, lists, `Either`, and tuples.
- **Breaking:** `EventCodecOptions` now also carries `kindOverrides`,
  `versionFieldName`, `currentVersion`, and `upcasters`.
- **Breaking:** `FieldCodec` gains the `fcOnMissing` field. Positional
  construction should be replaced with `fieldCodec` and a record update when a
  missing-key default is required.
- **Breaking:** generated event envelopes now contain an in-band `"v"` field;
  version-absent historical objects decode as version 1.
- **Breaking:** generated `EventTypes` and `KindMap` bindings contain resolved
  wire kinds, including pinned values, rather than assuming constructor names.


## [0.1.0.0] — 2026-06-07

Initial Hackage release. Co-released with `keiki-0.1.0.0`; this
package depends on `keiki ^>= 0.1`.

### Added

- `Keiki.Codec.JSON` — three-method codec class `RegFileToJSON
  (rs :: [Slot])`:
  - `regFileToJSON :: RegFile rs -> Aeson.Value` (strict Value-path encoder).
  - `regFileFromJSON :: Aeson.Value -> Either String (RegFile rs)`
    (strict decoder; rejects missing / extra / type-mismatched
    fields with per-slot error messages).
  - `regFileToEncoding :: RegFile rs -> Aeson.Encoding` (streaming
    encoder over `Aeson.Series` that avoids the O(output-size)
    intermediate `Aeson.Value` allocation).
  - A single auto-derived instance for every slot list whose slot
    types have `Aeson.ToJSON` + `Aeson.FromJSON`; users do not
    write instances by hand.
- `Keiki.Codec.JSON.TH` — Template Haskell helpers
  `deriveRegFileCodec` and `deriveRegFileCodecAs` that emit
  three top-level codec functions (`<prefix>ToJSON`,
  `<prefix>ToEncoding`, `<prefix>FromJSON`) for a record type
  with `deriving (Generic)`.

### Validated against

- GHC 9.12.2 locally on macOS aarch64 and in CI on Ubuntu Linux
  x86_64 (see `.github/workflows/ci.yml`).
- 40 hspec assertions, including 4 QuickCheck properties (100
  samples each), 9 schema-evolution sensitivity assertions
  (EP-36 §4 cases #1–9), a pinned golden shape hash, and 10
  `Keiki.Codec.JSON.TH` derivation tests.
- A `tasty-bench` baseline (`bench/baseline.csv`) for four
  representative `RegFile` size scenarios (multi-party signing,
  batch reconciliation, ticket aggregate, auction); the
  Encoding-path is ~1.5× faster than the Value-path on the
  streaming-motivating case (5,000-entry list) with 33 % less
  allocation.

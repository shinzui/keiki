let S =
      https://raw.githubusercontent.com/shinzui/seihou-schema/49ff1e5b353b171b1b52946f478623ee4423ea93/package.dhall
        sha256:cadacb688dd31ec39feb7f2fe599973a1ad58ef8fcc8ed1100bf3da22a1222cb

in  S.Blueprint::{
    , name = "keiki-upgrade"
    , version = Some "0.1.0"
    , description = Some "Source and verification guidance for upgrading Keiki."
    , prompt = ./prompt.md as Text
    , versionProbe = Some
        "jq -er '[.\"install-plan\"[] | select(.\"pkg-name\" == \"keiki\") | .\"pkg-version\"] | unique | if length == 1 then .[0] else empty end' dist-newstyle/cache/plan.json"
    , allowedTools = Some [ "Bash(cabal *)", "Bash(just *)", "Bash(rg *)" ]
    , migrations =
      [ S.BlueprintMigration::{
        , from = "0.9.1.0"
        , to = "0.10.0.0"
        , prompt = ./migrations/0.9.1.0-to-0.10.0.0.md as Text
        }
      ]
    , tags = [ "haskell", "keiki", "migration" ]
    }

let Entry =
      { name : Text
      , version : Optional Text
      , path : Text
      , description : Optional Text
      , tags : List Text
      }

in  { repoName = "keiki"
    , repoDescription = Some "Pure core for symbolic-register transducer event sourcing"
    , modules = [] : List Entry
    , recipes = [] : List Entry
    , blueprints =
      [ { name = "keiki-upgrade"
        , version = Some "0.1.0"
        , path = "blueprints/keiki-upgrade"
        , description = Some "Source and verification guidance for upgrading Keiki."
        , tags = [ "haskell", "keiki", "migration" ]
        }
      ]
    , prompts = [] : List Entry
    }

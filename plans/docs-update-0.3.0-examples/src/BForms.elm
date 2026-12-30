module BForms exposing (main)

import Html exposing (text)


type Id
    = Id String


type Name
    = Local String
    | Global String


find : Int -> Maybe Id
find n =
    if n > 0 then
        Just (Id "x")

    else
        Nothing


label : Maybe Id -> String
label found =
    case found of
        Just (Id s) ->
            s

        Nothing ->
            "none"


render : Name -> String
render name =
    case name of
        Local s ->
            s

        Global s ->
            String.toUpper s


main =
    text (label (find 3) ++ render (Global "g") ++ render (Local "l"))

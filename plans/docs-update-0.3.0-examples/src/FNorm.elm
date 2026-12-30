module FNorm exposing (main)

import Html


type alias Point =
    { x : Int, y : Float }


shift : Float -> Point -> Point
shift dy p =
    { p | y = p.y + dy }


main =
    let
        _ =
            Debug.log "sum" (List.foldl (\n acc -> n + acc) 0 [ 1, 2, 3 ])

        _ =
            Debug.log "p" (shift 0.5 { x = 3, y = 0.5 })
    in
    Html.text "done"

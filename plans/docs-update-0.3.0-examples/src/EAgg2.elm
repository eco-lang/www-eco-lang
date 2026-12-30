module EAgg2 exposing (main)

import Html exposing (text)


minMax : Int -> Int -> Int -> ( Int, Int )
minMax a b c =
    ( min a (min b c), max a (max b c) )


spread : ( Int, Int ) -> Int
spread ( lo, hi ) =
    (hi - lo) * (hi + lo)


main =
    let
        ( lo, hi ) =
            minMax 17 5 9

        ( lo2, hi2 ) =
            minMax 3 lo hi

        range =
            ( lo2, hi2 )
    in
    text (String.fromInt (spread range))

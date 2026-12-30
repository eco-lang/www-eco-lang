module EAgg exposing (main)

import Html exposing (text)


gcdSteps : Int -> Int -> Int -> ( Int, Int )
gcdSteps a b steps =
    if b == 0 then
        ( a, steps )

    else
        gcdSteps b (modBy b a) (steps + 1)


magnitude : ( Int, Int ) -> Int
magnitude ( x, y ) =
    x * x + y * y


main =
    let
        ( divisor, steps ) =
            gcdSteps 1071 462 0

        point =
            ( divisor, steps )
    in
    text (String.fromInt (magnitude point))

module CLoop exposing (main)

import Html exposing (text)


sumTo : Int -> Int -> Int
sumTo acc n =
    if n <= 0 then
        acc

    else
        sumTo (acc + n) (n - 1)


main =
    text (String.fromInt (sumTo 0 11))

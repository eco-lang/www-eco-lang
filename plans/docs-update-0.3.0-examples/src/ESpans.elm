module ESpans exposing (main)

import Array exposing (Array)
import Html exposing (text)


countSpaces : String -> Int
countSpaces s =
    String.foldl
        (\c n ->
            if c == ' ' then
                n + 1

            else
                n
        )
        0
        s


double : Int -> List Int -> List Int
double k xs =
    List.map (\x -> x * k) xs


sumSquares : Array Int -> Int
sumSquares a =
    Array.foldl (\x acc -> acc + x * x) 0 a


digits : String -> String
digits s =
    String.filter Char.isDigit s


main =
    let
        s =
            String.join " " (List.map String.fromInt (List.range 1 20))

        n =
            countSpaces s
    in
    text
        (String.join ","
            [ String.fromInt n
            , String.fromInt (List.sum (double n [ 1, 2, 3 ]))
            , String.fromInt (sumSquares (Array.initialize n (\i -> i)))
            , digits s
            ]
        )

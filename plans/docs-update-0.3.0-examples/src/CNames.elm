module CNames exposing (main)

import Html exposing (text)


pair : a -> ( a, a )
pair x =
    ( x, x )


greet : String -> String
greet name =
    "hello " ++ name


label : Int -> String
label n =
    String.fromInt n ++ "!"


main =
    text
        (String.join ","
            (List.map label [ Tuple.first (pair 1), 2 ]
                ++ [ Tuple.second (pair "a") ]
                ++ List.map (\s -> s ++ "?") [ "b" ]
                ++ [ greet "c" ]
            )
        )

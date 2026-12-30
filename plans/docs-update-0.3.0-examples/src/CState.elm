module CState exposing (main)

import Html exposing (text)


type alias State a =
    Int -> ( Int, a )


andThen : (a -> State b) -> State a -> State b
andThen f m s =
    let
        ( s1, a ) =
            m s
    in
    f a s1


fresh : State Int
fresh s =
    ( s + 1, s )


pair : a -> b -> State ( a, b )
pair a b s =
    ( s, ( a, b ) )


two : State ( Int, Int )
two =
    andThen (\a -> andThen (\b -> pair a b) fresh) fresh


main =
    let
        ( n, ( a, b ) ) =
            two 7
    in
    text (String.fromInt (n + a + b))

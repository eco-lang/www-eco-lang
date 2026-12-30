module BSpan exposing (main)

import Bytes.Encode as E
import Bytes
import Html exposing (text)


type alias Colour =
    { r : Int, g : Int, b : Int }


colour : Colour -> Bytes.Bytes
colour c =
    E.encode
        (E.sequence
            [ E.unsignedInt8 c.r
            , E.unsignedInt8 c.g
            , E.unsignedInt8 c.b
            ]
        )


spaces : String -> Int
spaces s =
    String.foldl
        (\c n ->
            if c == ' ' then
                n + 1

            else
                n
        )
        0
        s


table : Int -> List Int
table n =
    if n > 2 then
        [ 1, 2, 3, 4 ]

    else
        []


main =
    text
        (String.fromInt
            (spaces "a b c"
                + Bytes.width (colour { r = 1, g = 2, b = 3 })
                + List.length (table 4)
            )
        )

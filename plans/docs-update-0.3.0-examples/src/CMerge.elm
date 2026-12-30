module CMerge exposing (main)

import Html exposing (text)
import Set


scale : Int -> Int -> Int -> Int
scale k =
    let
        k2 =
            k * k
    in
    \x y -> k2 * x + y


makeLookup : List Int -> Int -> Bool
makeLookup xs =
    let
        s =
            Set.fromList xs
    in
    \x -> Set.member x s


isIn : Int -> Bool
isIn =
    makeLookup [ 1, 5, 9 ]


main =
    text
        (String.fromInt
            (scale 3 4 5
                + List.sum (List.map (scale 2 1) [ 1, 2 ])
                + List.length (List.filter isIn [ 1, 2, 3, 4, 5 ])
            )
        )

module CCheap exposing (main)

import Html exposing (text)
import Set


line : { slope : Int, offset : Int } -> Int -> Int
line cfg =
    let
        m =
            cfg.slope
    in
    \x -> m * x + cfg.offset


makeLookup : List Int -> Int -> Bool
makeLookup xs =
    let
        s =
            Set.fromList xs
    in
    \x -> Set.member x s


main =
    let
        ys =
            List.map (line { slope = 2, offset = 1 }) [ 1, 2, 3 ]
    in
    text (String.fromInt (List.length (List.filter (makeLookup [ 1, 5, 9 ]) ys)))

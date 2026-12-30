module EFloats exposing (main)

import Array exposing (Array)
import Html exposing (text)


scale : Float -> Array Float -> Array Float
scale k a =
    Array.map (\x -> x * k + 1) a


main =
    text (String.fromFloat (Array.foldl (+) 0 (scale 1.5 (Array.fromList [ 1, 2, 3 ]))))

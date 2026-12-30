module HKern exposing (main)

import Html


wrap : Int -> Int -> Int
wrap size index =
    modBy size (index + 1)


names : List String -> List Int
names strings =
    List.map String.length strings


main =
    Html.text (Debug.toString ( wrap 0 6, wrap -3 6, names [ "a", "bc" ] ))

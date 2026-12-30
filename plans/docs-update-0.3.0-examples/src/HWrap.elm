module HWrap exposing (main)

import Html


wrap : Int -> Int -> Int
wrap size index =
    modBy size (index + 1)


shout : String -> List String -> List String
shout suffix words =
    List.map (\w -> String.toUpper w ++ suffix) words


main =
    Html.text (Debug.toString ( wrap 5 6, String.join " " (shout "!" [ "a", "bc" ]) ))

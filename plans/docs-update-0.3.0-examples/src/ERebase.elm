module ERebase exposing (main)

import Html exposing (text)


type alias Entry =
    { char : Char, index : Int }


entries : String -> { last : Entry, count : Int }
entries s =
    String.foldl
        (\c acc -> { last = { char = c, index = acc.count }, count = acc.count + 1 })
        { last = { char = ' ', index = 0 }, count = 0 }
        s


main =
    text (String.fromInt (entries (String.fromInt 12345)).last.index)

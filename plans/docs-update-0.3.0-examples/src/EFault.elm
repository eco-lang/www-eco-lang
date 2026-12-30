module EFault exposing (main)

import Bytes exposing (Bytes, Endianness(..))
import Bytes.Encode as E
import Html exposing (text)


secondOf : List Int -> Int
secondOf row =
    case row of
        _ :: b :: _ ->
            b

        _ ->
            0


encodeSeconds : List (List Int) -> Bytes
encodeSeconds rows =
    E.encode (E.sequence (List.map (\row -> E.unsignedInt8 (secondOf row)) rows))


encodeSafe : List (List Int) -> Bytes
encodeSafe rows =
    E.encode (E.sequence (List.map (\b -> E.unsignedInt8 b) (List.map secondOf rows)))


main =
    let
        rows =
            List.map (\n -> List.range n (n + 9)) (List.range 1 20)
    in
    text (String.fromInt (Bytes.width (encodeSeconds rows) + Bytes.width (encodeSafe rows)))

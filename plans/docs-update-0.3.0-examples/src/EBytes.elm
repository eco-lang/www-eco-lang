module EBytes exposing (main)

import Bytes exposing (Bytes, Endianness(..))
import Bytes.Decode as D
import Bytes.Encode as E
import Html exposing (text)


decodePort : Bytes -> Maybe Int
decodePort bytes =
    D.decode (D.unsignedInt16 BE) bytes


decodeName : Bytes -> Maybe String
decodeName bytes =
    D.decode (D.unsignedInt8 |> D.andThen (\n -> D.string n)) bytes


decodePair : Bytes -> Maybe ( Int, Int )
decodePair bytes =
    D.decode (D.map2 (\a b -> ( a, b )) (D.unsignedInt16 BE) (D.unsignedInt16 BE)) bytes


mapped : Bytes -> Maybe Int
mapped bytes =
    D.decode (D.map (\n -> n + 1) (D.unsignedInt16 BE)) bytes


encodeWith : (a -> E.Encoder) -> a -> Bytes
encodeWith f x =
    E.encode (E.sequence [ E.unsignedInt8 1, f x, E.unsignedInt32 BE 7 ])


pick : Int -> Int -> E.Encoder
pick k n =
    if k > 3 then
        E.unsignedInt8 n

    else
        E.string (String.fromInt n)


main =
    let
        b =
            E.encode (E.sequence [ E.unsignedInt8 3, E.string "abc", E.unsignedInt16 BE 9 ])
    in
    text
        (Debug.toString
            ( ( decodePort b, decodeName b, decodePair b )
            , mapped b
            , Bytes.width (encodeWith (pick (Bytes.width b)) 5)
            )
        )

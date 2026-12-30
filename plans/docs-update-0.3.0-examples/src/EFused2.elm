module EFused2 exposing (main)

import Bytes exposing (Bytes, Endianness(..))
import Bytes.Decode as D
import Bytes.Encode as E
import Html exposing (text)


encodeAll : List Int -> Bytes
encodeAll xs =
    E.encode (E.sequence (E.unsignedInt32 BE (List.length xs) :: List.map (\x -> E.unsignedInt16 BE x) xs))


type alias Point =
    { x : Int, y : Int }


encodePoint : Point -> E.Encoder
encodePoint p =
    E.sequence [ E.unsignedInt16 BE p.x, E.unsignedInt16 BE p.y ]


encodePoints : List Point -> Bytes
encodePoints ps =
    E.encode (E.sequence (List.map encodePoint ps))


decodeThree : Bytes -> Maybe Int
decodeThree bytes =
    D.decode
        (D.andThen (\a -> D.andThen (\b -> D.map (\c -> a + b + c) D.unsignedInt8) D.unsignedInt8) D.unsignedInt8)
        bytes


encodeText : String -> Bytes
encodeText s =
    E.encode (E.sequence [ E.unsignedInt32 BE (E.getStringWidth s), E.string s ])


main =
    text
        (Debug.toString
            ( decodeThree (encodeAll [ 1, 2, 3 ])
            , Bytes.width (encodePoints [ { x = 1, y = 2 } ])
            , Bytes.width (encodeText "héllo")
            )
        )

module EFused exposing (main)

import Bytes exposing (Bytes, Endianness(..))
import Bytes.Decode as D
import Bytes.Encode as E
import Html exposing (text)


decodePort : Bytes -> Maybe Int
decodePort bytes =
    D.decode (D.unsignedInt16 BE) bytes


decodeItems : Int -> Bytes -> Maybe (List Int)
decodeItems count bytes =
    D.decode
        (D.loop ( count, [] )
            (\( n, acc ) ->
                if n <= 0 then
                    D.succeed (D.Done acc)

                else
                    D.map (\x -> D.Loop ( n - 1, x :: acc )) (D.unsignedInt16 BE)
            )
        )
        bytes


decodeCount : Bytes -> Maybe (List Int)
decodeCount bytes =
    D.decode
        (D.unsignedInt8
            |> D.andThen
                (\count ->
                    D.loop ( count, [] )
                        (\( n, acc ) ->
                            if n <= 0 then
                                D.succeed (D.Done acc)

                            else
                                D.map (\x -> D.Loop ( n - 1, x :: acc )) (D.unsignedInt16 BE)
                        )
                )
        )
        bytes


decodeAnd : Bytes -> Maybe ( Int, Int )
decodeAnd bytes =
    D.decode
        (D.unsignedInt8
            |> D.andThen (\a -> D.unsignedInt16 BE |> D.andThen (\b -> D.succeed ( a, b )))
        )
        bytes


encodeAll : List Int -> Bytes
encodeAll xs =
    E.encode (E.sequence (E.unsignedInt32 BE (List.length xs) :: List.map (E.unsignedInt16 BE) xs))


main =
    let
        b =
            encodeAll [ 1, 2, 3 ]
    in
    text
        (Debug.toString
            ( ( decodePort b, decodeItems 2 b, decodeAnd b )
            , Bytes.width b
            , decodeCount b
            )
        )

module ARgb exposing (main)

import Bytes exposing (Bytes)
import Bytes.Encode as E
import Html


encodeRgb : Int -> Int -> Int -> Bytes
encodeRgb r g b =
    E.encode (E.sequence [ E.unsignedInt8 r, E.unsignedInt8 g, E.unsignedInt8 b ])


main =
    let
        _ =
            Debug.log "width" (List.map (\n -> Bytes.width (encodeRgb n (n + 1) (n + 2))) [ 1, 2, 3 ])
    in
    Html.text "done"

module Forms exposing (main)

import Html exposing (text)


type UserId
    = UserId String


type alias User =
    { id : UserId, name : String }


type Level
    = Low
    | Medium
    | High


type Contact
    = Anonymous
    | Email String
    | Post String Int


userId : String -> UserId
userId raw =
    UserId (String.trim raw)


find : UserId -> List User -> Maybe User
find wanted users =
    case users of
        [] ->
            Nothing

        user :: rest ->
            if user.id == wanted then
                Just user

            else
                find wanted rest


nameOf : Maybe User -> String
nameOf found =
    case found of
        Just user ->
            user.name

        Nothing ->
            "nobody"


half : Int -> Maybe Int
half n =
    if modBy 2 n == 0 then
        Just (n // 2)

    else
        Nothing


level : Int -> Level
level n =
    if n < 10 then
        Low

    else if n < 100 then
        Medium

    else
        High


contact : String -> Int -> Contact
contact s n =
    if s == "" then
        Anonymous

    else if n == 0 then
        Email s

    else
        Post s n


reach : Contact -> String
reach c =
    case c of
        Anonymous ->
            "nobody"

        Email address ->
            address

        Post street number ->
            street ++ String.fromInt number


main =
    let
        users =
            [ { id = userId " ann ", name = "Ann" } ]

        _ =
            Debug.log "user id" (userId "bob")

        _ =
            Debug.log "found" (find (userId "ann") users)

        _ =
            Debug.log "missing" (find (userId "bob") users)

        _ =
            Debug.log "half" (half 10)

        _ =
            Debug.log "level" (level 50)

        _ =
            Debug.log "contact" (contact "ann@example.com" 0)

        _ =
            Debug.log "wrapped twice" (Just (find (userId "bob") users))
    in
    text (reach (contact "High St" 4) ++ nameOf (find (userId "ann") users))

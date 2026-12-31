module Steps.Channel exposing (Channel(..), Slot(..), Waiter, fromVariable, isChannel, slots, status, waiters)

{-| Shows what's inside a channel: the values in its buffer, how full it is and who waits for it.
It's read from the runtime's own fields of the channel (hchan in Go's runtime/chan.go).
-}

import Steps.Decoder exposing (GoroutinesData, Variable(..))
import Steps.Waiting as Waiting


type Channel
    = NilChannel
    | Channel
        { count : Int -- how many values are in the buffer
        , size : Int -- how many fit
        , closed : Bool
        , values : List (Maybe Variable) -- the next one to come out first; Nothing if it wasn't recorded
        }


{-| The channel in a variable, or Nothing if it isn't one, or if what's recorded can't be a channel.

A goroutine can be paused while it leaves its function, when its variables' memory is already used for
something else. Its channels then have random numbers in them. Those can be so big that adding 1 doesn't
change them, and then List.range never ends.

-}
fromVariable : Variable -> Maybe Channel
fromVariable ((VariableI v) as variable) =
    if not (isChannel variable) then
        Nothing

    else if v.base == 0 then
        Just NilChannel

    else
        let
            field name =
                v.children |> List.filter (\(VariableI child) -> child.name == name) |> List.head

            number name =
                field name |> Maybe.andThen (\(VariableI child) -> String.toInt child.value)

            -- buf points to an array
            buffer =
                field "buf"
                    |> Maybe.andThen (\(VariableI buf) -> List.head buf.children)
                    |> Maybe.map (\(VariableI array) -> array.children)
                    |> Maybe.withDefault []
        in
        case [ number "qcount", number "dataqsiz", number "recvx", number "closed" ] of
            [ Just count, Just size, Just first, Just closed ] ->
                if count <= size && first < Basics.max 1 size && closed <= 1 then
                    Just
                        (Channel
                            { count = count
                            , size = size
                            , closed = closed == 1
                            , values =
                                -- the buffer is a ring: after its end, the values go on at its start.
                                -- The other slots have old values.
                                List.range 0 (Basics.min count maxSlots - 1)
                                    |> List.map (\i -> List.drop (modBy (Basics.max 1 size) (first + i)) buffer |> List.head)
                            }
                        )

                else
                    Nothing

            _ ->
                Nothing


isChannel : Variable -> Bool
isChannel (VariableI v) =
    v.kind == chanKind


{-| A box of the buffer.
-}
type Slot
    = Value (Maybe Variable) -- Nothing if the value wasn't recorded
    | Empty
    | More -- the rest of a long buffer


{-| How many boxes a buffer is drawn with at most.
-}
maxSlots : Int
maxSlots =
    10


slots : Channel -> List Slot
slots channel =
    case channel of
        NilChannel ->
            []

        Channel c ->
            List.map Value c.values
                ++ List.repeat (Basics.min c.size maxSlots - List.length c.values) Empty
                ++ (if c.size > maxSlots then
                        [ More ]

                    else
                        []
                   )


{-| How full the channel is, in short, and what that means for a send or a receive.
-}
status : Channel -> { short : String, explanation : String }
status channel =
    case channel of
        NilChannel ->
            { short = "nil", explanation = "The channel wasn't created with make, so a send or a receive waits forever." }

        Channel c ->
            let
                filled =
                    String.fromInt c.count ++ " of " ++ String.fromInt c.size
            in
            if c.closed then
                if c.count == 0 then
                    { short = "closed"
                    , explanation = "Nothing can be sent anymore. A receive doesn't wait, it gets the zero value."
                    }

                else
                    { short = "closed, " ++ filled ++ " left"
                    , explanation = "Nothing can be sent anymore. The values that are left can still be received."
                    }

            else if c.size == 0 then
                { short = "no buffer"
                , explanation = "A value goes straight from the sender to the receiver, so each one waits for the other."
                }

            else if c.count == 0 then
                { short = "empty", explanation = "A receive has to wait until something is sent." }

            else if c.count >= c.size then
                { short = filled ++ ", full", explanation = "A send has to wait until a value is received." }

            else
                { short = filled, explanation = "There is room, so a send doesn't have to wait." }


{-| Goroutines that wait on a channel.
-}
type alias Waiter =
    { names : String -- e.g. "main" or "#6"
    , count : Int
    , sends : Bool -- whether they wait to send, rather than to receive
    , value : Maybe Sent -- what it wants to send, if that's known
    , line : Maybe Int
    }


{-| A value written in the code, e.g. 42, or the variable that has it.
-}
type alias Sent =
    Result String Variable


{-| The goroutines that wait on the channel in v. The trace doesn't have the value a goroutine wants to
send, so it's looked up from the line it waits on.
-}
waiters : List String -> List GoroutinesData -> Variable -> List Waiter
waiters sourceLines goroutines ((VariableI v) as variable) =
    let
        waiting =
            if isChannel variable && v.base /= 0 then
                List.filter (\g -> g.waitingOnChannel == v.base) goroutines

            else
                []

        ( senders, receivers ) =
            List.partition (\g -> String.startsWith "chan send" g.status) waiting

        sameLine group =
            case List.map Waiting.userLine group of
                first :: rest ->
                    if List.all ((==) first) rest then
                        first

                    else
                        Nothing

                [] ->
                    Nothing

        toWaiter sends group =
            { names = Waiting.names (List.map (.goroutine >> .id) group)
            , count = List.length group
            , sends = sends
            , value =
                case ( sends, group ) of
                    ( True, [ g ] ) ->
                        sentValue sourceLines g

                    _ ->
                        Nothing
            , line = sameLine group
            }

        toWaiters sends group =
            if List.length group > 3 then
                [ toWaiter sends group ]

            else
                List.map (List.singleton >> toWaiter sends) group
    in
    toWaiters True senders ++ toWaiters False receivers


{-| The value in "ch <- value" on the line the goroutine waits on, if it's a variable of its function,
maybe with fields like "job.ID", or written there like 42 or "hi".
-}
sentValue : List String -> GoroutinesData -> Maybe Sent
sentValue sourceLines goroutine =
    let
        frame =
            goroutine.stacktrace |> List.filter (\f -> String.endsWith "main.go" f.file) |> List.head

        code =
            frame
                |> Maybe.andThen (\f -> List.drop (f.line - 1) sourceLines |> List.head)
                |> Maybe.withDefault ""

        variables =
            Maybe.map (\f -> Maybe.withDefault [] f.arguments ++ Maybe.withDefault [] f.locals) frame
                |> Maybe.withDefault []
    in
    case String.split "<-" code of
        [ _, right ] ->
            sentExpression right
                |> Maybe.andThen
                    (\expression ->
                        if isLiteral expression then
                            Just (Err expression)

                        else
                            lookUp (String.split "." expression) variables |> Maybe.map Ok
                    )

        _ ->
            -- more than one on the line: there's no telling which one it waits on
            Nothing


{-| The simple expression at the start of the code after "<-", or Nothing if it's anything else, like a
call or a sum.
-}
sentExpression : String -> Maybe String
sentExpression code =
    let
        text =
            String.trim code

        ( expression, rest ) =
            if String.startsWith "\"" text then
                case String.indexes "\"" text of
                    _ :: end :: _ ->
                        ( String.left (end + 1) text, String.dropLeft (end + 1) text )

                    _ ->
                        ( "", text )

            else
                let
                    length =
                        prefixLength (\c -> Char.isAlphaNum c || c == '_' || c == '.' || c == '-') (String.toList text)
                in
                ( String.left length text, String.dropLeft length text )

        after =
            String.trim rest
    in
    if
        not (String.isEmpty expression || String.contains "\\" expression)
            && (after == "" || List.any (\end -> String.startsWith end after) [ "}", ";", ":", "//", "/*" ])
    then
        Just expression

    else
        Nothing


prefixLength : (Char -> Bool) -> List Char -> Int
prefixLength matches chars =
    case chars of
        c :: rest ->
            if matches c then
                1 + prefixLength matches rest

            else
                0

        [] ->
            0


isLiteral : String -> Bool
isLiteral expression =
    String.startsWith "\"" expression
        || List.member expression [ "true", "false", "nil" ]
        || (String.toFloat expression /= Nothing)


{-| The variable at a path like [ "job", "ID" ]. Of variables with the same name, the last one is the
innermost, the one the code means.
-}
lookUp : List String -> List Variable -> Maybe Variable
lookUp path variables =
    case path of
        [] ->
            Nothing

        name :: fields ->
            variables
                |> List.filter (\(VariableI v) -> v.name == name)
                |> List.reverse
                |> List.head
                |> Maybe.andThen
                    (\((VariableI v) as variable) ->
                        case ( fields, v.kind == ptrKind, v.children ) of
                            ( [], _, _ ) ->
                                Just variable

                            ( _, True, [ VariableI target ] ) ->
                                lookUp fields target.children

                            _ ->
                                lookUp fields v.children
                    )


{-| Kinds of variables, from Go's reflect.Kind
-}
chanKind : Int
chanKind =
    18


ptrKind : Int
ptrKind =
    22

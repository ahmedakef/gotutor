module Steps.Crash exposing (Crash, Detail, Mark, fromStderr)

{-| Explains, in plain words, why a program crashed. The runtime writes the reason to stderr, followed
by the stack of the goroutine that crashed, or of all of them in a deadlock:

    panic: runtime error: index out of range [3] with length 3

    goroutine 1 [running]:
    main.last({0x1400007df00, 0x3, 0x3})
        /data/main.go:9 +0x6c
    main.main()
        /data/main.go:14 +0x100

-}

import Steps.Decoder exposing (GoroutinesData, Variable)
import Steps.Waiting as Waiting


type alias Crash =
    { title : String
    , details : List Detail
    , marks : List Mark
    }


{-| A sentence. If there's a name from the code, it follows the text and ends the sentence.
-}
type alias Detail =
    { text : String
    , name : Maybe String -- e.g. the channel a goroutine waits on
    , line : Maybe Int -- the line it's about, if it isn't the one in the title
    }


{-| A line of the code that has something to do with the crash.
-}
type alias Mark =
    { line : Int
    , label : String
    , waits : Bool -- whether goroutines wait on it, rather than it crashed
    }


{-| A goroutine in stderr.
-}
type alias GoroutineTrace =
    { id : Int
    , status : String -- e.g. "running" or "chan send"
    , line : Maybe Int -- where it is in the user's code
    , function : String -- the function it's in, which can be one of a library
    }


{-| Why the program crashed, or Nothing if it didn't. The goroutines and the global variables of the
last step are where the names of channels come from, stderr doesn't have them.
-}
fromStderr : List Variable -> List GoroutinesData -> String -> Maybe Crash
fromStderr globals goroutines stderr =
    let
        ( beforeStacks, stacks ) =
            splitAtStacks (String.lines stderr)
    in
    case ( lastJust reason beforeStacks, goroutineTraces stacks ) of
        ( Just message, first :: rest ) ->
            if message == "all goroutines are asleep - deadlock!" then
                Just (deadlock globals goroutines (first :: rest))

            else
                Just (panic message first)

        _ ->
            Nothing



-- READING STDERR


{-| The lines before and from the first goroutine's stack. The runtime writes an empty line before it.
debug.PrintStack() doesn't: a program that recovers and prints its own stack didn't crash.
-}
splitAtStacks : List String -> ( List String, List String )
splitAtStacks lines =
    let
        go seen rest =
            case rest of
                "" :: header :: more ->
                    if parseHeader header /= Nothing then
                        ( List.reverse seen, header :: more )

                    else
                        go ("" :: seen) (header :: more)

                line :: more ->
                    go (line :: seen) more

                [] ->
                    ( List.reverse seen, [] )
    in
    go [] lines


{-| What a line says about why the program crashed. The last one before the stacks counts: a deferred
function can panic too, and the program can print such a line itself.
-}
reason : String -> Maybe String
reason line =
    -- not always at the start: the program may have printed something without a new line
    case ( after "fatal error: " line, after "panic: " line ) of
        ( Just message, _ ) ->
            Just message

        ( Nothing, message ) ->
            message


goroutineTraces : List String -> List GoroutineTrace
goroutineTraces lines =
    case lines of
        [] ->
            []

        line :: rest ->
            case parseHeader line of
                Just ( id, status ) ->
                    let
                        frames =
                            -- "created by" is where the goroutine was started, not where it is
                            takeWhile (\l -> l /= "" && not (String.startsWith "created by " l)) rest
                    in
                    { id = id
                    , status = status
                    , line = List.filterMap userLine frames |> List.head
                    , function = List.head frames |> Maybe.map functionName |> Maybe.withDefault ""
                    }
                        :: goroutineTraces (List.drop (List.length frames) rest)

                Nothing ->
                    goroutineTraces rest


{-| The id and the status in e.g. "goroutine 6 [chan receive, 2 minutes]:"
-}
parseHeader : String -> Maybe ( Int, String )
parseHeader line =
    if String.startsWith "goroutine " line && String.endsWith "]:" line then
        Maybe.map2 Tuple.pair
            (String.words line |> List.drop 1 |> List.head |> Maybe.andThen String.toInt)
            (after "[" line |> Maybe.map (String.dropRight 2 >> before ","))

    else
        Nothing


{-| The line number in e.g. "/data/main.<go:9> +0x6c", if it's the user's file.
-}
userLine : String -> Maybe Int
userLine frame =
    after "/main.go:" frame |> Maybe.andThen (before " " >> String.toInt)


{-| The function in e.g. "sync.(\*WaitGroup).Add(0x1400000e130, 0xffffffffffffffff)"
-}
functionName : String -> String
functionName frame =
    case List.reverse (String.indexes "(" frame) of
        arguments :: _ ->
            String.left arguments frame

        [] ->
            frame



-- PANICS


panic : String -> GoroutineTrace -> Crash
panic message goroutine =
    let
        ( what, explanation ) =
            explain message goroutine

        on =
            case goroutine.line of
                Just line ->
                    " on line " ++ String.fromInt line

                Nothing ->
                    ""

        by =
            if goroutine.id == 1 then
                ""

            else
                " in goroutine #" ++ String.fromInt goroutine.id
    in
    { title = "The program crashed" ++ on ++ by ++ ": " ++ what
    , details = [ { text = explanation, name = Nothing, line = Nothing } ]
    , marks =
        case goroutine.line of
            Just line ->
                [ { line = line, label = "✕ crashed here", waits = False } ]

            Nothing ->
                []
    }


{-| A short name for what went wrong, and what it means.
-}
explain : String -> GoroutineTrace -> ( String, String )
explain message goroutine =
    let
        has text =
            String.contains text message
    in
    if has "index out of range [" then
        ( "index out of range", explainIndex message )

    else if has "slice bounds out of range [" then
        ( "slice bounds out of range", explainSlice message )

    else if has "nil pointer dereference" then
        ( "nil pointer dereference", "It used a pointer that is nil: it doesn't point to anything yet." )

    else if has "assignment to entry in nil map" then
        ( "assignment to entry in nil map", "The map was declared but not created. Create it with make first." )

    else if has "integer divide by zero" then
        ( "integer divide by zero", "It divided a whole number by 0." )

    else if String.startsWith "interface conversion: " message then
        ( "interface conversion", explainConversion message )

    else if has "send on closed channel" then
        ( "send on closed channel", "The channel was closed before this send." )

    else if has "close of closed channel" then
        ( "close of closed channel", "The channel was closed already. A channel can be closed only once." )

    else if has "close of nil channel" then
        ( "close of nil channel", "The channel was declared but not created. Create it with make first." )

    else if has "makeslice: len out of range" then
        ( "makeslice: len out of range", "It asked make for a slice whose length is negative or too large." )

    else if has "negative WaitGroup counter" then
        ( "negative WaitGroup counter", "wg.Done() was called more times than wg.Add() asked for." )

    else if has "unlock of unlocked" then
        ( "unlock of unlocked mutex", "It called Unlock() on a lock that nobody holds." )

    else if String.startsWith "main." goroutine.function then
        case valueType message of
            Just type_ ->
                ( "panic", "The code called panic with a value of type " ++ type_ ++ "." )

            Nothing ->
                ( message, "The code called panic with this message." )

    else
        ( message, "The panic comes from " ++ goroutine.function ++ ", which the code called." )


{-| "index out of range [3] with length 3", or "index out of range [-1]"
-}
explainIndex : String -> String
explainIndex message =
    let
        index =
            after "[" message |> Maybe.map (before "]") |> Maybe.withDefault ""

        asked =
            "It asked for index " ++ index ++ ", but "
    in
    case after "with length " message |> Maybe.andThen String.toInt of
        Just 0 ->
            asked ++ "there are no items."

        Just 1 ->
            asked ++ "there is only 1 item, at index 0."

        Just length ->
            asked ++ "there are " ++ String.fromInt length ++ " items, so the last index is " ++ String.fromInt (length - 1) ++ "."

        Nothing ->
            asked ++ "the first index is 0."


{-| "slice bounds out of range [:5] with capacity 3", or "slice bounds out of range [5:3]"
-}
explainSlice : String -> String
explainSlice message =
    let
        bounds =
            after "[" message |> Maybe.map (before "]" >> String.split ":" >> List.map String.toInt)

        size =
            case ( after "with length " message, after "with capacity " message ) of
                ( Just length, _ ) ->
                    Just ("its length is " ++ length)

                ( Nothing, Just capacity ) ->
                    Just ("its capacity is " ++ capacity)

                _ ->
                    Nothing
    in
    case ( bounds, size ) of
        ( Just [ Nothing, Just end ], Just limit ) ->
            "It asked for the part up to index " ++ String.fromInt end ++ ", but " ++ limit ++ "."

        ( Just [ Just start, Just end ], _ ) ->
            "It asked for the part from index "
                ++ String.fromInt start
                ++ ", but the part ends at "
                ++ String.fromInt end
                ++ ". Without an end, as in s["
                ++ String.fromInt start
                ++ ":], it ends at the length."

        _ ->
            "It asked for a part that isn't inside the slice or string."


{-| "interface conversion: interface {} is string, not int", or "… is not fmt.Stringer: missing method String"
-}
explainConversion : String -> String
explainConversion message =
    case ( after " is " message |> Maybe.map (String.split ", not "), after "missing method " message ) of
        ( Just [ "nil", wanted ], _ ) ->
            "The interface is nil: it holds no value, so it can't be converted to " ++ wanted ++ "."

        ( Just [ actual, wanted ], _ ) ->
            "The value in the interface is of type " ++ actual ++ ", not " ++ wanted ++ "."

        ( _, Just method ) ->
            "The value in the interface has no method " ++ method ++ "."

        _ ->
            "The value in the interface has another type than the one asked for."


{-| The type in "(main.E) 0x1400000c018": the runtime doesn't write what's in a struct.
-}
valueType : String -> Maybe String
valueType message =
    case String.split ") 0x" message of
        [ type_, _ ] ->
            if String.startsWith "(" type_ then
                Just (String.dropLeft 1 type_)

            else
                Nothing

        _ ->
            Nothing



-- DEADLOCKS


deadlock : List Variable -> List GoroutinesData -> List GoroutineTrace -> Crash
deadlock globals goroutines traces =
    let
        wait trace =
            let
                -- the last step is from before the deadlock, so what it says about a goroutine
                -- is only right if the goroutine was already waiting there
                channel =
                    goroutines
                        |> List.filter (\g -> g.goroutine.id == trace.id && g.status == trace.status && Waiting.userLine g == trace.line)
                        |> List.head
                        |> Maybe.andThen (Waiting.channelName globals goroutines)
            in
            Waiting.explain trace.status trace.line channel
                |> Maybe.map (\w -> { line = w.line, what = w.what, channel = w.channel })
                |> Maybe.withDefault { line = trace.line, what = "", channel = Nothing }

        detail ( w, ids ) =
            { text =
                names ids
                    ++ (if List.length ids == 1 then
                            " waits"

                        else
                            " wait"
                       )
                    ++ (w.line |> Maybe.map (\line -> " on line " ++ String.fromInt line) |> Maybe.withDefault "")
                    ++ (if String.isEmpty w.what then
                            ""

                        else
                            " " ++ w.what
                       )
                    ++ (if w.channel == Nothing then
                            "."

                        else
                            ""
                       )
            , name = w.channel
            , line = w.line
            }

        mark ( maybeLine, ids ) =
            maybeLine
                |> Maybe.map
                    (\line ->
                        { line = line
                        , label =
                            names ids
                                ++ (if List.length ids == 1 then
                                        " waits here"

                                    else
                                        " wait here"
                                   )
                        , waits = True
                        }
                    )
    in
    { title =
        if List.length traces == 1 then
            "Deadlock: the only goroutine left is waiting, so nothing can wake it up"

        else
            "Deadlock: every goroutine is waiting for another one, so none can go on"
    , details = groupBy wait traces |> List.map (Tuple.mapSecond (List.map .id) >> detail)
    , marks = groupBy .line traces |> List.filterMap (Tuple.mapSecond (List.map .id) >> mark)
    }


{-| E.g. "main", "#6 and #7", or "8 goroutines"
-}
names : List Int -> String
names ids =
    let
        name id =
            if id == 1 then
                "main"

            else
                "#" ++ String.fromInt id
    in
    case ids of
        [ a ] ->
            name a

        [ a, b ] ->
            name a ++ " and " ++ name b

        [ a, b, c ] ->
            name a ++ ", " ++ name b ++ " and " ++ name c

        _ ->
            String.fromInt (List.length ids) ++ " goroutines"



-- HELPERS


after : String -> String -> Maybe String
after separator text =
    String.indexes separator text
        |> List.head
        |> Maybe.map (\i -> String.dropLeft (i + String.length separator) text)


{-| The text before the separator, or all of it if it doesn't have one.
-}
before : String -> String -> String
before separator text =
    String.split separator text |> List.head |> Maybe.withDefault text


lastJust : (a -> Maybe b) -> List a -> Maybe b
lastJust f list =
    List.filterMap f list |> List.reverse |> List.head


takeWhile : (a -> Bool) -> List a -> List a
takeWhile keep list =
    case list of
        x :: rest ->
            if keep x then
                x :: takeWhile keep rest

            else
                []

        [] ->
            []


{-| The items with the same key together, in the order the keys first show up.
-}
groupBy : (a -> key) -> List a -> List ( key, List a )
groupBy key list =
    case list of
        [] ->
            []

        x :: rest ->
            let
                ( same, others ) =
                    List.partition (\y -> key y == key x) rest
            in
            ( key x, x :: same ) :: groupBy key others

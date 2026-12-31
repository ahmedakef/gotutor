module Steps.Timeline exposing (Bar, Doing(..), Row, rows)

{-| When each goroutine ran, waited, or was ready but not its turn, over all the steps of a trace.
-}

import Dict exposing (Dict)
import Steps.Decoder exposing (GoroutinesData, StackFrame, Step, Variable(..))
import Steps.Waiting as Waiting


{-| A goroutine and what it did, in the order of the steps.
-}
type alias Row =
    { id : Int
    , name : String -- the call that started it, e.g. cook("rice")
    , startedOn : Maybe Int -- the line of its go statement
    , bars : List Bar
    }


{-| Steps in a row during which the goroutine did the same.
-}
type alias Bar =
    { doing : Doing
    , first : Int -- the first of its steps, counted from 1
    , count : Int
    }


type Doing
    = Running
    | Waiting
    | Ready


{-| A row while it's being built, with the last bar first.
-}
type alias Draft =
    { name : String
    , named : Bool -- whether the name has its argument already
    , startedOn : Maybe Int
    , bars : List Bar
    }


{-| A row for every goroutine that has user code on its stack in some step, by ID.
It goes over the whole trace, so call it once per trace and not on every step.
-}
rows : List Step -> List Row
rows steps =
    let
        addStep step ( number, drafts ) =
            ( number + 1
            , List.foldl identity
                drafts
                (List.indexedMap (\index goroutine -> addGoroutine number (index == 0) goroutine) step.goroutinesData)
            )
    in
    List.foldl addStep ( 1, Dict.empty ) steps
        |> Tuple.second
        |> Dict.toList
        |> List.map
            (\( id, draft ) ->
                { id = id
                , name = draft.name
                , startedOn = draft.startedOn
                , bars = List.reverse draft.bars
                }
            )


{-| Adds what the goroutine does in a step. The first goroutine of a step is the one that runs its line.
-}
addGoroutine : Int -> Bool -> GoroutinesData -> Dict Int Draft -> Dict Int Draft
addGoroutine number isFirst goroutine drafts =
    let
        userFrames =
            List.filter isUserFrame goroutine.stacktrace

        id =
            goroutine.goroutine.id

        doing =
            if isFirst || goroutine.status == "running" then
                Running

            else if Waiting.explain goroutine.status Nothing Nothing /= Nothing then
                Waiting

            else
                Ready
    in
    case List.reverse userFrames of
        [] ->
            drafts

        startFrame :: _ ->
            let
                draft =
                    Dict.get id drafts
                        |> Maybe.withDefault
                            { name = functionName startFrame
                            , named = False
                            , startedOn = goroutine.goroutine.goStatementLoc |> Maybe.andThen userLine
                            , bars = []
                            }

                -- the arguments can be read for sure only while the goroutine stops at a line itself:
                -- anywhere else it may not have stored them yet
                withName =
                    if isFirst && not draft.named then
                        { draft | name = call startFrame, named = True }

                    else
                        draft
            in
            Dict.insert id { withName | bars = addToBars number doing draft.bars } drafts


addToBars : Int -> Doing -> List Bar -> List Bar
addToBars number doing bars =
    case bars of
        last :: rest ->
            if last.doing == doing && last.first + last.count == number then
                { last | count = last.count + 1 } :: rest

            else
                { doing = doing, first = number, count = 1 } :: bars

        [] ->
            [ { doing = doing, first = number, count = 1 } ]


isUserFrame : StackFrame -> Bool
isUserFrame frame =
    String.endsWith "main.go" frame.file


userLine : { a | file : String, line : Int } -> Maybe Int
userLine location =
    if String.endsWith "main.go" location.file then
        Just location.line

    else
        Nothing


functionName : StackFrame -> String
functionName frame =
    if String.startsWith "main." frame.function.name then
        String.dropLeft 5 frame.function.name

    else
        frame.function.name


{-| The function with its first argument that's short to write, so calls of the same function look
different: cook("rice"), or worker(…, 3) when the argument isn't the first one.
-}
call : StackFrame -> String
call frame =
    let
        isResult (VariableI var) =
            -- Delve marks results with this bit, and lists them with the arguments
            modBy 2 (var.flags // 16) == 1 || String.startsWith "~r" var.name

        arguments =
            frame.arguments |> Maybe.withDefault [] |> List.filter (not << isResult) |> List.indexedMap Tuple.pair

        firstShort =
            arguments
                |> List.filterMap (\( index, argument ) -> shortValue argument |> Maybe.map (Tuple.pair index))
                |> List.head
    in
    case firstShort of
        Just ( 0, value ) ->
            functionName frame ++ "(" ++ value ++ ")"

        Just ( _, value ) ->
            functionName frame ++ "(…, " ++ value ++ ")"

        Nothing ->
            functionName frame


{-| A string, number or bool as it's written in code, or Nothing for other types.
-}
shortValue : Variable -> Maybe String
shortValue (VariableI var) =
    if not (String.isEmpty var.unreadable) || var.onlyAddr then
        Nothing

    else if var.kind == stringKind then
        let
            oneLine =
                String.replace "\n" "\\n" var.value
        in
        Just
            ("\""
                ++ (if String.length oneLine > 12 then
                        String.left 11 oneLine ++ "…"

                    else
                        oneLine
                   )
                ++ "\""
            )

    else if var.kind >= boolKind && var.kind <= float64Kind && not (String.isEmpty var.value) then
        Just var.value

    else
        Nothing


{-| Kinds of variables, from Go's reflect.Kind. The numbers are between bool and float64.
-}
boolKind : Int
boolKind =
    1


float64Kind : Int
float64Kind =
    14


stringKind : Int
stringKind =
    24

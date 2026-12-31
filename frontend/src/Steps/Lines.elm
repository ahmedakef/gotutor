module Steps.Lines exposing (Picked(..), Runs, at, nextFrom, pick, previousFrom, runs)

{-| Finds the steps at which a line runs, and the lines that never run.
-}

import Dict exposing (Dict)
import Set exposing (Set)
import Steps.Decoder exposing (Step)
import Steps.Waiting as Waiting


{-| The steps of each line, counted from 1, in order. Lines that never run aren't in it.
-}
type alias Runs =
    Dict Int (List Int)


{-| The line the user clicked.
-}
type Picked
    = Runs Int -- a line that runs
    | DidNotRun Int String -- a line that doesn't, and how to say so


{-| It goes over the whole trace, so call it once per trace and not on every step.
-}
runs : List Step -> Runs
runs steps =
    let
        add ( number, step ) dict =
            -- the first goroutine is the one that runs the step's line
            case List.head step.goroutinesData |> Maybe.andThen Waiting.userLine of
                Just line ->
                    Dict.update line (Maybe.withDefault [] >> (::) number >> Just) dict

                Nothing ->
                    dict
    in
    List.indexedMap (\i step -> ( i + 1, step )) steps
        |> List.foldr add Dict.empty


at : Int -> Runs -> List Int
at line dict =
    Dict.get line dict |> Maybe.withDefault []


nextFrom : Int -> List Int -> Maybe Int
nextFrom position steps =
    List.filter (\step -> step > position) steps |> List.head


previousFrom : Int -> List Int -> Maybe Int
previousFrom position steps =
    List.filter (\step -> step < position) steps |> List.maximum


{-| What a click on the line picks, or Nothing for a line that has nothing to run, like a comment, or
that may have run without a step.
-}
pick : { runs : Runs, sourceCode : String, isCut : Bool } -> Int -> Maybe Picked
pick trace line =
    if Dict.member line trace.runs then
        Just (Runs line)

    else
        let
            lines =
                scan trace.sourceCode
        in
        if List.any (\l -> l.number == line && didNotRun trace.runs lines l) lines then
            Just
                (DidNotRun line
                    (if trace.isCut || List.any runsBeforeMain lines then
                        "this line didn't run in these steps"

                     else
                        "this line didn't run"
                    )
                )

        else
            Nothing



-- LINES THAT DIDN'T RUN


{-| A line of the source code.
-}
type alias Line =
    { number : Int
    , code : String -- without comments, what's in strings, and the spaces around it
    , block : Maybe Int -- the block of statements it starts in; Nothing in a list of values, a type, …
    , startsStatement : Bool -- whether it isn't the rest of the statement on the line before
    }


{-| Whether the line would have a step if it had run. The tracer has no step for some lines that run,
e.g. "select {" or an if that the compiler already knows the result of, so this says no when in doubt.
-}
didNotRun : Runs -> List Line -> Line -> Bool
didNotRun dict lines line =
    let
        startsWith prefixes =
            List.any (\prefix -> String.startsWith prefix line.code) prefixes

        isCondition =
            startsWith [ "if ", "for ", "switch ", "} else if " ]

        -- the compiler leaves a condition out when it's made of constants
        mayBeConstant =
            List.any (\l -> String.startsWith "const" l.code) lines
                || List.any (\word -> String.contains word line.code) [ "true", "false" ]

        ranInBlock isOnThatSide =
            List.any (\l -> l.block == line.block && isOnThatSide l.number && Dict.member l.number dict) lines

        assignsToItself =
            case String.split " = " line.code of
                [ to, from ] ->
                    to == from

                _ ->
                    False
    in
    (line.block /= Nothing)
        && line.startsStatement
        && not (String.isEmpty line.code)
        && (not (startsWith [ "}", "{", ")", "]", "_", "case ", "default", "func ", "const", "type ", "select", "fallthrough", "var (", "var _" ]) || isCondition)
        && not (String.endsWith ":" line.code)
        && not (isCondition && mayBeConstant)
        && not assignsToItself
        -- a value without any size needs no code
        && not (String.contains "struct{}" line.code || String.endsWith "{}" line.code)
        -- when the lines around it in its block ran, it ran too
        && not (ranInBlock (\number -> number < line.number) && ranInBlock (\number -> number > line.number))


{-| Whether the line runs code before main starts: init functions, and calls in the values of global
variables. There are no steps for those, so a line they run looks like it didn't.
-}
runsBeforeMain : Line -> Bool
runsBeforeMain line =
    (line.block == Nothing)
        && (String.startsWith "func init(" line.code || (String.contains "=" line.code && String.contains "(" line.code))


{-| Where the scanner is in the source code.
-}
type alias Scanner =
    { mode : Mode
    , escaped : Bool -- whether the last character is a \ in a string
    , open : List Open -- the brackets that are open, the innermost first
    , blocks : Int -- how many blocks were found so far
    , code : String -- of the line, up to here
    , previous : String -- the code of the last line that has any
    , number : Int
    , block : Maybe Int -- at the start of the line
    , startsInCode : Bool
    , lines : List Line -- the last one first
    }


type Mode
    = Code
    | LineComment
    | BlockComment
    | Quoted Char


type Open
    = Block Int
    | Other -- a bracket around values, parameters, the fields of a type, …


{-| The lines of a Go program. It only knows brackets, strings and comments, and expects code that's
formatted like gofmt does.
-}
scan : String -> List Line
scan sourceCode =
    String.foldl scanChar
        { mode = Code
        , escaped = False
        , open = []
        , blocks = 0
        , code = ""
        , previous = ""
        , number = 1
        , block = Nothing
        , startsInCode = True
        , lines = []
        }
        (sourceCode ++ "\n")
        |> .lines
        |> List.reverse


scanChar : Char -> Scanner -> Scanner
scanChar char s =
    if char == '\n' then
        endLine s

    else
        case s.mode of
            LineComment ->
                s

            BlockComment ->
                if char == '/' && s.escaped then
                    { s | mode = Code, escaped = False }

                else
                    -- here it's whether the last character is a *
                    { s | escaped = char == '*' }

            Quoted quote ->
                if s.escaped then
                    { s | escaped = False }

                else if char == quote then
                    { s | mode = Code, code = s.code ++ String.fromChar char }

                else
                    { s | escaped = char == '\\' && quote /= '`' }

            Code ->
                scanCode char { s | code = s.code ++ String.fromChar char }


scanCode : Char -> Scanner -> Scanner
scanCode char s =
    if char == '"' || char == '\'' || char == '`' then
        { s | mode = Quoted char }

    else if String.endsWith "//" s.code then
        { s | mode = LineComment, code = String.dropRight 2 s.code }

    else if String.endsWith "/*" s.code then
        { s | mode = BlockComment, code = String.dropRight 2 s.code }

    else if char == '(' || char == '[' then
        { s | open = Other :: s.open }

    else if char == '{' then
        if opensBlock s then
            { s | open = Block (s.blocks + 1) :: s.open, blocks = s.blocks + 1 }

        else
            { s | open = Other :: s.open }

    else if char == ')' || char == ']' || char == '}' then
        { s | open = List.drop 1 s.open }

    else
        s


{-| Whether the { that the code ends with starts a block of statements: "if x {" and not "Point{".
-}
opensBlock : Scanner -> Bool
opensBlock s =
    let
        before =
            String.dropRight 1 s.code

        hasFunc =
            String.contains "func" before
    in
    if String.endsWith "struct " before || String.endsWith "interface " before then
        False

    else if not (String.isEmpty (String.trim before)) && not (String.endsWith " " before) then
        False

    else
        case s.open of
            (Block _) :: _ ->
                True

            _ ->
                hasFunc


endLine : Scanner -> Scanner
endLine s =
    let
        code =
            String.trim s.code

        -- each case has its own statements, and a goto can skip what's before a label
        startsNewBlock =
            String.startsWith "case " code || String.endsWith ":" code

        ( open, blocks ) =
            case s.open of
                (Block _) :: rest ->
                    if startsNewBlock then
                        ( Block (s.blocks + 1) :: rest, s.blocks + 1 )

                    else
                        ( s.open, s.blocks )

                _ ->
                    ( s.open, s.blocks )

        line =
            { number = s.number
            , code = code
            , block = s.block
            , startsStatement = s.startsInCode && endsStatement s.previous
            }

        mode =
            if s.mode == LineComment then
                Code

            else
                s.mode
    in
    { s
        | mode = mode
        , escaped = False
        , open = open
        , blocks = blocks
        , code = ""
        , previous =
            if String.isEmpty code then
                s.previous

            else
                code
        , number = s.number + 1
        , block = innermostBlock open
        , startsInCode = mode == Code
        , lines = line :: s.lines
    }


{-| The block, when the next line starts in one and not inside a list of values in it.
-}
innermostBlock : List Open -> Maybe Int
innermostBlock open =
    case open of
        (Block id) :: _ ->
            Just id

        _ ->
            Nothing


{-| Whether the code can be the end of a statement, by the rules Go inserts semicolons with.
-}
endsStatement : String -> Bool
endsStatement code =
    String.endsWith "++" code
        || String.endsWith "--" code
        || (String.right 1 code
                |> String.uncons
                |> Maybe.map (\( char, _ ) -> Char.isAlphaNum char || Set.member char statementEnds || Char.toCode char > 127)
                |> Maybe.withDefault True
           )


statementEnds : Set Char
statementEnds =
    Set.fromList (String.toList "_)]}{\"'`;:")

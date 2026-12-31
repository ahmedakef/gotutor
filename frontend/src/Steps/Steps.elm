module Steps.Steps exposing (..)

import Browser.Dom
import Dict
import Helpers.Common as Common
import Helpers.Http as HttpHelper
import Http
import Json.Encode
import Steps.Decoder exposing (..)
import Steps.DefaultProgram as DefaultProgram
import Steps.Lines as Lines
import Steps.Timeline as Timeline
import Task



-- Init


init : Route -> Maybe String -> ( State, Cmd Msg )
init route savedCode =
    case ( route, savedCode ) of
        ( Home (Just id), _ ) ->
            -- shared links take priority over locally saved code
            ( Loading, getSharedCode id )

        ( _, Just code ) ->
            if sameProgram code DefaultProgram.sourceCode then
                -- the user came back to the default program, its steps are ready
                defaultProgram

            else
                -- the user came back to their own program, it runs when they press Visualize
                ( Success (initialState Edit code), Cmd.none )

        _ ->
            defaultProgram


{-| The default program with its steps, which are generated ahead of time.
-}
defaultProgram : ( State, Cmd Msg )
defaultProgram =
    ( Success (initialState View DefaultProgram.sourceCode), getInitSteps )


{-| The state the page starts in once it knows which program to show.
-}
initialState : Mode -> String -> StepsState
initialState mode sourceCode =
    StepsState mode emptyExecutionResponse 0 sourceCode Nothing (Scroll 0 0) Nothing Nothing Nothing { showOnlyExportedFields = True, showMemoryAddresses = False } Nothing [] False Dict.empty Nothing


{-| Whether two programs are the same, ignoring the whitespace around them and line endings.
-}
sameProgram : String -> String -> Bool
sameProgram a b =
    let
        normalize =
            String.replace "\u{000D}\n" "\n" >> String.trim
    in
    normalize a == normalize b



-- Model


type Route
    = Home (Maybe String) -- String is the id parameter


type alias StepsState =
    { mode : Mode
    , executionResponse : ExecutionResponse
    , position : Int
    , sourceCode : String
    , highlightedLine : Maybe Int
    , scroll : Scroll
    , errorMessage : Maybe String
    , programError : Maybe String -- the last compile, run or format error of sourceCode, sent to the LLM
    , shareUrl : Maybe String
    , config : Config
    , pointing : Maybe Pointing -- the pointer under the mouse
    , timeline : List Timeline.Row -- of executionResponse's steps, see withResponse
    , showAllGoroutines : Bool -- whether the timeline shows every goroutine, not only the first few
    , lineRuns : Lines.Runs -- the steps each line runs at, see withResponse
    , pickedLine : Maybe Lines.Picked -- the line the user clicked
    }


{-| A pointer under the mouse, and the arrow from its row to the row of the variable it points to.
-}
type alias Pointing =
    { from : String -- the pointer's row id
    , arrow : Maybe Arrow
    }


{-| Where the arrow starts and ends, in the coordinates of the program state's content.
-}
type alias Arrow =
    { x1 : Float
    , y1 : Float
    , x2 : Float
    , y2 : Float
    , width1 : Float -- the width of the pointer's row
    , width2 : Float -- the width of the row it ends at
    , to : String -- the id of the row it ends at
    }


type alias Config =
    { showOnlyExportedFields : Bool
    , showMemoryAddresses : Bool
    }


type State
    = Success StepsState
    | Failure String
    | Loading


type Mode
    = Edit
    | View
    | WaitingSteps
    | WaitingSourceCode
    | WaitingLLM


type alias Scroll =
    { top : Float
    , left : Float
    }



-- Msg


type Msg
    = GotExecutionResponse (Result String ExecutionResponse)
    | GotExampleSourceCode (Result Http.Error String)
    | GotFmt (Result String FmtResponse)
    | GotShareID (Result Http.Error String)
    | GotSharedCode (Result Http.Error String)
    | GotFixedCode (Result String FixCodeResponse)
    | EditCode
    | OnScroll Scroll
    | CodeUpdated String
    | Visualize
    | Next
    | Prev
    | SliderChange Int
    | Highlight Int
    | Unhighlight Int
    | ExampleSelected String
    | Fmt
    | Share
    | FixCodeWithAI
    | ShowOnlyExportedFields Bool
    | ShowMemoryAddresses Bool
    | ScrollResult (Result Browser.Dom.Error ())
    | PointAt String (List String)
    | StopPointing
    | ShowAllGoroutines Bool
    | LineClicked Int
    | GotArrow String (Result Browser.Dom.Error Arrow)



-- load data


backendUrl : Common.Env -> String
backendUrl env =
    case env of
        Common.Dev ->
            "http://localhost:8080"

        Common.Prod ->
            "https://backend.gotutor.dev"


getSteps : String -> Common.Env -> Cmd Msg
getSteps sourceCode env =
    Http.request
        { method = "POST"
        , headers = []
        , url = backendUrl env ++ "/GetExecutionSteps"
        , body = Http.jsonBody (Json.Encode.object [ ( "source_code", Json.Encode.string sourceCode ) ])
        , expect = HttpHelper.expectJson GotExecutionResponse executionResponseDecoder
        , timeout = Just (180 * 1000) -- ms
        , tracker = Nothing
        }


getInitSteps : Cmd Msg
getInitSteps =
    Http.get
        { url = "initialProgram/steps.json"
        , expect = HttpHelper.expectJson GotExecutionResponse executionResponseDecoder
        }


getExampleSourceCode : String -> Cmd Msg
getExampleSourceCode example =
    Http.get
        { url = "examples/" ++ example
        , expect = Http.expectString GotExampleSourceCode
        }


getFmt : String -> Common.Env -> Cmd Msg
getFmt sourceCode env =
    Http.request
        { method = "POST"
        , headers = []
        , url = backendUrl env ++ "/fmt"
        , body =
            Http.multipartBody
                [ Http.stringPart "body" sourceCode
                , Http.stringPart "imports" "true"
                ]
        , expect = HttpHelper.expectJson GotFmt fmtResponseDecoder
        , timeout = Just (60 * 1000) -- ms
        , tracker = Nothing
        }


getFixCode : String -> Maybe String -> Common.Env -> Cmd Msg
getFixCode sourceCode maybeError env =
    let
        bodyFields =
            ( "source_code", Json.Encode.string sourceCode )
                :: (case maybeError of
                        Just error ->
                            [ ( "error", Json.Encode.string error ) ]

                        Nothing ->
                            []
                   )
    in
    Http.request
        { method = "POST"
        , headers = []
        , url = backendUrl env ++ "/fix-code"
        , body = Http.jsonBody (Json.Encode.object bodyFields)
        , expect = HttpHelper.expectJson GotFixedCode fixCodeResponseDecoder
        , timeout = Just (120 * 1000) -- ms
        , tracker = Nothing
        }


callShare : String -> Cmd Msg
callShare sourceCode =
    Http.request
        { method = "POST"
        , headers = []
        , url = "https://play.golang.org/share"
        , body = Http.stringBody "text/plain" sourceCode
        , expect = Http.expectString GotShareID
        , timeout = Just (60 * 1000) -- ms
        , tracker = Nothing
        }


getSharedCode : String -> Cmd Msg
getSharedCode id =
    Http.request
        { method = "GET"
        , headers = []
        , url = "https://play.golang.org/p/" ++ id ++ ".go"
        , body = Http.emptyBody
        , expect = Http.expectString GotSharedCode
        , timeout = Just (60 * 1000) -- ms
        , tracker = Nothing
        }


shareUrl : String -> String
shareUrl id =
    "https://gotutor.dev/?id=" ++ id


{-| The state with a new trace. What goes over all the steps is made here, once per trace.
-}
withResponse : ExecutionResponse -> StepsState -> StepsState
withResponse response stepsState =
    { stepsState
        | executionResponse = response
        , timeline = Timeline.rows response.steps
        , showAllGoroutines = False
        , lineRuns = Lines.runs response.steps
        , pickedLine = Nothing
    }


goToPosition : StepsState -> Int -> ( State, Cmd Msg )
goToPosition stepsState position =
    let
        stepsCount =
            List.length stepsState.executionResponse.steps

        -- position 0 means "no step", so only allow it when there are no steps
        clampedPosition =
            clamp (min 1 stepsCount) stepsCount position

        newState =
            { stepsState | position = clampedPosition, pointing = Nothing }

        scrollCmd =
            case getCurrentLine newState of
                Just line ->
                    scrollToLineIfNeeded line (String.lines newState.sourceCode |> List.length)

                Nothing ->
                    Cmd.none
    in
    ( Success newState, scrollCmd )


{-| Goes to the next step the line runs at, or from the last one back to the first. A line without
anything to run undoes the last click.
-}
clickLine : StepsState -> Int -> ( State, Cmd Msg )
clickLine stepsState line =
    let
        steps =
            Lines.at line stepsState.lineRuns

        newState =
            { stepsState
                | pickedLine =
                    Lines.pick
                        { runs = stepsState.lineRuns
                        , sourceCode = stepsState.sourceCode
                        , isCut = stepsState.executionResponse.stopReason /= Nothing
                        }
                        line
            }
    in
    case ( Lines.nextFrom stepsState.position steps, steps ) of
        ( Just step, _ ) ->
            goToPosition newState step

        ( Nothing, first :: _ ) ->
            goToPosition newState first

        ( Nothing, [] ) ->
            ( Success newState, Cmd.none )


scrollToLineIfNeeded : Int -> Int -> Cmd Msg
scrollToLineIfNeeded lineNumber totalLines =
    Browser.Dom.getViewportOf "code-textarea"
        |> Task.andThen
            (\viewport ->
                let
                    lineHeight =
                        viewport.scene.height / toFloat totalLines

                    lineTop =
                        lineHeight * toFloat (lineNumber - 1)

                    lineBottom =
                        lineTop + lineHeight

                    visibleTop =
                        viewport.viewport.y

                    visibleBottom =
                        visibleTop + viewport.viewport.height
                in
                if lineTop < visibleTop || lineBottom > visibleBottom then
                    Browser.Dom.setViewportOf "code-textarea" viewport.viewport.x (max 0 (lineTop - viewport.viewport.height / 2))

                else
                    Task.succeed ()
            )
        |> Task.attempt ScrollResult


{-| The id of the program state's scrolling content, which the pointer arrows are drawn over.
-}
stateContentId : String
stateContentId =
    "state-content"


{-| Measures where the arrow from the pointer's row to its target's row goes. When the target's
row isn't shown, e.g. it's the field of a collapsed struct, the arrow ends at the innermost row
around it that is. It fails when none is shown, e.g. their frame is collapsed.
-}
measureArrow : String -> List String -> Cmd Msg
measureArrow from to =
    let
        shown id =
            Browser.Dom.getElement id
                |> Task.map
                    (\e ->
                        if e.element.height > 0 then
                            Just ( id, e )

                        else
                            Nothing
                    )
                |> Task.onError (\_ -> Task.succeed Nothing)

        firstShown ids =
            case ids of
                id :: rest ->
                    shown id
                        |> Task.andThen
                            (\found ->
                                case found of
                                    Just e ->
                                        Task.succeed e

                                    Nothing ->
                                        firstShown rest
                            )

                [] ->
                    Task.fail (Browser.Dom.NotFound (String.join ", " to))
    in
    Task.map4
        (\content viewport source ( targetId, target ) ->
            let
                -- rows are measured on the page; the arrow is drawn in the content, which scrolls
                x e =
                    e.element.x - content.element.x + viewport.viewport.x

                y e =
                    e.element.y - content.element.y + viewport.viewport.y + e.element.height / 2
            in
            { x1 = x source
            , y1 = y source
            , x2 = x target
            , y2 = y target
            , width1 = source.element.width
            , width2 = target.element.width
            , to = targetId
            }
        )
        (Browser.Dom.getElement stateContentId)
        (Browser.Dom.getViewportOf stateContentId)
        (Browser.Dom.getElement from)
        (firstShown to)
        |> Task.attempt (GotArrow from)


getCurrentLine : StepsState -> Maybe Int
getCurrentLine stepsState =
    stepsState.executionResponse.steps
        |> List.take stepsState.position
        |> List.reverse
        |> List.head
        |> Maybe.andThen
            (\step ->
                List.head step.goroutinesData
                    |> Maybe.map .stacktrace
                    |> Maybe.map (List.filter (\frame -> String.endsWith "main.go" frame.file))
                    |> Maybe.andThen List.head
                    |> Maybe.map .line
            )



-- Update


{-| Source code the user is working on, used to persist it across page refreshes.
The initial load (default or shared program) is not counted as the user's code.
-}
userSourceCode : State -> Maybe String
userSourceCode state =
    case state of
        Success successState ->
            Just successState.sourceCode

        _ ->
            Nothing


update : Msg -> State -> Common.Env -> ( State, Cmd Msg )
update msg state env =
    case state of
        Success successState ->
            let
                currentConfig =
                    successState.config
            in
            case msg of
                GotExecutionResponse gotExecutionStepsResponseResult ->
                    case gotExecutionStepsResponseResult of
                        Ok executionResponse ->
                            ( Success (withResponse executionResponse { successState | position = 1, mode = View, errorMessage = Nothing, programError = Nothing, pointing = Nothing }), Cmd.none )

                        Err err ->
                            case successState.mode of
                                WaitingSteps ->
                                    -- waiting after clicking visualize
                                    ( Success (withResponse emptyExecutionResponse { successState | mode = Edit, position = 0, errorMessage = Just err, programError = Just err }), Cmd.none )

                                _ ->
                                    ( Success { successState | mode = Edit, errorMessage = Just ("Error while getting execution steps: " ++ err) }, Cmd.none )

                GotExampleSourceCode sourceCodeResult ->
                    case sourceCodeResult of
                        Ok sourceCode ->
                            ( Success { successState | sourceCode = sourceCode, mode = Edit, errorMessage = Nothing, programError = Nothing }, Cmd.none )

                        Err err ->
                            ( Success { successState | mode = Edit, errorMessage = Just ("Error while reading example source code: " ++ HttpHelper.errorToString err) }, Cmd.none )

                GotFmt fmtResponseResult ->
                    case fmtResponseResult of
                        Ok fmtResponse ->
                            ( Success { successState | sourceCode = fmtResponse.body, mode = Edit, errorMessage = Nothing }, Cmd.none )

                        Err err ->
                            ( Success { successState | mode = Edit, errorMessage = Just ("Error while formatting source code: " ++ err), programError = Just err }, Cmd.none )

                GotFixedCode fixCodeResponseResult ->
                    case fixCodeResponseResult of
                        Ok fixCodeResponse ->
                            ( Success { successState | sourceCode = fixCodeResponse.fixedCode, mode = Edit, errorMessage = Nothing, programError = Nothing }, Cmd.none )

                        Err err ->
                            ( Success { successState | mode = Edit, errorMessage = Just ("Error while fixing code with AI: " ++ err) }, Cmd.none )

                GotShareID shareResult ->
                    case shareResult of
                        Ok id ->
                            ( Success { successState | shareUrl = Just (shareUrl id) }, Cmd.none )

                        Err err ->
                            ( Success { successState | mode = Edit, errorMessage = Just ("Error while sharing source code: " ++ HttpHelper.errorToString err) }, Cmd.none )

                CodeUpdated code ->
                    ( Success { successState | sourceCode = code, shareUrl = Nothing }, Cmd.none )

                EditCode ->
                    ( Success { successState | mode = Edit }, Cmd.none )

                OnScroll scroll ->
                    ( Success { successState | scroll = scroll }, Cmd.none )

                Visualize ->
                    ( Success (withResponse emptyExecutionResponse { successState | mode = WaitingSteps, position = 0 }), getSteps successState.sourceCode env )

                Next ->
                    goToPosition successState (successState.position + 1)

                Prev ->
                    goToPosition successState (successState.position - 1)

                SliderChange position ->
                    goToPosition successState position

                Highlight line ->
                    ( Success { successState | highlightedLine = Just line }, Cmd.none )

                Unhighlight _ ->
                    ( Success { successState | highlightedLine = Nothing }, Cmd.none )

                ExampleSelected example ->
                    ( Success { successState | mode = WaitingSourceCode }, getExampleSourceCode example )

                Fmt ->
                    ( Success { successState | mode = WaitingSourceCode }, getFmt successState.sourceCode env )

                FixCodeWithAI ->
                    ( Success { successState | mode = WaitingLLM }, getFixCode successState.sourceCode successState.programError env )

                Share ->
                    ( state, callShare successState.sourceCode )

                ShowOnlyExportedFields showOnlyExportedFields ->
                    ( Success { successState | config = { currentConfig | showOnlyExportedFields = showOnlyExportedFields } }, Cmd.none )

                PointAt from to ->
                    ( Success { successState | pointing = Just { from = from, arrow = Nothing } }, measureArrow from to )

                LineClicked line ->
                    if successState.mode == View then
                        clickLine successState line

                    else
                        ( state, Cmd.none )

                ShowAllGoroutines showAll ->
                    ( Success { successState | showAllGoroutines = showAll }, Cmd.none )

                StopPointing ->
                    ( Success { successState | pointing = Nothing }, Cmd.none )

                GotArrow from result ->
                    case ( successState.pointing, result ) of
                        ( Just pointing, Ok arrow ) ->
                            if pointing.from == from then
                                ( Success { successState | pointing = Just { pointing | arrow = Just arrow } }, Cmd.none )

                            else
                                ( state, Cmd.none )

                        _ ->
                            ( state, Cmd.none )

                ShowMemoryAddresses showMemoryAddresses ->
                    ( Success { successState | config = { currentConfig | showMemoryAddresses = showMemoryAddresses } }, Cmd.none )

                _ ->
                    ( state, Cmd.none )

        Failure _ ->
            ( state, Cmd.none )

        Loading ->
            case msg of
                GotSharedCode sharedCodeResult ->
                    case sharedCodeResult of
                        Ok sharedCode ->
                            ( Success (initialState WaitingSteps sharedCode), getSteps sharedCode env )

                        Err err ->
                            ( Failure ("Error while loading shared source code: " ++ HttpHelper.errorToString err), Cmd.none )

                _ ->
                    ( state, Cmd.none )

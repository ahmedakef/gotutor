module Steps.View exposing (..)

import Char
import Css
import Css.Global
import Helpers.Hex
import Html as UnSytyled
import Html.Attributes
import Html.Events
import Html.Lazy
import Html.Styled exposing (..)
import Html.Styled.Attributes exposing (..)
import Html.Styled.Events exposing (..)
import Html.Styled.Keyed as Keyed
import Icons
import Json.Decode as Json
import Steps.Arrays as Arrays
import Steps.Channel as Channel
import Steps.Crash as Crash exposing (Crash)
import Steps.Decoder exposing (..)
import Steps.Lines as Lines
import Steps.Pointers as Pointers exposing (Pointee(..))
import Steps.Steps exposing (..)
import Steps.Timeline as Timeline
import Steps.Waiting as Waiting exposing (Waiting)
import Styles
import Svg
import Svg.Attributes as SvgAttr
import SyntaxHighlight as SH
import Tailwind.Breakpoints as Bp
import Tailwind.Theme as Tw
import Tailwind.Utilities as Tw


{-| The editor and program state panes, followed by the output panel.
-}
view : State -> List (Html Msg)
view state =
    case state of
        Success stepsState ->
            let
                visualizeState =
                    stateToVisualize stepsState
            in
            [ main_
                [ css
                    [ Tw.flex
                    , Tw.flex_col
                    , Bp.lg
                        [ Tw.grid
                        , Tw.grid_cols_2
                        , Css.property "grid-template-rows" "minmax(0, 1fr)"
                        , Tw.flex_1
                        , Tw.min_h_0
                        ]
                    ]
                ]
                [ editorPane stepsState visualizeState
                , statePane visualizeState
                ]
            , outputPanel visualizeState
            ]

        Failure error ->
            [ centered
                [ div [ css [ Styles.card, Tw.w_full, Tw.max_w_lg, Tw.p_5 ] ]
                    [ div [ css [ Tw.flex, Tw.items_center, Tw.gap_2, Tw.text_color Tw.red_700, Tw.font_semibold ] ]
                        [ Icons.circleAlert 18, text "Couldn't load the program" ]
                    , pre [ css [ Styles.mono, Tw.text_xs, Tw.whitespace_pre_wrap, Tw.break_words, Tw.text_color Tw.slate_700, Tw.bg_color Tw.slate_50, Tw.rounded_md, Tw.p_3, Tw.mt_3, Tw.mb_4 ] ]
                        [ text error ]
                    , a [ href "", target "_self", css [ Styles.buttonSecondary ] ] [ text "Reload" ]
                    ]
                ]
            ]

        Loading ->
            [ centered
                [ img [ src "static/gopher.png", alt "", height 64 ] []
                , div [ css [ Tw.flex, Tw.items_center, Tw.gap_2, Tw.text_color Tw.slate_500 ] ]
                    [ spinner 16, text "Loading program…" ]
                ]
            ]


centered : List (Html msg) -> Html msg
centered content =
    main_
        [ css
            [ Tw.flex_1
            , Tw.flex
            , Tw.flex_col
            , Tw.items_center
            , Tw.justify_center
            , Tw.gap_4
            , Tw.p_8
            , Css.minHeight (Css.vh 60)
            ]
        ]
        content


spinner : Int -> Html msg
spinner size =
    span [ css [ Tw.inline_flex, Tw.animate_spin ] ] [ Icons.loader size ]


type alias VisualizeState =
    { lastStep : Maybe Step
    , previousStep : Maybe Step -- the one before lastStep
    , stdout : String
    , stderr : String
    , duration : String
    , packageVars : List Variable
    , sourceCode : String
    , scroll : Scroll
    , currentLine : Maybe Int
    , highlightedLine : Maybe Int
    , mode : Mode
    , flashMessage : Maybe String
    , config : Config
    , stopReason : Maybe String
    , crash : Maybe Crash -- why the program crashed, on the last step
    , pointing : Maybe Pointing
    }


stateToVisualize : StepsState -> VisualizeState
stateToVisualize stepsState =
    let
        response =
            stepsState.executionResponse

        stepsBackwards =
            response.steps
                |> List.take stepsState.position
                |> List.reverse

        lastStep =
            List.head stepsBackwards

        packageVars =
            lastStep |> Maybe.map .packageVars |> Maybe.withDefault []

        goroutines =
            lastStep |> Maybe.map .goroutinesData |> Maybe.withDefault []

        -- a program that crashed before main started, e.g. in a global variable's value, has no steps
        atEnd =
            stepsState.position >= List.length response.steps
    in
    { lastStep = lastStep
    , previousStep = List.drop 1 stepsBackwards |> List.head
    , stdout = response.stdout
    , stderr = response.stderr
    , duration = response.duration
    , packageVars = packageVars
    , sourceCode = stepsState.sourceCode
    , scroll = stepsState.scroll
    , currentLine =
        List.head goroutines
            |> Maybe.map (.stacktrace >> filterUserFrames)
            |> Maybe.andThen List.head
            |> Maybe.map .line
    , highlightedLine = stepsState.highlightedLine
    , mode = stepsState.mode
    , flashMessage = stepsState.errorMessage
    , config = stepsState.config
    , stopReason = response.stopReason
    , crash =
        if atEnd && response.stopReason == Nothing then
            Crash.fromStderr packageVars goroutines response.stderr

        else
            Nothing
    , pointing = stepsState.pointing
    }


filterUserFrames : List StackFrame -> List StackFrame
filterUserFrames stack =
    stack
        |> List.filter (\frame -> String.endsWith "main.go" frame.file)



-- EDITOR PANE


editorPane : StepsState -> VisualizeState -> Html Msg
editorPane stepsState state =
    section
        [ attribute "aria-label" "Editor"
        , css
            [ Tw.flex
            , Tw.flex_col
            , Tw.min_h_0
            , Tw.bg_color Tw.white
            , Tw.border_b
            , Bp.lg [ Tw.border_b_0, Tw.border_r ]
            ]
        ]
        [ editorToolbar stepsState state
        , codeView stepsState state
        , stepControls stepsState
        ]


editorToolbar : StepsState -> VisualizeState -> Html Msg
editorToolbar stepsState state =
    div [ css [ Styles.panelHeader ] ]
        [ div [ css [ Tw.flex, Tw.flex_wrap, Tw.items_center, Tw.gap_2, Tw.min_w_0 ] ]
            (exampleSelector
                :: (case state.mode of
                        Edit ->
                            [ button [ type_ "button", onClick Fmt, css [ Styles.buttonSecondary, Styles.buttonSm ] ]
                                [ Icons.alignLeft 14, text "Format" ]
                            ]

                        View ->
                            [ button [ type_ "button", onClick Share, css [ Styles.buttonSecondary, Styles.buttonSm ] ]
                                [ Icons.share 14, text "Share" ]
                            , case stepsState.shareUrl of
                                Just url ->
                                    span
                                        [ title "Click to select the link, then copy it"
                                        , css
                                            [ Styles.mono
                                            , Tw.select_all
                                            , Tw.truncate
                                            , Tw.max_w_xs
                                            , Tw.text_xs
                                            , Tw.leading_5
                                            , Tw.px_2
                                            , Tw.py_1
                                            , Tw.rounded_md
                                            , Tw.border
                                            , Tw.border_color Tw.slate_200
                                            , Tw.bg_color Tw.slate_50
                                            , Tw.text_color Tw.slate_700
                                            ]
                                        ]
                                        [ text url ]

                                Nothing ->
                                    text ""
                            ]

                        _ ->
                            []
                   )
            )
        , editOrViewButton state.mode
        ]


codeView : StepsState -> VisualizeState -> Html Msg
codeView stepsState state =
    let
        currentLine =
            Maybe.withDefault 0 state.currentLine

        highlightedLine =
            Maybe.withDefault 0 state.highlightedLine

        highlightModeHighlightedLine =
            if highlightedLine == currentLine then
                Nothing

            else
                Maybe.map (\_ -> SH.Highlight) state.highlightedLine

        crashMarks =
            state.crash |> Maybe.map .marks |> Maybe.withDefault []

        -- the lines goroutines wait on, marked with ⏸ unless the step's line is there too
        markWaitingLines code =
            state.lastStep
                |> Maybe.map (.goroutinesData >> Waiting.waitingLines)
                |> Maybe.withDefault []
                |> List.append (crashMarks |> List.filter .waits |> List.map .line)
                |> List.filter (\line -> line /= currentLine)
                |> List.foldl (\line -> SH.highlightLines (Just SH.Del) (line - 1) line) code
    in
    div
        [ css
            [ case state.mode of
                Edit ->
                    Tw.bg_color Tw.slate_50

                _ ->
                    Tw.bg_color Tw.white
            ]
        , class "code-container"
        ]
        [ div
            [ class "code-view-container"
            , class "code-style"
            , style "transform"
                ("translate("
                    ++ String.fromFloat -state.scroll.left
                    ++ "px, "
                    ++ String.fromFloat -state.scroll.top
                    ++ "px)"
                )
            , css
                [ Css.property "will-change" "transform"
                , Css.pointerEvents Css.none
                , if state.mode == View then
                    Css.Global.descendants (unrunLineStyle stepsState.pickedLine ++ List.map (crashMarkStyle state.sourceCode) crashMarks)

                  else
                    Css.batch []
                ]
            ]
            [ case state.mode of
                View ->
                    SH.go state.sourceCode
                        |> Result.map markWaitingLines
                        |> Result.map (SH.highlightLines highlightModeHighlightedLine (highlightedLine - 1) highlightedLine)
                        |> Result.map (SH.highlightLines (Just SH.Add) (currentLine - 1) currentLine)
                        |> Result.map (SH.toBlockHtml (Just 1))
                        |> Result.withDefault
                            (UnSytyled.pre [] [ UnSytyled.code [ Html.Attributes.class "elmsh" ] [ UnSytyled.text state.sourceCode ] ])
                        |> Html.Styled.fromUnstyled

                _ ->
                    SH.go state.sourceCode
                        |> Result.map (SH.toBlockHtml (Just 1))
                        |> Result.withDefault
                            (UnSytyled.pre [] [ UnSytyled.code [ Html.Attributes.class "elmsh" ] [ UnSytyled.text state.sourceCode ] ])
                        |> Html.Styled.fromUnstyled
            ]
        , textarea
            [ onInput CodeUpdated
            , on "scroll"
                (Json.map2 Scroll
                    (Json.at [ "target", "scrollTop" ] Json.float)
                    (Json.at [ "target", "scrollLeft" ] Json.float)
                    |> Json.map OnScroll
                )
            , on "click" (Json.map LineClicked clickedLine)
            , title
                (if state.mode == View then
                    "Click a line to go to the next time it runs"

                 else
                    ""
                )
            , value state.sourceCode
            , readonly (not (state.mode == Edit))
            , id "code-textarea"
            , class "code-style"
            , class "code-textarea"
            , class "code-textarea-lc"
            , class "thin-scroll"
            , spellcheck False
            , attribute "aria-label" "Go source code"
            , css
                [ Css.cursor
                    (case state.mode of
                        Edit ->
                            Css.text_

                        _ ->
                            Css.default
                    )
                ]
            ]
            []
        , case ( state.mode, stepsState.pickedLine ) of
            ( View, Just picked ) ->
                pickedLineView stepsState crashMarks picked

            _ ->
                text ""
        ]


{-| The line of the code that was clicked, from where the click put the cursor. It fails when the
click selected text, e.g. to copy it.
-}
clickedLine : Json.Decoder Int
clickedLine =
    Json.map3
        (\start end code ->
            if start == end then
                Json.succeed (List.length (String.indexes "\n" (String.left start code)) + 1)

            else
                Json.fail "text is selected"
        )
        (Json.at [ "target", "selectionStart" ] Json.int)
        (Json.at [ "target", "selectionEnd" ] Json.int)
        (Json.at [ "target", "value" ] Json.string)
        |> Json.andThen identity


{-| Grays the line that was clicked when it didn't run.
-}
unrunLineStyle : Maybe Lines.Picked -> List Css.Global.Snippet
unrunLineStyle picked =
    case picked of
        Just (Lines.DidNotRun line _) ->
            [ Css.Global.selector (".elmsh-line:nth-child(" ++ String.fromInt line ++ ")") [ Tw.bg_color Tw.slate_100 ] ]

        _ ->
            []


{-| The label of the line that was clicked: which time it runs, with buttons for the times before and
after, or that it didn't run. It's over the textarea, so that the buttons can be clicked, and moves with it.
-}
pickedLineView : StepsState -> List Crash.Mark -> Lines.Picked -> Html Msg
pickedLineView stepsState crashMarks picked =
    let
        position =
            stepsState.position

        timeButton label step iconHtml =
            button
                [ type_ "button"
                , onClick (SliderChange (Maybe.withDefault position step))
                , disabled (step == Nothing)
                , title label
                , attribute "aria-label" label
                , css
                    [ Tw.inline_flex
                    , Tw.items_center
                    , Tw.justify_center
                    , Tw.w_5
                    , Tw.h_full
                    , Tw.p_0
                    , Tw.bg_color Tw.transparent
                    , Tw.rounded_full
                    , Tw.cursor_pointer
                    , Css.hover [ Tw.bg_color Tw.cyan_600 ]
                    , Css.disabled [ Css.opacity (Css.num 0.4), Tw.cursor_default, Tw.bg_color Tw.transparent ]
                    ]
                ]
                [ iconHtml ]

        ( line, look, content ) =
            case picked of
                Lines.DidNotRun number note ->
                    ( number, Css.batch [ Tw.bg_color Tw.slate_500, Tw.px_2 ], [ text note ] )

                Lines.Runs number ->
                    let
                        steps =
                            Lines.at number stepsState.lineRuns

                        count =
                            List.length steps

                        label =
                            if count == 1 then
                                "runs once"

                            else if List.member position steps then
                                "time " ++ String.fromInt (List.length (List.filter (\step -> step <= position) steps)) ++ " of " ++ String.fromInt count

                            else
                                "runs " ++ String.fromInt count ++ " times"
                    in
                    if steps == [ position ] then
                        -- there's no other time to go to
                        ( number, Css.batch [ Tw.bg_color Tw.cyan_700, Tw.px_2 ], [ text label ] )

                    else
                        ( number
                        , Tw.bg_color Tw.cyan_700
                        , [ timeButton "The time before" (Lines.previousFrom position steps) (Icons.chevronLeft 12)
                          , span [ css [ Tw.tabular_nums ] ] [ text label ]
                          , timeButton "The next time" (Lines.nextFrom position steps) (Icons.chevronRight 12)
                          ]
                        )

        code =
            String.lines stepsState.sourceCode |> List.drop (line - 1) |> List.head |> Maybe.withDefault ""

        -- a crash's label comes right after the code, so this one goes after it
        crashLabel =
            crashMarks
                |> List.filter (\mark -> mark.line == line)
                |> List.map (\mark -> String.length mark.label + 4)
                |> List.maximum
                |> Maybe.withDefault 0

        afterCode =
            "var(--code-pad) + var(--gutter-w) + var(--gutter-pad) + "
                ++ String.fromInt (columns code + 3 + crashLabel)
                ++ "ch - "
                ++ String.fromFloat stepsState.scroll.left
                ++ "px"
    in
    div
        [ class "code-style"
        , css
            [ Css.position Css.absolute
            , Css.zIndex (Css.int 3)
            , Css.property "top" ("calc(var(--code-pad) + " ++ String.fromInt (line - 1) ++ " * var(--code-line-height) - " ++ String.fromFloat stepsState.scroll.top ++ "px)")
            , Tw.inset_x_0
            , Css.property "height" "var(--code-line-height)"
            , Tw.flex
            , Tw.items_center
            , Tw.pointer_events_none
            , Tw.pr_5
            ]
        ]
        [ -- it puts the label after the code, and shrinks so that the label of a long line stays in sight
          div [ css [ Css.property "flex" ("0 1 max(0px, " ++ afterCode ++ ")") ] ] []
        , div
            [ attribute "role" "status"
            , css
                [ look
                , Tw.pointer_events_auto
                , Tw.inline_flex
                , Tw.items_center
                , Tw.shrink_0
                , Css.height (Css.rem 1.125)
                , Css.property "font" ("600 0.6875rem/1.125rem " ++ Styles.sansFontStack)
                , Tw.rounded_full
                , Tw.whitespace_nowrap
                , Tw.text_color Tw.white
                ]
            ]
            content
        ]


{-| Colors a line of the highlighted code red, with a label after its code.
-}
crashMarkStyle : String -> Crash.Mark -> Css.Global.Snippet
crashMarkStyle sourceCode mark =
    let
        code =
            String.lines sourceCode |> List.drop (mark.line - 1) |> List.head |> Maybe.withDefault ""

        -- the label's font is smaller than the code's, so it needs more of its own characters
        labelStart =
            toFloat (columns code + 3) * 0.8125 / 0.6875
    in
    Css.Global.selector (".elmsh-line:nth-child(" ++ String.fromInt mark.line ++ ")")
        [ Tw.bg_color Tw.red_100
        , Css.property "box-shadow" "inset 2px 0 0 #dc2626"
        , Css.after
            [ Css.property "content" ("\"" ++ mark.label ++ "\"")
            , Css.position Css.absolute
            , Css.property "top" "calc((var(--code-line-height) - 1rem) / 2)"
            , Css.property "left" ("calc(var(--gutter-w) + var(--gutter-pad) + " ++ String.fromFloat labelStart ++ "ch)")
            , Css.fontSize (Css.rem 0.6875)
            , Css.lineHeight (Css.rem 1)
            , Tw.px_2
            , Tw.rounded_full
            , Tw.font_semibold
            , Tw.whitespace_nowrap
            , Tw.bg_color Tw.red_600
            , Tw.text_color Tw.white
            ]
        ]


{-| How many characters wide a line of code is, with tabs of 4 like the editor's.
-}
columns : String -> Int
columns line =
    String.foldl
        (\char width ->
            if char == '\t' then
                width + 4 - modBy 4 width

            else
                width + 1
        )
        0
        line


stepControls : StepsState -> Html Msg
stepControls stepsState =
    let
        total =
            List.length stepsState.executionResponse.steps

        position =
            stepsState.position

        hasSteps =
            total > 0

        atStart =
            not hasSteps || position <= 1

        atEnd =
            not hasSteps || position >= total

        -- as wide as it gets, so that the slider doesn't move when the step gets another digit
        positionWidth =
            Css.property "min-width" (String.fromInt (String.length (String.fromInt total)) ++ "ch")

        buttons =
            div [ css [ Tw.flex, Tw.items_center, Tw.gap_3 ] ]
                [ div [ css [ Tw.flex, Tw.items_center, Tw.gap_1 ] ]
                    [ stepButton "First step" (SliderChange 1) atStart (Icons.chevronFirst 16)
                    , stepButton "Previous step (←)" Prev atStart (Icons.chevronLeft 16)
                    , stepButton "Next step (→)" Next atEnd (Icons.chevronRight 16)
                    , stepButton "Last step" (SliderChange total) atEnd (Icons.chevronLast 16)
                    ]
                , if hasSteps then
                    div [ css [ Tw.text_sm, Tw.text_color Tw.slate_500, Tw.tabular_nums, Tw.whitespace_nowrap ] ]
                        [ text "Step "
                        , span [ css [ Tw.inline_block, Tw.text_right, positionWidth, Tw.font_semibold, Tw.text_color Tw.slate_900 ] ] [ text (String.fromInt position) ]
                        , text (" / " ++ String.fromInt total)
                        ]

                  else
                    div [ css [ Styles.muted, Tw.whitespace_nowrap ] ] [ text "Press Visualize to record steps" ]
                ]

        -- the steps the line that was clicked runs at
        ticks =
            case ( stepsState.mode, stepsState.pickedLine ) of
                ( View, Just (Lines.Runs line) ) ->
                    Html.Lazy.lazy2 sliderTicks total (Lines.at line stepsState.lineRuns) |> Html.Styled.fromUnstyled

                _ ->
                    text ""

        slider style =
            div [ css [ Tw.relative, Tw.min_w_0, style ] ] [ ticks, sliderInput ]

        sliderInput =
            input
                [ type_ "range"
                , Html.Styled.Attributes.min "1"
                , Html.Styled.Attributes.max (String.fromInt total)
                , Html.Styled.Attributes.value (String.fromInt position)
                , onInput (String.toInt >> Maybe.withDefault 1 >> SliderChange)
                , disabled (not hasSteps)
                , attribute "aria-label" "Execution step"
                , css [ Tw.block, Tw.relative, Tw.w_full, Tw.min_w_0 ]
                ]
                []
    in
    div [ css [ Tw.flex_none, Tw.border_t, Tw.px_3, Tw.pt_1, Tw.pb_2 ] ]
        [ if List.length stepsState.timeline > 1 then
            timelineView stepsState total buttons slider

          else
            div [ css [ Tw.flex, Tw.items_center, Tw.gap_3 ] ] [ buttons, slider Tw.flex_1 ]
        , p [ css [ Tw.text_color Tw.slate_400, Css.fontSize (Css.px 11) ] ]
            [ text "Your code is sent to our server for execution and cached to improve performance. We don't share it." ]
        ]


{-| A tick on the slider for each of the steps, where the middle of the 40px wide gopher is at that step.
They're behind the slider, whose track lets them show through.
-}
sliderTicks : Int -> List Int -> UnSytyled.Html msg
sliderTicks total steps =
    let
        tick step =
            UnSytyled.div
                [ Html.Attributes.style "position" "absolute"
                , Html.Attributes.style "top" "14px"
                , Html.Attributes.style "height" "12px"
                , Html.Attributes.style "width" "2px"
                , Html.Attributes.style "margin-left" "-1px"
                , Html.Attributes.style "background" "#0891b2"
                , Html.Attributes.style "left"
                    ("calc(20px + (100% - 40px) * " ++ String.fromFloat (toFloat (step - 1) / toFloat (Basics.max 1 (total - 1))) ++ ")")
                ]
                []
    in
    UnSytyled.div [ Html.Attributes.attribute "aria-hidden" "true" ] (List.map tick steps)


{-| How many goroutines the timeline shows at first.
-}
timelineRows : Int
timelineRows =
    8


{-| The buttons and the slider, and under them a row per goroutine with what it did at each step.
Each step has a column as wide as all others, and the slider's gopher stands in the middle of its step's.
-}
timelineView : StepsState -> Int -> Html Msg -> (Css.Style -> Html Msg) -> Html Msg
timelineView stepsState total buttons slider =
    let
        count =
            List.length stepsState.timeline

        shown =
            if stepsState.showAllGoroutines then
                stepsState.timeline

            else
                List.take timelineRows stepsState.timeline

        -- the gopher is 40px wide, so its middle can't get closer than 20px to the slider's ends
        sideRoom =
            20

        sliderInset =
            "calc((100% - " ++ String.fromInt (2 * sideRoom) ++ "px) / " ++ String.fromInt (2 * total) ++ ")"

        -- the slider stays in sight when there are many rows to scroll through
        sticky =
            Css.batch [ Css.position Css.sticky, Css.top Css.zero, Tw.z_10, Tw.bg_color Tw.white ]

        rowView row =
            let
                label =
                    "#" ++ String.fromInt row.id ++ " " ++ row.name
            in
            [ div
                [ title
                    (label
                        ++ (case row.startedOn of
                                Just line ->
                                    ", started by the go statement on line " ++ String.fromInt line

                                Nothing ->
                                    ""
                           )
                    )
                , css
                    [ Styles.mono
                    , Tw.text_xs
                    , Tw.leading_5
                    , Tw.text_color Tw.slate_700
                    , Tw.truncate

                    -- a long name doesn't make the column wider
                    , Css.width Css.zero
                    , Css.minWidth (Css.pct 100)
                    ]
                ]
                [ text label ]
            , div [ css [ Tw.relative, Tw.h_5, Tw.overflow_hidden, Css.margin2 Css.zero (Css.px sideRoom) ] ]
                [ Html.Lazy.lazy2 timelineBars total row.bars |> Html.Styled.fromUnstyled
                , div
                    [ style "left" (percent (toFloat stepsState.position - 0.5) total)
                    , css [ Tw.absolute, Tw.inset_y_0, Css.width (Css.px 2), Css.marginLeft (Css.px -1), Tw.bg_color Tw.slate_900, Tw.pointer_events_none ]
                    ]
                    []
                ]
            ]
    in
    div []
        [ div
            [ class "thin-scroll"
            , css
                [ Tw.grid
                , Tw.grid_cols_1
                , Bp.sm [ Css.property "grid-template-columns" "auto minmax(0, 1fr)" ]
                , Tw.gap_x_3
                , Tw.items_center
                , Css.maxHeight (Css.vh 40)
                , Tw.overflow_y_auto
                , Tw.overscroll_contain
                ]
            ]
            (div [ css [ Bp.sm [ sticky, Css.property "align-self" "stretch", Tw.flex, Tw.items_center ] ] ] [ buttons ]
                :: div [ css [ sticky, Css.property "padding" ("0 " ++ sliderInset) ] ]
                    [ slider Tw.w_full ]
                :: List.concatMap rowView shown
            )
        , div [ css [ Tw.flex, Tw.flex_wrap, Tw.items_center, Tw.gap_x_4, Tw.gap_y_1, Tw.py_1_dot_5, Styles.muted ] ]
            [ timelineLegend Timeline.Running
            , timelineLegend Timeline.Waiting
            , timelineLegend Timeline.Ready
            , span [ title "A step is a line that runs. A long time.Sleep can take as few steps as a short one." ] [ text "Counted in steps, not in time" ]
            , if count > timelineRows then
                button
                    [ type_ "button"
                    , onClick (ShowAllGoroutines (not stepsState.showAllGoroutines))
                    , css [ Styles.buttonSecondary, Tw.h_6, Tw.px_2, Tw.text_xs ]
                    ]
                    [ text
                        (if stepsState.showAllGoroutines then
                            "Show the first " ++ String.fromInt timelineRows

                         else
                            "Show all " ++ String.fromInt count ++ " goroutines"
                        )
                    ]

              else
                text ""
            ]
        ]


timelineLegend : Timeline.Doing -> Html msg
timelineLegend doing =
    let
        look =
            timelineLook doing
    in
    span [ css [ Tw.inline_flex, Tw.items_center, Tw.gap_1_dot_5 ] ]
        [ span [ style "background" look.color, style "height" (String.fromInt look.height ++ "px"), css [ Tw.w_3, Tw.rounded_sm ] ] []
        , text look.name
        ]


timelineLook : Timeline.Doing -> { name : String, color : String, height : Int }
timelineLook doing =
    case doing of
        Timeline.Running ->
            { name = "running", color = "#0891b2", height = 14 }

        Timeline.Waiting ->
            { name = "waiting", color = "#fdba74", height = 6 }

        Timeline.Ready ->
            { name = "ready, not its turn", color = "#cbd5e1", height = 6 }


{-| part of total, in percent
-}
percent : Float -> Int -> String
percent part total =
    String.fromFloat (100 * part / toFloat total) ++ "%"


{-| A goroutine's bars. They're the same at every step, so this is called lazily: a long trace has
many. They have no elm-css styles, which would each need a class.
-}
timelineBars : Int -> List Timeline.Bar -> UnSytyled.Html Msg
timelineBars total bars =
    let
        barView bar =
            let
                look =
                    timelineLook bar.doing

                last =
                    bar.first + bar.count - 1
            in
            UnSytyled.div
                [ Html.Attributes.title
                    (look.name
                        ++ (if bar.count == 1 then
                                ", step " ++ String.fromInt bar.first

                            else
                                ", steps " ++ String.fromInt bar.first ++ " to " ++ String.fromInt last
                           )
                    )
                , Html.Attributes.style "position" "absolute"
                , Html.Attributes.style "top" "0"
                , Html.Attributes.style "height" "100%"
                , Html.Attributes.style "left" (percent (toFloat (bar.first - 1)) total)
                , Html.Attributes.style "width" (percent (toFloat bar.count) total)
                , Html.Attributes.style "cursor" "pointer"
                , Html.Attributes.style "background-color" "transparent"
                , Html.Attributes.style "background-repeat" "repeat-x"
                , Html.Attributes.style "background-position" "0 50%"
                , Html.Attributes.style "background-image"
                    (if total <= 60 then
                        -- a gap after each step
                        "linear-gradient(to right, " ++ look.color ++ " calc(100% - 1px), transparent calc(100% - 1px))"

                     else
                        "linear-gradient(" ++ look.color ++ ", " ++ look.color ++ ")"
                    )
                , Html.Attributes.style "background-size" (percent 1 bar.count ++ " " ++ String.fromInt look.height ++ "px")
                , Html.Events.on "click" (Json.map SliderChange (clickedStep bar))
                ]
                []
    in
    UnSytyled.div [ Html.Attributes.attribute "aria-hidden" "true" ] (List.map barView bars)


{-| The step of the bar that was clicked, from where in the bar the click was.
-}
clickedStep : Timeline.Bar -> Json.Decoder Int
clickedStep bar =
    Json.map2
        (\x width ->
            bar.first + clamp 0 (bar.count - 1) (floor (x / Basics.max 1 width * toFloat bar.count))
        )
        (Json.field "offsetX" Json.float)
        (Json.at [ "currentTarget", "offsetWidth" ] Json.float)


stepButton : String -> Msg -> Bool -> Html Msg -> Html Msg
stepButton label msg isDisabled iconHtml =
    button
        [ type_ "button"
        , onClick msg
        , disabled isDisabled
        , title label
        , attribute "aria-label" label
        , css [ Styles.buttonGhost, Styles.iconButton, Tw.h_8, Tw.w_8 ]
        ]
        [ iconHtml ]


editOrViewButton : Mode -> Html Msg
editOrViewButton mode =
    case mode of
        Edit ->
            button [ type_ "button", onClick Visualize, css [ Styles.buttonPrimary, Styles.buttonSm ] ]
                [ Icons.play 14, text "Visualize" ]

        View ->
            button [ type_ "button", onClick EditCode, css [ Styles.buttonSecondary, Styles.buttonSm ] ]
                [ Icons.squarePen 14, text "Edit code" ]

        WaitingSteps ->
            busyButton "Running…"

        WaitingSourceCode ->
            busyButton "Loading…"

        WaitingLLM ->
            busyButton "Asking AI…"


busyButton : String -> Html msg
busyButton label =
    button [ type_ "button", disabled True, css [ Styles.buttonPrimary, Styles.buttonSm ] ]
        [ spinner 14, text label ]


exampleSelector : Html Msg
exampleSelector =
    select
        [ css [ Styles.select ]
        , onInput ExampleSelected
        , attribute "aria-label" "Load an example"
        ]
        [ option [ value "gotutor.txt", Html.Styled.Attributes.default True ] [ text "GoTutor Example" ]
        , optgroup [ attribute "label" "Basics" ]
            [ option [ value "pointers.txt" ] [ text "Pointers" ]
            , option [ value "slices.txt" ] [ text "Slices share an array" ]
            , option [ value "recursion.txt" ] [ text "Recursion" ]
            , option [ value "closures.txt" ] [ text "Closures" ]
            , option [ value "crash.txt" ] [ text "A crash to fix" ]
            ]
        , optgroup [ attribute "label" "Goroutines" ]
            [ option [ value "waitgroup.txt" ] [ text "WaitGroup" ]
            , option [ value "channels.txt" ] [ text "Buffered channel" ]
            , option [ value "select.txt" ] [ text "Select" ]
            , option [ value "mutex.txt" ] [ text "Mutex" ]
            , option [ value "worker-pool.txt" ] [ text "Worker pool" ]
            , option [ value "sieve.txt" ] [ text "Prime sieve" ]
            , option [ value "deadlock.txt" ] [ text "A deadlock to fix" ]
            ]
        ]



-- STATE PANE


statePane : VisualizeState -> Html Msg
statePane state =
    let
        goroutines =
            state.lastStep
                |> Maybe.map .goroutinesData
                |> Maybe.withDefault []
                |> List.filter (\g -> not (List.isEmpty (filterUserFrames g.stacktrace)))

        vars =
            { config = state.config
            , targets = Pointers.targets state.packageVars goroutines
            , goroutines = goroutines
            , sourceLines =
                -- in the other modes the code may not be what the steps are from anymore
                if state.mode == View then
                    String.lines state.sourceCode

                else
                    []
            , atFunctionStart = False
            , pointingAt = state.pointing |> Maybe.andThen .arrow |> Maybe.map .to
            , scope = ""
            }
    in
    section
        [ attribute "aria-label" "Program state"
        , css [ Tw.flex, Tw.flex_col, Tw.min_h_0, Tw.bg_color Tw.slate_50 ]
        ]
        [ div [ css [ Styles.panelHeader ] ]
            [ h2 [ css [ Tw.text_sm, Tw.font_semibold, Tw.text_color Tw.slate_900 ] ] [ text "Program state" ]
            , configView state.config
            ]
        , div
            [ id stateContentId
            , class "thin-scroll"
            , css
                [ Tw.flex_1
                , Tw.min_h_0
                , Tw.overflow_auto
                , Tw.overscroll_contain
                , Tw.p_4
                , Tw.flex
                , Tw.flex_col
                , Tw.gap_5
                , Tw.relative
                ]
            ]
            [ backendStateView state
            , globalsView { vars | scope = Pointers.globalScope } state.packageVars
            , goroutinesView vars state.packageVars goroutines (sharedArrays vars state.previousStep state.packageVars goroutines)
            , case state.pointing |> Maybe.andThen .arrow of
                Just a ->
                    arrowView a

                Nothing ->
                    text ""
            ]
        ]


{-| What the variable rows need to know: the settings, and what pointers point to.
-}
type alias VarsContext =
    { config : Config
    , targets : Pointers.Targets
    , goroutines : List GoroutinesData
    , sourceLines : List String
    , atFunctionStart : Bool -- see frameView
    , pointingAt : Maybe String -- the id of the row the arrow of the pointer under the mouse ends at
    , scope : String -- the frame the variables are in, see Pointers.frameScope
    }


{-| A curved arrow from a pointer's row to its target's row. Between rows in the same column it
bends out to the left; to a row in another column, it goes from the side facing it.
-}
arrowView : Arrow -> Html msg
arrowView a =
    let
        n =
            String.fromFloat

        curve ( sx, sy ) ( c1x, c2x ) ( ex, ey ) =
            "M " ++ n sx ++ " " ++ n sy ++ " C " ++ n c1x ++ " " ++ n sy ++ ", " ++ n c2x ++ " " ++ n ey ++ ", " ++ n ex ++ " " ++ n ey

        d =
            if a.x2 >= a.x1 + a.width1 then
                -- the target is to the right
                let
                    mid =
                        (a.x1 + a.width1 + a.x2) / 2
                in
                curve ( a.x1 + a.width1, a.y1 ) ( mid, mid ) ( a.x2 - 4, a.y2 )

            else if a.x2 + a.width2 <= a.x1 then
                -- the target is to the left
                let
                    mid =
                        (a.x1 + a.x2 + a.width2) / 2
                in
                curve ( a.x1, a.y1 ) ( mid, mid ) ( a.x2 + a.width2 + 4, a.y2 )

            else
                let
                    -- it bends more for rows further apart; the content's padding is the room left of the rows
                    cx =
                        Basics.max 3 (Basics.min a.x1 a.x2 - 24 - abs (a.y2 - a.y1) * 0.15)
                in
                curve ( a.x1 - 2, a.y1 ) ( cx, cx ) ( a.x2 - 4, a.y2 )
    in
    Svg.svg
        [ SvgAttr.width "1"
        , SvgAttr.height "1"
        , SvgAttr.style "position: absolute; top: 0; left: 0; overflow: visible; pointer-events: none; z-index: 10"
        , Html.Attributes.attribute "aria-hidden" "true"
        ]
        [ Svg.defs []
            [ Svg.marker
                [ SvgAttr.id "pointer-arrowhead"
                , SvgAttr.viewBox "0 0 10 10"
                , SvgAttr.refX "8"
                , SvgAttr.refY "5"
                , SvgAttr.markerWidth "7"
                , SvgAttr.markerHeight "7"
                , SvgAttr.orient "auto-start-reverse"
                ]
                [ Svg.path [ SvgAttr.d "M 0 0 L 10 5 L 0 10 z", SvgAttr.fill "#0891b2" ] [] ]
            ]
        , Svg.path
            [ SvgAttr.d d
            , SvgAttr.fill "none"
            , SvgAttr.stroke "#0891b2"
            , SvgAttr.strokeWidth "1.5"
            , SvgAttr.markerEnd "url(#pointer-arrowhead)"
            ]
            []
        ]
        |> Html.Styled.fromUnstyled


configView : Config -> Html Msg
configView config =
    div [ css [ Tw.flex, Tw.flex_wrap, Tw.items_center, Tw.gap_x_4, Tw.gap_y_1, Tw.text_xs, Tw.text_color Tw.slate_600 ] ]
        [ label [ css [ Tw.flex, Tw.items_center, Tw.gap_1_dot_5, Tw.cursor_pointer ] ]
            [ input [ type_ "checkbox", onCheck ShowOnlyExportedFields, checked config.showOnlyExportedFields, css [ Styles.checkbox ] ] []
            , text "Exported fields only"
            ]
        , label [ css [ Tw.flex, Tw.items_center, Tw.gap_1_dot_5, Tw.cursor_pointer ] ]
            [ input [ type_ "checkbox", onCheck ShowMemoryAddresses, checked config.showMemoryAddresses, css [ Styles.checkbox ] ] []
            , text "Memory addresses"
            ]
        ]


backendStateView : VisualizeState -> Html Msg
backendStateView state =
    let
        waitingMessage =
            case state.mode of
                WaitingSteps ->
                    Just "Waiting for backend to get execution steps... ⏳"

                WaitingSourceCode ->
                    Just "Waiting for source code... ⏳"

                WaitingLLM ->
                    Just "Waiting for LLM response... ⏳"

                _ ->
                    Nothing

        infoAlert message =
            div [ attribute "role" "status", css [ Styles.alertInfo, Tw.flex, Tw.items_center, Tw.gap_2 ] ]
                [ Icons.info 16, text message ]
    in
    case ( waitingMessage, state.flashMessage, state.crash ) of
        ( Just message, _, _ ) ->
            infoAlert message

        ( Nothing, Just error, _ ) ->
            div [ attribute "role" "alert", css [ Styles.alertDanger ] ]
                [ div [ css [ Tw.flex, Tw.items_start, Tw.gap_2 ] ]
                    [ span [ css [ Tw.inline_flex, Tw.mt_0_dot_5, Tw.text_color Tw.red_600 ] ] [ Icons.circleAlert 16 ]
                    , pre [ css [ Styles.mono, Tw.flex_1, Tw.min_w_0, Tw.m_0, Tw.text_xs, Tw.leading_5, Tw.whitespace_pre_wrap, Tw.break_words ] ]
                        [ text error ]
                    ]
                , div [ css [ Tw.flex, Tw.justify_end, Tw.mt_3 ] ]
                    [ button [ type_ "button", onClick FixCodeWithAI, css [ Styles.buttonSecondary, Styles.buttonSm ] ]
                        [ text "Fix with AI ✨" ]
                    ]
                ]

        ( Nothing, Nothing, Just crash ) ->
            crashView crash

        ( Nothing, Nothing, Nothing ) ->
            case ( state.lastStep, state.stopReason ) of
                ( Nothing, _ ) ->
                    infoAlert "No step to show yet. Press Visualize to run the program, or move the slider."

                -- the trace stopped early, e.g. at the step limit: say why only part of the program is shown
                ( Just _, Just reason ) ->
                    div [ attribute "role" "status", css [ Styles.alertWarning, Tw.flex, Tw.items_start, Tw.gap_2 ] ]
                        [ span [ css [ Tw.inline_flex, Tw.mt_0_dot_5, Tw.text_color Tw.amber_600 ] ] [ Icons.circleAlert 16 ]
                        , text reason
                        ]

                ( Just _, Nothing ) ->
                    text ""


{-| Why the program crashed, in plain words. The runtime's own words are in the output panel.
-}
crashView : Crash -> Html Msg
crashView crash =
    let
        detailView detail =
            p
                (case detail.line of
                    Just line ->
                        [ css [ Tw.cursor_default ], onMouseEnter (Highlight line), onMouseLeave (Unhighlight line) ]

                    Nothing ->
                        []
                )
                (case detail.name of
                    Just name ->
                        [ text (detail.text ++ " "), code [ css [ Styles.mono ] ] [ text name ], text "." ]

                    Nothing ->
                        [ text detail.text ]
                )
    in
    div [ attribute "role" "alert", css [ Styles.alertDanger, Tw.flex, Tw.items_start, Tw.gap_2 ] ]
        [ span [ css [ Tw.inline_flex, Tw.mt_0_dot_5, Tw.text_color Tw.red_600 ] ] [ Icons.circleAlert 16 ]
        , div [ css [ Tw.flex_1, Tw.min_w_0, Tw.break_words ] ]
            (p [ css [ Tw.font_semibold ] ] [ text crash.title ] :: List.map detailView crash.details)
        ]


globalsView : VarsContext -> List Variable -> Html Msg
globalsView ctx vars =
    if List.isEmpty vars then
        text ""

    else
        details [ attribute "open" "" ]
            [ summary [ css [ Styles.sectionTitle, Tw.mb_2 ] ] [ text "Global variables" ]
            , div [ css [ Styles.card, Tw.px_3, Tw.py_2 ] ] [ varList ctx "globals" vars ]
            ]


goroutinesView : VarsContext -> List Variable -> List GoroutinesData -> List ( String, Html Msg ) -> Html Msg
goroutinesView ctx globals goroutinesData moreCards =
    let
        note =
            if List.length goroutinesData >= 100 then
                p [ css [ Styles.muted, Tw.mb_3 ] ] [ text "Showing the first 100 goroutines only." ]

            else
                text ""

        goroutines =
            if List.length goroutinesData >= 100 then
                List.take 100 goroutinesData

            else
                goroutinesData
    in
    if List.isEmpty goroutines then
        text ""

    else
        details [ attribute "open" "" ]
            [ summary [ css [ Styles.sectionTitle, Tw.mb_3 ] ]
                [ text <| "Goroutines · " ++ String.fromInt (List.length goroutines) ]
            , note
            , Keyed.node "div"
                [ css
                    [ Tw.grid
                    , Css.property "grid-template-columns" "repeat(auto-fill, minmax(280px, 1fr))"
                    , Tw.items_start
                    , Tw.gap_x_4
                    , Tw.gap_y_6
                    , Tw.pt_3
                    ]
                ]
                (List.map
                    (\goroutineData ->
                        ( String.fromInt goroutineData.goroutine.id
                        , goroutineView ctx (Waiting.waiting globals goroutines goroutineData) goroutineData
                        )
                    )
                    goroutines
                    ++ moreCards
                )
            ]


{-| Cards with the arrays that slices share, and with what append did to such slices since the previous
step. Each has a key, for the grid they're in.
-}
sharedArrays : VarsContext -> Maybe Step -> List Variable -> List GoroutinesData -> List ( String, Html Msg )
sharedArrays ctx previousStep globals goroutines =
    let
        showField =
            isShownField ctx.config

        moves =
            case previousStep of
                Just step ->
                    Arrays.moves showField
                        ctx.sourceLines
                        { globals = step.packageVars, goroutines = step.goroutinesData }
                        { globals = globals, goroutines = goroutines }

                Nothing ->
                    []
    in
    -- the arrays come first, so they stay where they were when append moves a slice
    List.map (\array -> ( "array-" ++ String.fromInt array.base, sharedArrayView ctx array )) (Arrays.shared showField globals goroutines)
        ++ List.map (\move -> ( "moved-" ++ move.name, movedSliceView move )) moves


movedSliceView : Arrays.Move -> Html msg
movedSliceView move =
    div [ attribute "role" "status", css [ Styles.alertInfo ] ]
        (inlineCode move.name
            :: text " needed more room, so append copied it to a new array. Changing it doesn't change "
            :: namesView "the other slices" move.others
            ++ [ text " anymore." ]
        )


inlineCode : String -> Html msg
inlineCode name =
    code [ css [ Styles.mono ] ] [ text name ]


{-| Names in a sentence, e.g. "week, start and middle", or many if there are more than 3.
-}
namesView : String -> List String -> List (Html msg)
namesView many names =
    case names of
        [ a ] ->
            [ inlineCode a ]

        [ a, b ] ->
            [ inlineCode a, text " and ", inlineCode b ]

        [ a, b, c ] ->
            [ inlineCode a, text ", ", inlineCode b, text " and ", inlineCode c ]

        _ ->
            [ text many ]


{-| An array, with a bar under the part each slice covers.
-}
sharedArrayView : VarsContext -> Arrays.Shared -> Html msg
sharedArrayView ctx array =
    let
        columns_ =
            List.length array.cells

        -- everything is in one grid, so the bars line up with the cells: the row, and the columns from
        -- start up to end, both counted from 0
        place row start end =
            Css.batch
                [ Css.property "grid-row" (String.fromInt (row + 1))
                , Css.property "grid-column" (String.fromInt (start + 1) ++ " / " ++ String.fromInt (end + 1))
                ]

        indexView i cell =
            div [ css [ place 0 i (i + 1), Tw.text_center, Tw.text_color Tw.slate_400, Css.fontSize (Css.px 10) ] ]
                [ case cell of
                    Arrays.Rest _ ->
                        text ""

                    _ ->
                        text (String.fromInt i)
                ]

        cellView i cell =
            let
                box style attributes =
                    div
                        (css
                            [ place 1 i (i + 1)
                            , Tw.border
                            , Tw.border_color Tw.slate_400
                            , Tw.px_1
                            , Tw.text_center
                            , Tw.truncate
                            , Css.maxWidth (Css.rem 9)
                            , Css.minHeight (Css.rem 1.625)
                            , Css.lineHeight (Css.rem 1.5)
                            , Tw.mb_0_dot_5
                            , if i > 0 then
                                Css.marginLeft (Css.px -1)

                              else
                                Css.batch []
                            , style
                            ]
                            :: attributes
                        )
            in
            case cell of
                Arrays.Item item ->
                    box (Tw.bg_color Tw.white) [] [ valueInShort ctx item ]

                Arrays.NotRecorded ->
                    box (Tw.bg_color Tw.white) [ title "This item isn't recorded" ] [ text "?" ]

                Arrays.Unused ->
                    box (Tw.bg_color Tw.slate_100) [ title "Room for one more item" ] []

                Arrays.Rest count ->
                    box (Tw.bg_color Tw.white) [ title (String.fromInt count ++ " more") ] [ text "…" ]

        viewRow i v =
            let
                explanation =
                    if v.isArray then
                        "An array of " ++ String.fromInt v.len ++ " items"

                    else
                        "len: "
                            ++ String.fromInt v.len
                            ++ ", cap: "
                            ++ String.fromInt v.cap
                            ++ (if v.cap > v.len then
                                    ", so append has room for " ++ String.fromInt (v.cap - v.len) ++ " more"

                                else
                                    ", so the next append moves it to a new array"
                               )

                bar start end style =
                    if end > start then
                        div
                            [ title explanation
                            , css
                                [ place (i + 2) start end
                                , Tw.rounded
                                , Tw.border
                                , Css.height (Css.rem 1.375)
                                , Css.margin4 (Css.px 4) (Css.px 1) Css.zero (Css.px 1)
                                , style
                                ]
                            ]
                            []

                    else
                        text ""

                -- the name can be longer than the bar. When it doesn't fit between the bar's start and the
                -- array's end, it goes to the left from the bar's end. A character is about 7px wide, a
                -- column at least 32px.
                side =
                    if v.start > 0 && String.length v.name * 7 + 16 > (columns_ - v.start) * 32 then
                        Css.right Css.zero

                    else
                        Css.left Css.zero
            in
            [ bar v.start v.end (Css.batch [ Tw.bg_color Tw.cyan_100, Tw.border_color Tw.cyan_600 ])
            , bar v.end v.roomEnd (Css.batch [ Tw.border_dashed, Tw.border_color Tw.slate_400 ])
            , div
                [ css [ place (i + 2) v.start (Basics.max (v.start + 1) v.roomEnd), Tw.relative, Tw.pointer_events_none, Css.marginTop (Css.px 4) ] ]
                [ span
                    [ css
                        [ -- it doesn't make the columns wider
                          Tw.absolute
                        , side
                        , Tw.px_2
                        , Tw.whitespace_nowrap
                        , Tw.text_color Tw.cyan_900
                        , Css.lineHeight (Css.rem 1.375)
                        ]
                    ]
                    [ text v.name ]
                ]
            ]

        hasRoom =
            List.any (\v -> v.roomEnd > v.end) array.views

        isStruct cell =
            case cell of
                Arrays.Item (VariableI item) ->
                    item.kind == structKind

                _ ->
                    False
    in
    div
        [ css
            [ Styles.card
            , Tw.p_3
            , Tw.min_w_0
            , if columns_ > 6 || List.any isStruct array.cells then
                -- it needs the pane's whole width
                Css.property "grid-column" "1 / -1"

              else
                Css.batch []
            ]
        ]
        [ h3 [ css [ Tw.text_sm, Tw.font_semibold, Tw.text_color Tw.slate_900, Tw.mb_2 ] ]
            (namesView (String.fromInt (List.length array.names) ++ " variables") array.names ++ [ text " share one array" ])
        , div [ class "thin-scroll", css [ Styles.mono, Css.fontSize (Css.px 12), Tw.overflow_x_auto ] ]
            [ div
                [ css [ Tw.grid, Css.property "grid-template-columns" ("repeat(" ++ String.fromInt columns_ ++ ", minmax(2rem, auto))") ] ]
                (List.indexedMap indexView array.cells
                    ++ List.indexedMap cellView array.cells
                    ++ List.concat (List.indexedMap viewRow array.views)
                )
            ]
        , if array.hidden > 0 then
            p [ css [ Styles.muted, Tw.text_xs, Tw.mt_2 ] ] [ text ("And " ++ String.fromInt array.hidden ++ " more, not drawn.") ]

          else
            text ""
        , if hasRoom then
            p [ css [ Styles.muted, Tw.text_xs, Tw.mt_2 ] ] [ text "Dashed: room append can use before it has to move the slice to a new array." ]

          else
            text ""
        ]


goroutineView : VarsContext -> Maybe Waiting -> GoroutinesData -> Html Msg
goroutineView ctx waiting goroutineData =
    div
        [ css
            [ Styles.card
            , Tw.relative
            , Tw.flex
            , Tw.flex_col
            , Tw.gap_3
            , Tw.p_3
            , Tw.min_w_0
            ]
        ]
        [ img
            [ src "static/megaphone-gopher.svg"
            , alt ""
            , css [ Tw.absolute, Tw.w_10, Tw.h_10, Css.top (Css.rem -1), Css.left (Css.rem -0.75) ]
            ]
            []
        , goroutineInfoView waiting goroutineData
        , stackView ctx goroutineData.goroutine.id (goroutineData.stacktrace |> filterUserFrames)
        ]


goroutineInfoView : Maybe Waiting -> GoroutinesData -> Html Msg
goroutineInfoView waiting goroutineData =
    let
        gInfo =
            if goroutineData.goroutine.id == 1 then
                "Main Goroutine #1"

            else
                "Goroutine #" ++ String.fromInt goroutineData.goroutine.id

        statusBadge =
            if String.isEmpty goroutineData.status then
                text ""

            else
                -- the same words a panic's stack trace uses, e.g. "running", "chan receive" or "sleep"
                span
                    [ title
                        (case waiting of
                            Just w ->
                                goroutineData.status ++ ": " ++ w.explanation

                            Nothing ->
                                "What the goroutine is doing: " ++ goroutineData.status
                        )
                    , css
                        [ Tw.inline_flex
                        , Tw.items_center
                        , Tw.rounded_full
                        , Tw.px_2
                        , Tw.py_0_dot_5
                        , Tw.text_xs
                        , Tw.font_medium
                        , Tw.whitespace_nowrap
                        , case waiting of
                            -- waiting goroutines stand out, in the color of the lines they wait on
                            Just _ ->
                                Css.batch [ Tw.bg_color Tw.orange_100, Tw.text_color Tw.orange_800 ]

                            Nothing ->
                                Css.batch [ Tw.bg_color Tw.slate_100, Tw.text_color Tw.slate_600 ]
                        ]
                    ]
                    [ text goroutineData.status ]

        waitingLine =
            case waiting of
                Just w ->
                    let
                        channel =
                            case w.channel of
                                Just name ->
                                    [ text " ", code [ css [ Styles.mono ] ] [ text name ] ]

                                Nothing ->
                                    []

                        sentence =
                            case w.line of
                                Just line ->
                                    "⏸ Waiting on line " ++ String.fromInt line ++ " " ++ w.what

                                Nothing ->
                                    "⏸ Waiting " ++ w.what

                        hover =
                            case w.line of
                                Just line ->
                                    [ onMouseEnter (Highlight line), onMouseLeave (Unhighlight line) ]

                                Nothing ->
                                    []
                    in
                    p
                        ([ title w.explanation
                         , css [ Tw.text_xs, Tw.text_color Tw.orange_800, Tw.cursor_default ]
                         ]
                            ++ hover
                        )
                        (text sentence :: channel)

                Nothing ->
                    text ""

        startedAt =
            case goroutineData.goroutine.goStatementLoc of
                Just loc ->
                    if String.endsWith "main.go" loc.file then
                        p
                            [ css [ Styles.muted, Tw.text_xs, Tw.cursor_default ]
                            , onMouseEnter (Highlight loc.line)
                            , onMouseLeave (Unhighlight loc.line)
                            ]
                            [ text <| "Started by the go statement on line " ++ String.fromInt loc.line ]

                    else
                        text ""

                Nothing ->
                    text ""
    in
    div [ css [ Tw.pl_8 ] ]
        [ div [ css [ Tw.flex, Tw.items_center, Tw.justify_between, Tw.gap_2, Css.minHeight (Css.rem 1.5) ] ]
            [ h3 [ css [ Tw.text_sm, Tw.font_semibold, Tw.text_color Tw.slate_900 ] ] [ text gInfo ]
            , statusBadge
            ]
        , waitingLine
        , startedAt
        ]


stackView : VarsContext -> Int -> List StackFrame -> Html Msg
stackView ctx goroutineId stack =
    if List.isEmpty stack then
        text ""

    else
        details [ attribute "open" "" ]
            [ summary [ css [ Styles.sectionTitle, Tw.mb_2 ] ] [ text "Stack frames" ]
            , ol [ css [ Tw.list_none, Tw.p_0 ] ]
                (List.indexedMap
                    (\index frame ->
                        li []
                            [ if index > 0 then
                                -- the frame above is called by this one
                                div [ title "called from", css [ Tw.flex, Tw.justify_center, Tw.text_color Tw.slate_400 ] ]
                                    [ Icons.chevronUp 14 ]

                              else
                                text ""
                            , frameView { ctx | scope = Pointers.frameScope goroutineId index } frame
                            ]
                    )
                    stack
                )
            ]


frameView : VarsContext -> StackFrame -> Html Msg
frameView ctx frame =
    let
        fileName =
            String.split "/" frame.file
                |> List.reverse
                |> List.head
                |> Maybe.withDefault frame.file

        -- a closure's variables from outside aren't loaded yet on its first line, so they look nil
        atFunctionStart =
            List.drop (frame.line - 1) ctx.sourceLines
                |> List.head
                |> Maybe.map (String.contains "func")
                |> Maybe.withDefault True

        varsCtx =
            { ctx | atFunctionStart = atFunctionStart }
    in
    div
        [ css
            [ Tw.rounded_md
            , Tw.border
            , Tw.border_color Tw.slate_200
            , Tw.bg_color Tw.slate_50
            , Tw.p_2_dot_5
            , Tw.transition_colors
            , Css.hover [ Tw.border_color Tw.cyan_400, Tw.bg_color Tw.white ]
            ]
        , onMouseEnter (Highlight frame.line)
        , onMouseLeave (Unhighlight frame.line)
        ]
        [ div [ css [ Tw.flex, Tw.items_center, Tw.justify_between, Tw.gap_2 ] ]
            [ span [ css [ Styles.mono, Tw.text_xs, Tw.font_semibold, Tw.text_color Tw.slate_900, Tw.truncate ] ]
                [ text <| removeMainPrefix frame.function.name ]
            , span [ css [ Styles.chip, Tw.shrink_0, Tw.bg_color Tw.white, Tw.border, Tw.border_color Tw.slate_200 ] ]
                [ text <| fileName ++ ":" ++ String.fromInt frame.line ]
            ]
        , varsView varsCtx "arguments" frame.arguments
        , varsView varsCtx "locals" frame.locals
        ]


varsView : VarsContext -> String -> Maybe (List Variable) -> Html Msg
varsView ctx title maybeVars =
    case maybeVars of
        Nothing ->
            text ""

        Just vars ->
            if List.isEmpty vars then
                text ""

            else
                details [ attribute "open" "", css [ Tw.mt_2 ] ]
                    [ summary [ css [ Tw.text_xs, Tw.font_medium, Tw.text_color Tw.slate_500, Tw.mb_0_dot_5 ] ] [ text title ]
                    , varList ctx (ctx.scope ++ "-" ++ title) vars
                    ]


{-| The rows of vars. keyPrefix makes their row keys unique in the page.
-}
varList : VarsContext -> String -> List Variable -> Html Msg
varList ctx keyPrefix vars =
    ul
        [ css
            [ Styles.mono
            , Tw.list_none
            , Tw.p_0
            , Css.fontSize (Css.px 12)
            , Css.lineHeight (Css.rem 1.25)
            , Tw.text_color Tw.slate_800
            ]
        ]
        (List.indexedMap
            (\i ((VariableI var) as v) ->
                varView ctx (keyPrefix ++ "-" ++ String.fromInt i) (Just (removeMainPrefix var.name)) v
            )
            vars
        )


{-| A variable's row, and its children's rows. rowKey is unique in the page; path is the variable's
name with the fields and indexes leading to it, e.g. "alice.Score", or Nothing if a pointer leads to it.
-}
varView : VarsContext -> String -> Maybe String -> Variable -> Html Msg
varView ctx rowKey path v =
    case v of
        VariableI var ->
            let
                config =
                    ctx.config

                pointee =
                    Pointers.pointee ctx.targets v

                value =
                    case ( pointee, var.type_ ) of
                        ( Just Nil, _ ) ->
                            "nil"

                        ( Just (Named target), _ ) ->
                            "→ "
                                ++ target.path
                                ++ (if target.scope == ctx.scope || target.scope == Pointers.globalScope then
                                        ""

                                    else
                                        " in " ++ target.function
                                   )
                                ++ (if config.showMemoryAddresses then
                                        String.toInt var.value |> Maybe.map (\addr -> " (" ++ Helpers.Hex.intToHex addr ++ ")") |> Maybe.withDefault ""

                                    else
                                        ""
                                   )

                        ( _, "string" ) ->
                            quotedString var.value

                        _ ->
                            var.value

                isSliceOrArray =
                    String.startsWith "[]" var.type_ || isArrayType var.type_

                isMap =
                    String.startsWith "map[" var.type_

                -- each child with its path; what a pointer points to has none, it isn't named after the pointer
                childPath f =
                    if Pointers.isPointer v then
                        Nothing

                    else
                        Maybe.map f path

                channel =
                    Channel.fromVariable v

                children =
                    if Channel.isChannel v then
                        -- the runtime's own fields, channelView shows what they mean
                        []

                    else if pointee == Just Nil then
                        -- Delve shows the zero value nil points to, but there's nothing there
                        []

                    else if isMap then
                        pairMapChildren var.children |> List.map (Tuple.pair Nothing)

                    else if isSliceOrArray then
                        var.children
                            |> List.indexedMap
                                (\i child ->
                                    case child of
                                        VariableI vI ->
                                            ( childPath (\p -> Pointers.elementPath p i)
                                            , VariableI { vI | name = "[" ++ String.fromInt i ++ "]" ++ vI.name }
                                            )
                                )

                    else
                        var.children
                            |> List.filter
                                (\child ->
                                    case child of
                                        VariableI vI ->
                                            -- only show exported fields, if asked to; what a pointer
                                            -- points to has no name, it isn't a field
                                            Pointers.isPointer v || isShownField config vI.name
                                )
                            |> List.map (\((VariableI vI) as child) -> ( childPath (\p -> Pointers.fieldPath p vI.name), child ))

                isLeaf =
                    List.isEmpty children

                lengthInfo =
                    if isSliceOrArray then
                        "len: " ++ String.fromInt var.len ++ ", cap: " ++ String.fromInt var.cap

                    else if isMap then
                        "len: " ++ String.fromInt var.len

                    else
                        ""

                rowId =
                    Maybe.map (Pointers.rowId ctx.scope) path

                pointerId =
                    "ptr-" ++ rowKey

                rowAttributes =
                    case pointee of
                        Just (Named target) ->
                            [ id pointerId
                            , onMouseEnter (PointAt pointerId (Pointers.rowIds target))
                            , onMouseLeave StopPointing
                            , title "Hover to see where it points"
                            ]

                        _ ->
                            []

                pointedAt =
                    rowId /= Nothing && rowId == ctx.pointingAt
            in
            li []
                [ details
                    (if isLeaf then
                        [ class "leaf" ]

                     else
                        []
                    )
                    [ summary
                        (rowAttributes
                            ++ [ css
                                    [ Tw.py_px
                                    , Css.property "overflow-wrap" "anywhere"
                                    , Css.paddingLeft (Css.em 1)
                                    , Css.textIndent (Css.em -1)
                                    , Tw.rounded
                                    , if pointedAt then
                                        Css.batch [ Tw.bg_color Tw.cyan_50, Css.property "outline" "1.5px solid #0891b2" ]

                                      else
                                        Css.batch []
                                    ]
                               ]
                        )
                        [ span (rowId |> Maybe.map (\i -> [ id i ]) |> Maybe.withDefault []) [ text (removeMainPrefix var.name) ]
                        , span [ css [ Tw.text_color Tw.slate_400 ] ] [ text " = " ]
                        , span [ css [ Tw.text_color Tw.slate_400 ] ]
                            [ text <| "{" ++ var.type_
                            , if config.showMemoryAddresses then
                                text <| " | " ++ (var.addr |> Helpers.Hex.intToHex)

                              else
                                text ""
                            , text "} "
                            ]
                        , case pointee of
                            Just (Named _) ->
                                span [ css [ Tw.text_color Tw.cyan_700, Tw.font_medium, Tw.cursor_default ] ] [ text value ]

                            Just Nil ->
                                span [ css [ Tw.text_color Tw.slate_500 ] ] [ text value ]

                            _ ->
                                span [ css [ valueColor var.type_ ] ] [ text value ]
                        , if String.isEmpty lengthInfo then
                            text ""

                          else
                            span [ css [ Tw.text_color Tw.slate_400, Css.fontSize (Css.px 11), Tw.ml_2 ] ] [ text lengthInfo ]
                        ]
                    , if isLeaf then
                        text ""

                      else
                        ul [ css [ Tw.list_none, Tw.p_0, Tw.ml_1, Tw.pl_3, Tw.border_l, Tw.border_color Tw.slate_200 ] ]
                            (List.indexedMap (\i ( childPath_, child ) -> varView ctx (rowKey ++ "-" ++ String.fromInt i) childPath_ child) children)
                    ]
                , case channel of
                    Just c ->
                        if c == Channel.NilChannel && ctx.atFunctionStart then
                            text ""

                        else
                            channelView ctx v c

                    Nothing ->
                        text ""
                ]


{-| What's in a channel, how full it is, and the goroutines that wait on it.
-}
channelView : VarsContext -> Variable -> Channel.Channel -> Html Msg
channelView ctx variable channel =
    let
        status =
            Channel.status channel

        box attributes content =
            span
                (css
                    [ Tw.inline_block
                    , Tw.px_1_dot_5
                    , Tw.border
                    , Tw.border_color Tw.slate_400
                    , Tw.bg_color Tw.white
                    , Tw.whitespace_nowrap
                    , Css.minWidth (Css.rem 1.75)
                    , Css.minHeight (Css.rem 1.375)
                    , Css.marginLeft (Css.px -1) -- boxes next to each other share a border
                    , Css.marginTop (Css.px -1)
                    ]
                    :: attributes
                )
                content

        slotView index slot =
            case slot of
                Channel.Value (Just value) ->
                    box
                        (if index == 0 then
                            [ title "The next value to be received" ]

                         else
                            []
                        )
                        [ valueInShort ctx value ]

                Channel.Value Nothing ->
                    box [ title "This value isn't recorded" ] [ text "?" ]

                Channel.Empty ->
                    box [] []

                Channel.More ->
                    box [ title "The rest of the buffer" ] [ text "…" ]

        waiterView waiter =
            p
                (css [ Tw.text_color Tw.orange_800, Tw.cursor_default ]
                    :: (case waiter.line of
                            Just line ->
                                [ onMouseEnter (Highlight line), onMouseLeave (Unhighlight line) ]

                            Nothing ->
                                []
                       )
                )
                (text
                    ("⏸ "
                        ++ waiter.names
                        ++ (if waiter.count == 1 then
                                " waits"

                            else
                                " wait"
                           )
                        ++ (if waiter.sends then
                                " to send"

                            else
                                " to receive"
                           )
                    )
                    :: (case waiter.value of
                            Just (Ok value) ->
                                [ text " ", valueInShort ctx value ]

                            Just (Err literal) ->
                                [ text (" " ++ literal) ]

                            Nothing ->
                                []
                       )
                )
    in
    div [ css [ Tw.pl_4, Tw.pb_1 ] ]
        (div [ css [ Tw.flex, Tw.flex_wrap, Tw.items_center, Tw.gap_x_2 ] ]
            [ case Channel.slots channel of
                [] ->
                    text ""

                slots ->
                    div [ css [ Tw.flex, Tw.flex_wrap, Tw.min_w_0, Css.paddingLeft (Css.px 1), Css.paddingTop (Css.px 1) ] ]
                        (List.indexedMap slotView slots)
            , span [ title status.explanation, css [ Tw.text_color Tw.slate_500, Tw.cursor_default ] ] [ text status.short ]
            ]
            :: List.map waiterView (Channel.waiters ctx.sourceLines ctx.goroutines variable)
        )


{-| A value in a few characters, e.g. "fold", 42, → alice, or Job{ID: 1, …}.
-}
valueInShort : VarsContext -> Variable -> Html msg
valueInShort ctx ((VariableI var) as v) =
    let
        typeName =
            String.replace "main." "" var.type_

        colored =
            span [ css [ valueColor var.type_ ] ]
    in
    case Pointers.pointee ctx.targets v of
        Just Nil ->
            text "nil"

        Just (Named target) ->
            span [ css [ Tw.text_color Tw.cyan_700 ] ] [ text ("→ " ++ target.path) ]

        Just Unnamed ->
            text typeName

        Nothing ->
            if var.kind == stringKind && not var.onlyAddr then
                let
                    oneLine =
                        String.replace "\n" "\\n" var.value
                in
                span [ title var.value, css [ Css.color Styles.stringColor ] ]
                    [ text
                        (quotedString
                            (if String.length oneLine > 24 then
                                String.left 23 oneLine ++ "…"

                             else
                                oneLine
                            )
                        )
                    ]

            else if var.kind == interfaceKind then
                case var.children of
                    [ (VariableI inner) as value ] ->
                        if inner.type_ == "void" then
                            text "nil"

                        else
                            valueInShort ctx value

                    _ ->
                        text typeName

            else if var.kind == structKind && not (List.isEmpty var.children) then
                let
                    shown =
                        List.filter (\(VariableI field) -> isShownField ctx.config field.name) var.children

                    fieldView (VariableI field) =
                        [ text (field.name ++ ": "), valueInShort ctx (VariableI field) ]

                    more =
                        if List.length var.children > List.length (List.take 2 shown) then
                            [ [ text "…" ] ]

                        else
                            []
                in
                span []
                    (text (typeName ++ "{")
                        :: List.concat (List.intersperse [ text ", " ] (List.map fieldView (List.take 2 shown) ++ more))
                        ++ [ text "}" ]
                    )

            else if String.isEmpty var.value then
                -- only its type is recorded, e.g. of a struct in a channel
                text typeName

            else
                colored [ text var.value ]


{-| Kinds of variables, from Go's reflect.Kind
-}
interfaceKind : Int
interfaceKind =
    20


stringKind : Int
stringKind =
    24


structKind : Int
structKind =
    25


{-| Whether to show a struct's field: only exported ones, if asked to.
-}
isShownField : Config -> String -> Bool
isShownField config name =
    not config.showOnlyExportedFields
        || (String.uncons name
                |> Maybe.map (\( firstChar, _ ) -> Char.isUpper firstChar)
                |> Maybe.withDefault False
           )


valueColor : String -> Css.Style
valueColor type_ =
    let
        isNumber =
            List.any (\prefix -> String.startsWith prefix type_) [ "int", "uint", "float", "complex" ]
                || List.member type_ [ "byte", "rune" ]
    in
    if type_ == "string" then
        Css.color Styles.stringColor

    else if isNumber then
        Css.color Styles.numberColor

    else if type_ == "bool" then
        Css.color Styles.boolColor

    else
        Css.batch []


isArrayType : String -> Bool
isArrayType type_ =
    case String.uncons type_ of
        Just ( '[', rest ) ->
            case String.uncons rest of
                Just ( firstChar, _ ) ->
                    Char.isDigit firstChar

                Nothing ->
                    False

        _ ->
            False


quotedString : String -> String
quotedString s =
    "\"" ++ s ++ "\""


pairMapChildren : List Variable -> List Variable
pairMapChildren children =
    case children of
        (VariableI key) :: (VariableI val) :: rest ->
            let
                keyStr =
                    case key.type_ of
                        "string" ->
                            quotedString key.value

                        _ ->
                            key.value
            in
            VariableI { val | name = keyStr } :: pairMapChildren rest

        _ ->
            []


removeMainPrefix : String -> String
removeMainPrefix str =
    let
        prefix =
            "main."

        prefixLength =
            String.length prefix
    in
    if String.startsWith prefix str then
        String.dropLeft prefixLength str

    else
        str



-- OUTPUT PANEL


outputPanel : VisualizeState -> Html Msg
outputPanel state =
    let
        isEmpty =
            String.isEmpty (String.trim state.stdout) && String.isEmpty (String.trim state.stderr)
    in
    details
        [ attribute "open" ""
        , attribute "aria-label" "Program output"
        , css [ Tw.flex_none, Tw.bg_color Tw.white, Tw.border_t ]
        ]
        [ summary [ css [ Tw.px_4, Tw.py_2, Tw.text_color Tw.slate_500, Tw.select_none ] ]
            [ span [ css [ Tw.inline_flex, Tw.items_center, Tw.gap_3, Tw.align_middle ] ]
                [ span [ css [ Tw.inline_flex, Tw.items_center, Tw.gap_1_dot_5, Tw.text_sm, Tw.font_semibold, Tw.text_color Tw.slate_900 ] ]
                    [ Icons.terminal 14, text "Output" ]
                , if String.isEmpty state.duration then
                    text ""

                  else
                    span [ title "Execution time", css [ Styles.chip ] ] [ Icons.clock 12, text state.duration ]
                , span [ css [ Styles.muted, Tw.hidden, Bp.sm [ Tw.inline ] ] ] [ text "Output doesn't follow the slider yet." ]
                ]
            ]
        , div
            [ class "thin-scroll"
            , css
                [ Styles.mono
                , Tw.text_xs
                , Tw.leading_5
                , Css.property "max-height" "clamp(4.5rem, 20vh, 13rem)"
                , Tw.overflow_auto
                , Tw.overscroll_contain
                , Tw.px_4
                , Tw.pb_3
                ]
            ]
            (if isEmpty then
                [ p [ css [ Tw.text_color Tw.slate_400 ] ] [ text "No output" ] ]

             else
                [ if String.isEmpty state.stdout then
                    text ""

                  else
                    pre [ css [ Tw.m_0, Tw.whitespace_pre_wrap, Tw.break_words, Tw.text_color Tw.slate_800, Css.property "font" "inherit" ] ]
                        [ text state.stdout ]
                , if String.isEmpty state.stderr then
                    text ""

                  else
                    div [ css [ Tw.mt_2 ] ]
                        [ div [ css [ Tw.text_color Tw.red_600, Tw.font_semibold, Tw.uppercase, Tw.tracking_wide, Css.fontSize (Css.px 10) ] ] [ text "stderr" ]
                        , pre [ css [ Tw.m_0, Tw.whitespace_pre_wrap, Tw.break_words, Tw.text_color Tw.red_600, Css.property "font" "inherit" ] ]
                            [ text state.stderr ]
                        ]
                ]
            )
        ]

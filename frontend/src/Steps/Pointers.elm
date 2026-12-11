module Steps.Pointers exposing
    ( Pointee(..)
    , Target
    , Targets
    , elementPath
    , fieldPath
    , frameScope
    , globalScope
    , isPointer
    , pointee
    , rowId
    , rowIds
    , targets
    )

{-| Finds what pointers point to, so a pointer can show "→ alice" instead of an address.
-}

import Dict exposing (Dict)
import Steps.Decoder exposing (GoroutinesData, StackFrame, Variable(..))


{-| A variable a pointer can point to: its path, e.g. "alice" or "alice.Score", and the frame it's in.
-}
type alias Target =
    { path : String
    , scope : String -- frameScope or globalScope
    , function : String -- the frame's function, e.g. "main"; empty for global variables
    }


{-| The variables of a step by their address.
-}
type alias Targets =
    Dict Int Target


{-| Where a pointer points.
-}
type Pointee
    = Nil
    | Named Target
    | Unnamed -- memory no variable is named after, e.g. a struct made with &Player{}


{-| The scope of the index-th user frame of a goroutine.
-}
frameScope : Int -> Int -> String
frameScope goroutineId index =
    "g" ++ String.fromInt goroutineId ++ "-f" ++ String.fromInt index


globalScope : String
globalScope =
    "globals"


{-| The id of the row of the variable at path in scope.
-}
rowId : String -> String -> String
rowId scope path =
    "var-" ++ scope ++ "-" ++ path


{-| The ids of the target's row and of the rows it's in, innermost first, e.g. the rows of
alice.Score and alice. A pointer's arrow ends at the first one that's shown.
-}
rowIds : Target -> List String
rowIds target =
    let
        parents path =
            case parent path of
                Just p ->
                    path :: parents p

                Nothing ->
                    [ path ]
    in
    parents target.path |> List.map (rowId target.scope)


{-| The path without its last field or index: "alice" for "alice.Score" or "scores[1]".
-}
parent : String -> Maybe String
parent path =
    let
        lastIndex char =
            String.indexes char path |> List.reverse |> List.head |> Maybe.withDefault -1

        cut =
            max (lastIndex ".") (lastIndex "[")
    in
    if cut > 0 then
        Just (String.left cut path)

    else
        Nothing


{-| Every variable of the step, with the fields of structs and the elements of slices and
arrays, by address. Only user frames are searched: frameScope's index counts those.
When two variables have the same address, like a struct and its first field, the outer one is kept.
Variables behind pointers aren't named: what p points to isn't called p.
-}
targets : List Variable -> List GoroutinesData -> Targets
targets globals goroutines =
    let
        inFrames goroutine dict =
            goroutine.stacktrace
                |> List.filter (\frame -> String.endsWith "main.go" frame.file)
                |> List.indexedMap Tuple.pair
                |> List.foldl
                    (\( index, frame ) acc ->
                        List.foldl (add (frameScope goroutine.goroutine.id index) (removeMainPrefix frame.function.name) 4 "")
                            acc
                            (frameVariables frame)
                    )
                    dict
    in
    List.foldl inFrames Dict.empty goroutines
        |> (\dict -> List.foldl (add globalScope "" 4 "") dict globals)


add : String -> String -> Int -> String -> Variable -> Targets -> Targets
add scope function depth prefix (VariableI v) dict =
    let
        path =
            if String.isEmpty prefix then
                removeMainPrefix v.name

            else
                prefix

        withThis =
            if v.addr == 0 || String.isEmpty path || Dict.member v.addr dict then
                dict

            else
                Dict.insert v.addr { path = path, scope = scope, function = function } dict
    in
    if depth <= 0 then
        withThis

    else if v.kind == structKind then
        List.foldl (\(VariableI child) acc -> add scope function (depth - 1) (fieldPath path child.name) (VariableI child) acc) withThis v.children

    else if v.kind == sliceKind || v.kind == arrayKind then
        v.children
            |> List.indexedMap Tuple.pair
            |> List.foldl (\( i, child ) acc -> add scope function (depth - 1) (elementPath path i) child acc) withThis

    else
        withThis


{-| The path of a struct's field.
-}
fieldPath : String -> String -> String
fieldPath path field =
    path ++ "." ++ field


{-| The path of a slice's or array's element.
-}
elementPath : String -> Int -> String
elementPath path index =
    path ++ "[" ++ String.fromInt index ++ "]"


isPointer : Variable -> Bool
isPointer (VariableI v) =
    v.kind == ptrKind


{-| Where the pointer v points, if it's a pointer.
-}
pointee : Targets -> Variable -> Maybe Pointee
pointee dict (VariableI v) =
    if v.kind /= ptrKind then
        Nothing

    else
        case String.toInt v.value of
            Just 0 ->
                Just Nil

            Just addr ->
                case Dict.get addr dict of
                    Just target ->
                        Just (Named target)

                    Nothing ->
                        Just Unnamed

            Nothing ->
                Nothing


frameVariables : StackFrame -> List Variable
frameVariables frame =
    Maybe.withDefault [] frame.arguments ++ Maybe.withDefault [] frame.locals


removeMainPrefix : String -> String
removeMainPrefix name =
    if String.startsWith "main." name then
        String.dropLeft 5 name

    else
        name


{-| Kinds of variables, from Go's reflect.Kind
-}
arrayKind : Int
arrayKind =
    17


ptrKind : Int
ptrKind =
    22


sliceKind : Int
sliceKind =
    23


structKind : Int
structKind =
    25

module Steps.Arrays exposing (Cell(..), Move, Shared, Slice, View, moves, shared)

{-| Finds slices that use the same array, by where they are in memory, so the page can draw the array
once with the part of it each slice covers.
-}

import Dict exposing (Dict)
import Steps.Decoder exposing (GoroutinesData, StackFrame, Variable(..))


{-| A slice variable, or an array variable, which other slices can be a part of.
-}
type alias Slice =
    { path : String -- e.g. "week", "stack.Items" or "rows[0]"
    , function : String -- the function it's in; empty for global variables
    , goroutine : Int -- 0 for global variables
    , frame : Int -- the user frame it's in, counted from the outermost
    , line : Int -- the line that frame is on
    , addr : Int -- where the variable itself is
    , base : Int -- where its first item is
    , len : Int
    , cap : Int
    , itemType : String
    , items : List Variable -- the recorded ones
    , isArray : Bool
    }


{-| An array that two or more variables use.
-}
type alias Shared =
    { base : Int
    , names : List String
    , cells : List Cell
    , views : List View
    , hidden : Int -- how many views aren't in the list
    }


type Cell
    = Item Variable
    | NotRecorded -- a slice has an item there, but the trace doesn't have it
    | Unused -- no slice has an item there yet, there's only room for one
    | Rest Int -- the last cell of a long array, for this many items


{-| The cells a slice covers: its items are from start to end, its room to grow goes on to roomEnd.
-}
type alias View =
    { name : String
    , start : Int
    , end : Int
    , roomEnd : Int
    , len : Int
    , cap : Int
    , isArray : Bool
    }


{-| At most this many cells are drawn, and one more for the rest.
-}
maxCells : Int
maxCells =
    12


maxViews : Int
maxViews =
    8


{-| The arrays that are used by two or more variables. showField is whether to look into a struct's
field with this name.
-}
shared : (String -> Bool) -> List Variable -> List GoroutinesData -> List Shared
shared showField globals goroutines =
    let
        all =
            slices showField globals goroutines

        sizes =
            itemSizes all
    in
    groups sizes all |> List.map (toShared sizes)


toShared : Dict String Int -> List Slice -> Shared
toShared sizes group =
    let
        base =
            List.map .base group |> List.minimum |> Maybe.withDefault 0

        size =
            List.head group |> Maybe.andThen (\s -> Dict.get s.itemType sizes) |> Maybe.withDefault 1

        -- not //, which only works for 32 bit numbers
        index addr =
            floor (toFloat (addr - base) / toFloat size)

        count =
            group |> List.map (\s -> index s.base + s.cap) |> List.maximum |> Maybe.withDefault 0

        recorded =
            group
                |> List.concatMap .items
                |> List.map (\((VariableI v) as item) -> ( index v.addr, item ))
                |> Dict.fromList

        cell i =
            case Dict.get i recorded of
                Just item ->
                    Item item

                Nothing ->
                    if List.any (\s -> index s.base <= i && i < index s.base + s.len) group then
                        NotRecorded

                    else
                        Unused

        -- everything after the last cell is drawn in one more
        clipEnd i =
            if i > maxCells then
                maxCells + 1

            else
                i

        view name s =
            { name = name
            , start = Basics.min maxCells (index s.base)
            , end = clipEnd (index s.base + s.len)
            , roomEnd = clipEnd (index s.base + s.cap)
            , len = s.len
            , cap = s.cap
            , isArray = s.isArray
            }

        names =
            List.map (nameIn group) group

        views =
            List.map2 view names group

        hidden =
            Basics.max 0 (List.length views - maxViews)
    in
    { base = base
    , names = names
    , cells =
        List.map cell (List.range 0 (Basics.min count maxCells - 1))
            ++ (if count > maxCells then
                    [ Rest (count - maxCells) ]

                else
                    []
               )
    , views =
        -- in a deep recursion, the first one and the innermost ones say the most
        if hidden > 0 then
            List.take 1 views ++ List.drop (1 + hidden) views

        else
            views
    , hidden = hidden
    }


{-| What to call a slice next to the others in the group: "nums" if they are all in the same function,
or else "nums in main". The goroutine is only named if there's more than one.
-}
nameIn : List Slice -> Slice -> String
nameIn group s =
    let
        inFrames =
            List.filter (\other -> other.goroutine /= 0) group

        same f =
            List.all (\other -> f other == f s) inFrames
    in
    if s.goroutine == 0 || same (\other -> ( other.goroutine, other.frame )) then
        s.path

    else if s.goroutine == 1 || same .goroutine then
        s.path ++ " in " ++ s.function

    else
        s.path ++ " in " ++ s.function ++ " (#" ++ String.fromInt s.goroutine ++ ")"



-- APPEND


{-| A slice that append copied to a new array since the step before, and the others that used its old one.
-}
type alias Move =
    { name : String
    , others : List String
    }


{-| The slices that append moved away from an array they shared.
-}
moves :
    (String -> Bool)
    -> List String
    -> { globals : List Variable, goroutines : List GoroutinesData }
    -> { globals : List Variable, goroutines : List GoroutinesData }
    -> List Move
moves showField sourceLines before now =
    let
        slicesBefore =
            slices showField before.globals before.goroutines

        slicesNow =
            slices showField now.globals now.goroutines

        sizes =
            itemSizes (slicesBefore ++ slicesNow)

        isAppend s =
            List.drop (s.line - 1) sourceLines
                |> List.head
                |> Maybe.map (String.words >> String.concat >> String.contains (s.path ++ "=append("))
                |> Maybe.withDefault False

        move group old =
            slicesNow
                |> List.filter (\new -> new.addr == old.addr && new.path == old.path)
                |> List.head
                |> Maybe.andThen
                    (\new ->
                        if isAppend old && new.base /= 0 && not (List.any (overlap sizes new) group) then
                            Just
                                { name = nameIn group old
                                , others = List.filter (\s -> s.addr /= old.addr) group |> List.map (nameIn group)
                                }

                        else
                            Nothing
                    )
    in
    groups sizes slicesBefore
        |> List.concatMap (\group -> List.filterMap (move group) group)



-- FINDING THEM


{-| The slices that share an array, together. A group has at least two variables, one of them a slice.
-}
groups : Dict String Int -> List Slice -> List (List Slice)
groups sizes all =
    let
        add ( i, s ) found =
            let
                ( touching, others ) =
                    List.partition (List.any (\( _, other ) -> overlap sizes s other)) found
            in
            -- s can connect groups that were apart
            others ++ [ List.concat touching ++ [ ( i, s ) ] ]
    in
    -- both the groups and what's in them stay in the order of all
    List.indexedMap Tuple.pair all
        |> List.foldl add []
        |> List.map (List.sortBy Tuple.first)
        |> List.sortBy (List.head >> Maybe.map Tuple.first >> Maybe.withDefault 0)
        |> List.map (List.map Tuple.second)
        |> List.filter (\group -> List.length group > 1 && List.any (not << .isArray) group)


overlap : Dict String Int -> Slice -> Slice -> Bool
overlap sizes a b =
    case Dict.get a.itemType sizes of
        Just size ->
            a.itemType == b.itemType && a.base < b.base + b.cap * size && b.base < a.base + a.cap * size

        Nothing ->
            False


{-| How many bytes an item of each type takes, from the distance between two items, or because every
Go program has it that way.
-}
itemSizes : List Slice -> Dict String Int
itemSizes all =
    List.foldl
        (\s sizes ->
            case ( s.items, knownSize s.itemType ) of
                ( _, Just size ) ->
                    Dict.insert s.itemType size sizes

                ( (VariableI first) :: (VariableI second) :: _, Nothing ) ->
                    if second.addr > first.addr then
                        Dict.insert s.itemType (second.addr - first.addr) sizes

                    else
                        sizes

                _ ->
                    sizes
        )
        Dict.empty
        all


knownSize : String -> Maybe Int
knownSize itemType =
    if List.member itemType [ "bool", "int8", "uint8" ] then
        Just 1

    else if List.member itemType [ "int32", "uint32", "float32" ] then
        Just 4

    else if List.member itemType [ "int", "uint", "int64", "uint64", "float64" ] || String.startsWith "*" itemType then
        Just 8

    else if List.member itemType [ "string", "error", "interface {}" ] then
        Just 16

    else if String.startsWith "[]" itemType then
        Just 24

    else
        Nothing


{-| All slices and arrays with items or room for them, from the outermost frame to the innermost. A
variable that several functions see, e.g. a closure's, is there once.
-}
slices : (String -> Bool) -> List Variable -> List GoroutinesData -> List Slice
slices showField globals goroutines =
    let
        currentLine =
            List.head goroutines
                |> Maybe.andThen (.stacktrace >> List.filter isUserFrame >> List.head)
                |> Maybe.map .line
                |> Maybe.withDefault 0

        inGlobals =
            List.concatMap (inVariable showField { function = "", goroutine = 0, frame = 0, line = currentLine } 4 "") globals

        inGoroutine g =
            g.stacktrace
                |> List.filter isUserFrame
                |> List.reverse
                |> List.indexedMap (inFrame g.goroutine.id)
                |> List.concat

        inFrame id index frame =
            Maybe.withDefault [] frame.arguments
                ++ Maybe.withDefault [] frame.locals
                |> List.concatMap (inVariable showField { function = removeMainPrefix frame.function.name, goroutine = id, frame = index, line = frame.line } 4 "")
    in
    (inGlobals ++ List.concatMap inGoroutine (List.sortBy (.goroutine >> .id) goroutines))
        |> List.foldl
            (\s ( seen, unique ) ->
                if Dict.member s.addr seen then
                    ( seen, unique )

                else
                    ( Dict.insert s.addr () seen, s :: unique )
            )
            ( Dict.empty, [] )
        |> Tuple.second
        |> List.reverse


type alias Place =
    { function : String
    , goroutine : Int
    , frame : Int
    , line : Int
    }


inVariable : (String -> Bool) -> Place -> Int -> String -> Variable -> List Slice
inVariable showField place depth prefix (VariableI v) =
    let
        path =
            if String.isEmpty prefix then
                removeMainPrefix v.name

            else
                prefix

        inside childPath child =
            inVariable showField place (depth - 1) childPath child

        inElements =
            v.children |> List.indexedMap (\i child -> inside (path ++ "[" ++ String.fromInt i ++ "]") child) |> List.concat

        this isArray base cap =
            if base == 0 || cap == 0 || v.addr == 0 then
                []

            else
                [ { path = path
                  , function = place.function
                  , goroutine = place.goroutine
                  , frame = place.frame
                  , line = place.line
                  , addr = v.addr
                  , base = base
                  , len = v.len
                  , cap = cap
                  , itemType = itemTypeOf (VariableI v)
                  , items = v.children
                  , isArray = isArray
                  }
                ]
    in
    if depth <= 0 || String.isEmpty path then
        []

    else if v.kind == sliceKind then
        this False v.base v.cap ++ inElements

    else if v.kind == arrayKind then
        this True v.addr v.len ++ inElements

    else if v.kind == structKind then
        v.children
            |> List.filter (\(VariableI field) -> showField field.name)
            |> List.concatMap (\(VariableI field) -> inside (path ++ "." ++ field.name) (VariableI field))

    else if v.kind == ptrKind && v.value /= "0" then
        -- p.Items is the field of the struct p points to
        v.children
            |> List.filter (\(VariableI target) -> target.kind == structKind)
            |> List.concatMap (inside path)

    else if v.kind == mapKind then
        inMap inside path v.children

    else
        []


{-| A map's children are its keys and values, one after the other.
-}
inMap : (String -> Variable -> List Slice) -> String -> List Variable -> List Slice
inMap inside path children =
    case children of
        (VariableI key) :: value :: rest ->
            let
                keyText =
                    if key.kind == stringKind then
                        "\"" ++ key.value ++ "\""

                    else
                        key.value
            in
            inside (path ++ "[" ++ keyText ++ "]") value ++ inMap inside path rest

        _ ->
            []


itemTypeOf : Variable -> String
itemTypeOf (VariableI v) =
    case v.children of
        (VariableI item) :: _ ->
            item.type_

        [] ->
            if String.startsWith "[" v.type_ then
                -- "[]int" or "[5]int"
                String.indexes "]" v.type_ |> List.head |> Maybe.map (\i -> String.dropLeft (i + 1) v.type_) |> Maybe.withDefault ""

            else
                ""


isUserFrame : StackFrame -> Bool
isUserFrame frame =
    String.endsWith "main.go" frame.file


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


mapKind : Int
mapKind =
    21


ptrKind : Int
ptrKind =
    22


sliceKind : Int
sliceKind =
    23


stringKind : Int
stringKind =
    24


structKind : Int
structKind =
    25

module Steps.Waiting exposing (Waiting, channelName, explain, names, userLine, waiting, waitingLines)

{-| Explains, in plain words, what a goroutine that's blocked is waiting for.
The runtime's words for it, e.g. "chan receive" or "semacquire", are in the goroutine's status.
-}

import Steps.Decoder exposing (GoroutinesData, StackFrame, Variable(..))


type alias Waiting =
    { line : Maybe Int -- the line of the user's code the goroutine waits on
    , what : String -- what it waits for, e.g. "to receive from", followed by the channel if there's one
    , channel : Maybe String -- the name of the channel it waits on, e.g. "results"
    , explanation : String -- the status in plain words, for a tooltip
    }


{-| What the goroutine waits for, or Nothing if it isn't waiting.
The other goroutines and the global variables are where the channel's name is looked for.
-}
waiting : List Variable -> List GoroutinesData -> GoroutinesData -> Maybe Waiting
waiting globals goroutines goroutine =
    explain goroutine.status (userLine goroutine) (channelName globals goroutines goroutine)


{-| What a goroutine with this status waits for, or Nothing if it isn't waiting, given the line it's on
and the name of the channel it waits on, if they're known.
-}
explain : String -> Maybe Int -> Maybe String -> Maybe Waiting
explain goroutineStatus line channel =
    let
        make what explanation =
            Just { line = line, what = what, channel = Nothing, explanation = explanation }

        onChannel what explanation =
            case channel of
                Just name ->
                    Just { line = line, what = what, channel = Just name, explanation = explanation }

                Nothing ->
                    make (what ++ " a channel") explanation
    in
    case goroutineStatus of
        "chan receive" ->
            onChannel "to receive from" "It goes on when another goroutine sends a value on the channel, or closes it."

        "chan send" ->
            onChannel "to send on" "It goes on when another goroutine receives the value. If the channel has a buffer, it's full."

        "chan receive (nil chan)" ->
            make "to receive from a nil channel" "Nothing is ever sent on a nil channel, so this goroutine waits forever."

        "chan send (nil chan)" ->
            make "to send on a nil channel" "Nobody can receive from a nil channel, so this goroutine waits forever."

        "select" ->
            make "in a select" "It goes on when one of the select's cases is ready."

        "select (no cases)" ->
            make "in an empty select" "select {} has no case that could be ready, so it waits forever."

        "sleep" ->
            make "for time.Sleep to end" "Other goroutines can run while it sleeps."

        "sync.WaitGroup.Wait" ->
            make "for a WaitGroup" "wg.Wait() goes on once wg.Done() was called for every wg.Add()."

        "semacquire" ->
            make "for a WaitGroup or a Mutex" "Calls like wg.Wait() and mu.Lock() wait here, until another goroutine calls wg.Done() or mu.Unlock()."

        "sync.Mutex.Lock" ->
            make "for a Mutex" "Another goroutine holds the lock. This one goes on once that one calls Unlock()."

        "sync.RWMutex.Lock" ->
            make "for an RWMutex" "Other goroutines hold the lock. This one goes on once they all unlock it."

        "sync.RWMutex.RLock" ->
            make "for an RWMutex" "Another goroutine holds the lock for writing. This one goes on once it calls Unlock()."

        "sync.Cond.Wait" ->
            make "in sync.Cond.Wait" "It goes on when another goroutine calls Signal() or Broadcast()."

        "IO wait" ->
            make "for input or output" "It waits for the network or a file."

        status ->
            if List.member status notWaiting then
                Nothing

            else
                make ("(" ++ status ++ ")") ("The Go runtime calls what it waits for \"" ++ status ++ "\".")


{-| The statuses of goroutines that aren't blocked: they run, are about to, or are in a system call.
-}
notWaiting : List String
notWaiting =
    [ "", "running", "runnable", "syscall", "copystack", "preempted", "idle", "dead" ]


{-| The lines where some goroutine waits, to mark them in the code.
-}
waitingLines : List GoroutinesData -> List Int
waitingLines goroutines =
    List.filterMap (\goroutine -> waiting [] goroutines goroutine |> Maybe.andThen .line) goroutines


{-| What to call the goroutines with these ids, e.g. "main", "#6 and #7", or "8 goroutines"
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


{-| The line of the user's code the goroutine is on.
-}
userLine : GoroutinesData -> Maybe Int
userLine goroutine =
    goroutine.stacktrace
        |> List.filter (\frame -> String.endsWith "main.go" frame.file)
        |> List.head
        |> Maybe.map .line


{-| The name of the channel the goroutine waits on, as its own code calls it if it can:
its frames are searched first, from the top, then the other goroutines' and the global variables.
-}
channelName : List Variable -> List GoroutinesData -> GoroutinesData -> Maybe String
channelName globals goroutines goroutine =
    if goroutine.waitingOnChannel == 0 then
        Nothing

    else
        (List.concatMap frameVariables goroutine.stacktrace
            ++ List.concatMap (.stacktrace >> List.concatMap frameVariables) goroutines
            ++ globals
        )
            |> List.filterMap (pathTo goroutine.waitingOnChannel 3 "")
            |> List.head


frameVariables : StackFrame -> List Variable
frameVariables frame =
    Maybe.withDefault [] frame.locals ++ Maybe.withDefault [] frame.arguments


{-| The path to a channel variable whose base is addr, e.g. "results" or "s.jobs", looking inside
structs and pointers depth levels deep.
-}
pathTo : Int -> Int -> String -> Variable -> Maybe String
pathTo addr depth prefix (VariableI v) =
    let
        -- what a pointer points to has no name: p.ch is the field of the struct p points to
        path =
            if String.isEmpty v.name then
                prefix

            else if String.isEmpty prefix then
                v.name

            else
                prefix ++ "." ++ v.name
    in
    if v.kind == chanKind then
        if v.base == addr && not (String.isEmpty path) then
            Just path

        else
            Nothing

    else if depth > 0 && (v.kind == structKind || v.kind == ptrKind) then
        List.filterMap (pathTo addr (depth - 1) path) v.children |> List.head

    else
        Nothing


{-| Kinds of variables, from Go's reflect.Kind
-}
chanKind : Int
chanKind =
    18


ptrKind : Int
ptrKind =
    22


structKind : Int
structKind =
    25

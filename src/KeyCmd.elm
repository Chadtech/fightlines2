module KeyCmd exposing
    ( KeyCmd
    , a
    , backQuote
    , batch
    , c
    , cmd
    , comma
    , ctrl
    , d
    , decoder
    , downArrow
    , downGamerKeys
    , enter
    , escape
    , firstPress
    , fromKeys
    , leftArrow
    , leftGamerKeys
    , map
    , minus
    , none
    , outsideTextEntry
    , period
    , plus
    , rightArrow
    , rightGamerKeys
    , s
    , shift
    , subscriptions
    , upArrow
    , upGamerKeys
    , w
    )

import Browser.Events
import Json.Decode as Decode exposing (Decoder)
import OperatingSystem exposing (OperatingSystem)



--------------------------------------------------------------------------------
-- TYPES --
--------------------------------------------------------------------------------


type KeyCmd msg
    = Single (Model msg)
    | Batch (List (KeyCmd msg))


type alias Model msg =
    { msg : msg
    , command : Command
    , shift : Shift
    , keys : List String
    , filters : List Filter
    }


type Filter
    = FirstPress
    | OutsideTextEntry


type Command
    = Command Bool


type Cmd
    = Cmd Bool


type Shift
    = Shift Bool


type Ctrl
    = Ctrl Bool



--------------------------------------------------------------------------------
-- IMPLEMENTATION --
--------------------------------------------------------------------------------


mapModels : (Model a -> Model msg) -> KeyCmd a -> KeyCmd msg
mapModels f keyCmd =
    case keyCmd of
        Single model ->
            Single (f model)

        Batch keyCmds ->
            Batch <| List.map (mapModels f) keyCmds


fromKeys : List String -> msg -> KeyCmd msg
fromKeys keys msg =
    Single
        { keys = keys
        , msg = msg
        , command = Command False
        , shift = Shift False
        , filters = []
        }



--------------------------------------------------------------------------------
-- API --
--------------------------------------------------------------------------------


none : KeyCmd msg
none =
    batch []


batch : List (KeyCmd msg) -> KeyCmd msg
batch =
    Batch


map : (a -> msg) -> KeyCmd a -> KeyCmd msg
map toMsg keyCmd =
    case keyCmd of
        Single model ->
            Single
                { msg = toMsg model.msg
                , command = model.command
                , shift = model.shift
                , keys = model.keys
                , filters = model.filters
                }

        Batch keyCmds ->
            Batch <| List.map (map toMsg) keyCmds


cmd : KeyCmd msg -> KeyCmd msg
cmd =
    mapModels (\model -> { model | command = Command True })


ctrl : msg -> KeyCmd msg
ctrl =
    fromKeys [ "Control", "ctrl" ]


shift : KeyCmd msg -> KeyCmd msg
shift =
    mapModels (\model -> { model | shift = Shift True })


firstPress : KeyCmd msg -> KeyCmd msg
firstPress =
    mapModels (\model -> { model | filters = FirstPress :: model.filters })


outsideTextEntry : KeyCmd msg -> KeyCmd msg
outsideTextEntry =
    mapModels (\model -> { model | filters = OutsideTextEntry :: model.filters })


period : msg -> KeyCmd msg
period =
    fromKeys [ "period", "." ]


enter : msg -> KeyCmd msg
enter =
    fromKeys [ "Enter" ]


escape : msg -> KeyCmd msg
escape =
    fromKeys [ "Escape", "escape" ]


backQuote : msg -> KeyCmd msg
backQuote =
    fromKeys [ "`" ]


comma : msg -> KeyCmd msg
comma =
    fromKeys [ "comma", ",", "Comma" ]


a : msg -> KeyCmd msg
a =
    fromKeys [ "a" ]


{-| Match the C key with Shift released, including with Caps Lock on.
-}
c : msg -> KeyCmd msg
c =
    fromKeys [ "c", "C" ]


d : msg -> KeyCmd msg
d =
    fromKeys [ "d" ]


s : msg -> KeyCmd msg
s =
    fromKeys [ "s" ]


w : msg -> KeyCmd msg
w =
    fromKeys [ "w" ]


rightArrow : msg -> KeyCmd msg
rightArrow =
    fromKeys [ "ArrowRight" ]


leftArrow : msg -> KeyCmd msg
leftArrow =
    fromKeys [ "ArrowLeft" ]


upArrow : msg -> KeyCmd msg
upArrow =
    fromKeys [ "ArrowUp" ]


downArrow : msg -> KeyCmd msg
downArrow =
    fromKeys [ "ArrowDown" ]


leftGamerKeys : msg -> KeyCmd msg
leftGamerKeys =
    fromKeys [ "ArrowLeft", "a" ]


rightGamerKeys : msg -> KeyCmd msg
rightGamerKeys =
    fromKeys [ "ArrowRight", "d" ]


upGamerKeys : msg -> KeyCmd msg
upGamerKeys =
    fromKeys [ "ArrowUp", "w" ]


downGamerKeys : msg -> KeyCmd msg
downGamerKeys =
    fromKeys [ "ArrowDown", "s" ]


plus : msg -> KeyCmd msg
plus msg =
    batch
        [ fromKeys [ "+", "=" ] msg
        , shift (fromKeys [ "+" ] msg)
        ]


minus : msg -> KeyCmd msg
minus =
    fromKeys [ "-" ]


subscriptions : OperatingSystem -> List (KeyCmd msg) -> Sub msg
subscriptions os keyCmds =
    Browser.Events.onKeyDown (decoder os keyCmds)


decoder : OperatingSystem -> List (KeyCmd msg) -> Decoder msg
decoder os keyCmds =
    let
        fromEvent :
            KeyCmd msg
            -> Cmd
            -> Shift
            -> String
            -> Ctrl
            -> Decoder msg
        fromEvent remaining (Cmd eventCmdKey) eventShiftKey eventKey (Ctrl eventCtrlKey) =
            case remaining of
                Single model ->
                    let
                        cmdKeyPressed : Bool
                        cmdKeyPressed =
                            if
                                (os == OperatingSystem.MacOS)
                                    || (os == OperatingSystem.IOS)
                            then
                                eventCmdKey

                            else
                                eventCtrlKey

                        commandMatches : Bool
                        commandMatches =
                            case model.command of
                                Command True ->
                                    cmdKeyPressed

                                Command False ->
                                    not (eventCmdKey || eventCtrlKey)
                    in
                    if
                        List.member eventKey model.keys
                            && commandMatches
                            && (model.shift == eventShiftKey)
                    then
                        List.foldr applyFilter (Decode.succeed model.msg) model.filters

                    else
                        Decode.fail "key does not match this shortcut"

                Batch commands ->
                    commands
                        |> List.map
                            (\command ->
                                fromEvent
                                    command
                                    (Cmd eventCmdKey)
                                    eventShiftKey
                                    eventKey
                                    (Ctrl eventCtrlKey)
                            )
                        |> Decode.oneOf

        keyDecoder : Decoder msg
        keyDecoder =
            Decode.map4
                (fromEvent <| batch keyCmds)
                (Decode.field "metaKey" Decode.bool
                    |> Decode.map Cmd
                )
                (Decode.field "shiftKey" Decode.bool
                    |> Decode.map Shift
                )
                (Decode.field "key" Decode.string)
                (Decode.field "ctrlKey" Decode.bool
                    |> Decode.map Ctrl
                )
                |> Decode.andThen identity

        withoutAlt : Bool -> Decoder msg
        withoutAlt altPressed =
            if altPressed then
                Decode.fail "alt shortcuts belong to the browser"

            else
                keyDecoder
    in
    Decode.field "altKey" Decode.bool
        |> Decode.andThen withoutAlt


applyFilter : Filter -> Decoder msg -> Decoder msg
applyFilter filter remaining =
    let
        ignoreWhen : String -> Decoder Bool -> Decoder msg
        ignoreWhen reason predicate =
            let
                filtered : Bool -> Decoder msg
                filtered shouldIgnore =
                    if shouldIgnore then
                        Decode.fail reason

                    else
                        remaining
            in
            Decode.andThen filtered predicate
    in
    case filter of
        FirstPress ->
            ignoreWhen "key is repeating" (Decode.field "repeat" Decode.bool)

        OutsideTextEntry ->
            ignoreWhen "key belongs to text entry"
                (Decode.map2 (||)
                    (Decode.field "isComposing" Decode.bool)
                    (Decode.at [ "target", "tagName" ] Decode.string
                        |> Decode.map
                            (\tag ->
                                List.member
                                    tag
                                    [ "INPUT"
                                    , "TEXTAREA"
                                    , "SELECT"
                                    ]
                            )
                    )
                )

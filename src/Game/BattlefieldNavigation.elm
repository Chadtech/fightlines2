module Game.BattlefieldNavigation exposing
    ( DragMode(..)
    , Model
    , Msg(..)
    , TouchInput(..)
    , TouchRoute(..)
    , TouchUpdate
    , active
    , camera
    , finishReturn
    , init
    , panDown
    , panLeft
    , panRight
    , panUp
    , press
    , resetViewport
    , returning
    , scroll
    , setMaxZoom
    , setOffset
    , setZoom
    , startReturn
    , subscriptions
    , suppressesClick
    , touch
    , touchRoute
    , touchWithRoute
    , tracingTouch
    , update
    , zoomIn
    , zoomOut
    )

import Browser.Events
import Game.Camera as Camera exposing (Camera)
import Json.Decode as Decode
import Point exposing (Point)
import PointerGesture exposing (PointerGesture)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias Model =
    { offset : Point
    , zoom : Float
    , maxZoom : Float
    , gesture : Gesture
    , returnMotion : ReturnMotion
    }


type Gesture
    = MouseGesture PointerGesture
    | TouchGesture TouchGesture


type ReturnMotion
    = Settled
    | Returning


type DragMode
    = PanCamera
    | TraceRoute


type Msg
    = MouseMoved Point Int
    | MouseReleased Point
    | WindowVisibilityChanged Browser.Events.Visibility


{-| Touch positions and wheel anchors are in pixels relative to the center
of the full navigation surface, including areas under overlaid controls.
-}
type TouchInput
    = TouchStarted (List Point)
    | TouchMoved (List Point)
    | TouchEnded TouchRelease
    | TouchCancelled


type alias TouchRelease =
    { remaining : List Point
    , released : List Point
    }


type TouchGesture
    = SingleTouch TouchContact
    | Pinching Pinch
    | AwaitingTouchRelease


type alias TouchContact =
    { mode : DragMode
    , pointer : PointerGesture
    , point : Point
    }


type TouchRoute
    = TraceAt Point
    | ReleaseAt Point


type alias TouchUpdate =
    { navigation : Model
    , route : List TouchRoute
    }


type alias Pinch =
    { midpoint : Point
    , distance : Float
    }



----------------------------------------------------------------
-- INIT --
----------------------------------------------------------------


init : Model
init =
    { offset = { x = 0, y = 0 }
    , zoom = 1
    , maxZoom = 3
    , gesture = MouseGesture PointerGesture.idle
    , returnMotion = Settled
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


camera : Model -> Camera
camera model =
    { offset = model.offset, zoom = model.zoom }


setMaxZoom : Float -> Model -> Model
setMaxZoom maxZoom model =
    if model.zoom > maxZoom then
        zoomAt { x = 0, y = 0 } 1 { model | maxZoom = maxZoom }

    else
        { model | maxZoom = maxZoom }


startReturn : Model -> Model
startReturn model =
    model
        |> setReturnMotion Returning


finishReturn : Model -> Model
finishReturn model =
    model
        |> setReturnMotion Settled


returning : Model -> Bool
returning model =
    model.returnMotion == Returning


active : Model -> Bool
active model =
    case model.gesture of
        MouseGesture gesture ->
            PointerGesture.active gesture

        TouchGesture _ ->
            True


suppressesClick : Model -> Bool
suppressesClick model =
    case model.gesture of
        MouseGesture gesture ->
            PointerGesture.suppressesClick gesture

        TouchGesture (SingleTouch contact) ->
            PointerGesture.suppressesClick contact.pointer

        TouchGesture _ ->
            True


tracingTouch : Model -> Maybe Point
tracingTouch model =
    case model.gesture of
        TouchGesture (SingleTouch { mode, pointer, point }) ->
            if (mode == TraceRoute) && PointerGesture.suppressesClick pointer then
                Just point

            else
                Nothing

        _ ->
            Nothing


panLeft : Model -> Model
panLeft model =
    model
        |> setOffset
            { x = model.offset.x + 48, y = model.offset.y }


panRight : Model -> Model
panRight model =
    model
        |> setOffset
            { x = model.offset.x - 48, y = model.offset.y }


panUp : Model -> Model
panUp model =
    model
        |> setOffset
            { x = model.offset.x, y = model.offset.y + 48 }


panDown : Model -> Model
panDown model =
    model
        |> setOffset
            { x = model.offset.x, y = model.offset.y - 48 }


zoomIn : Model -> Model
zoomIn model =
    zoomAt { x = 0, y = 0 } 1.25 model


zoomOut : Model -> Model
zoomOut model =
    zoomAt { x = 0, y = 0 } 0.8 model


resetViewport : Model -> Model
resetViewport model =
    model
        |> setOffset
            { x = 0, y = 0 }
        |> setZoom 1
        |> setGesture (MouseGesture PointerGesture.idle)


press : Point -> Model -> Model
press point model =
    model
        |> setGesture (MouseGesture (PointerGesture.press { start = point, origin = model.offset }))


touch : TouchInput -> Model -> Model
touch input model =
    (touchWithRoute PanCamera input model).navigation


touchWithRoute :
    DragMode
    -> TouchInput
    -> Model
    -> TouchUpdate
touchWithRoute startMode input model =
    let
        navigation : Model
        navigation =
            case input of
                TouchStarted points ->
                    case model.gesture of
                        TouchGesture AwaitingTouchRelease ->
                            model

                        _ ->
                            startTouch startMode points model

                TouchMoved points ->
                    moveTouch points model

                TouchEnded touches ->
                    endTouch touches model

                TouchCancelled ->
                    model |> setGesture (MouseGesture PointerGesture.cancel)
    in
    { navigation = navigation
    , route = touchRoute input { before = model, after = navigation }
    }


{-| A release can cross the drag threshold on its own. The original
contact owns the mode and the resulting gesture determines suppression.
-}
touchRoute :
    TouchInput
    -> { before : Model, after : Model }
    -> List TouchRoute
touchRoute input { before, after } =
    case before.gesture of
        TouchGesture (SingleTouch { mode, pointer }) ->
            if (mode == TraceRoute) && suppressesClick after then
                tracedContacts input pointer

            else
                []

        _ ->
            []


tracedContacts : TouchInput -> PointerGesture -> List TouchRoute
tracedContacts input gesture =
    let
        fromStart : TouchRoute -> List TouchRoute
        fromStart contact =
            case PointerGesture.pressedAt gesture of
                Just start ->
                    [ TraceAt start, contact ]

                Nothing ->
                    [ contact ]
    in
    case input of
        TouchMoved [ point ] ->
            fromStart (TraceAt point)

        TouchEnded { remaining, released } ->
            case ( remaining, released ) of
                ( [], [ point ] ) ->
                    fromStart (ReleaseAt point)

                _ ->
                    []

        _ ->
            []


scroll : Point -> Float -> Model -> Model
scroll anchor delta model =
    zoomAt anchor (e ^ (negate (clamp -100 100 delta) * 0.002)) model



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


setReturnMotion : ReturnMotion -> Model -> Model
setReturnMotion returnMotion model =
    { model | returnMotion = returnMotion }


setOffset : Point -> Model -> Model
setOffset offset model =
    { model | offset = offset }


setZoom : Float -> Model -> Model
setZoom zoom model =
    { model | zoom = zoom }


setGesture : Gesture -> Model -> Model
setGesture gesture model =
    { model | gesture = gesture }


drag : DragMode -> Point -> Model -> Model
drag dragMode point model =
    let
        move : (PointerGesture -> Gesture) -> PointerGesture -> Model
        move wrap gesture =
            let
                moved : { gesture : PointerGesture, offset : Maybe Point }
                moved =
                    PointerGesture.move point gesture

                offset : Point
                offset =
                    case dragMode of
                        PanCamera ->
                            Maybe.withDefault model.offset moved.offset

                        TraceRoute ->
                            model.offset
            in
            model
                |> setGesture (wrap moved.gesture)
                |> setOffset offset
    in
    case model.gesture of
        MouseGesture gesture ->
            move MouseGesture gesture

        TouchGesture (SingleTouch contact) ->
            let
                movedContact : PointerGesture -> Gesture
                movedContact pointer =
                    TouchGesture (SingleTouch { contact | point = point, pointer = pointer })
            in
            move movedContact contact.pointer

        TouchGesture _ ->
            model


zoomAt : Point -> Float -> Model -> Model
zoomAt anchor factor model =
    let
        zoom : Float
        zoom =
            clamp 0.35 model.maxZoom (model.zoom * factor)

        next : Camera
        next =
            Camera.zoomAt anchor zoom (camera model)
    in
    model
        |> setZoom next.zoom
        |> setOffset next.offset
        |> finish


finish : Model -> Model
finish model =
    case model.gesture of
        MouseGesture gesture ->
            model |> setGesture (MouseGesture (PointerGesture.finish gesture))

        TouchGesture _ ->
            model


pinch : { first : Point, second : Point } -> Pinch
pinch points =
    { midpoint =
        { x = (points.first.x + points.second.x) / 2
        , y = (points.first.y + points.second.y) / 2
        }
    , distance = max 1 (sqrt ((points.second.x - points.first.x) ^ 2 + (points.second.y - points.first.y) ^ 2))
    }


startTouch : DragMode -> List Point -> Model -> Model
startTouch mode points model =
    case points of
        first :: second :: _ ->
            model |> setGesture (TouchGesture (Pinching (pinch { first = first, second = second })))

        [ point ] ->
            let
                contact : TouchContact
                contact =
                    { mode = mode
                    , pointer =
                        PointerGesture.press
                            { start = point, origin = model.offset }
                    , point = point
                    }
            in
            model |> setGesture (TouchGesture (SingleTouch contact))

        [] ->
            model


moveTouch : List Point -> Model -> Model
moveTouch points model =
    case ( model.gesture, points ) of
        ( TouchGesture (SingleTouch contact), [ point ] ) ->
            drag contact.mode point model

        ( TouchGesture (Pinching previous), first :: second :: _ ) ->
            let
                current : Pinch
                current =
                    pinch { first = first, second = second }

                zoomed : Model
                zoomed =
                    zoomAt previous.midpoint (current.distance / previous.distance) model
            in
            zoomed
                |> setGesture (TouchGesture (Pinching current))
                |> setOffset
                    { x = zoomed.offset.x + current.midpoint.x - previous.midpoint.x
                    , y = zoomed.offset.y + current.midpoint.y - previous.midpoint.y
                    }

        _ ->
            model


endTouch : TouchRelease -> Model -> Model
endTouch touches model =
    case ( model.gesture, touches.remaining ) of
        ( TouchGesture (SingleTouch contact), [] ) ->
            let
                moved : Model
                moved =
                    case touches.released of
                        [ point ] ->
                            model
                                |> setGesture (MouseGesture contact.pointer)
                                |> drag contact.mode point

                        _ ->
                            model |> setGesture (MouseGesture contact.pointer)
            in
            finish moved

        ( TouchGesture _, [] ) ->
            model |> setGesture (MouseGesture PointerGesture.cancel)

        ( TouchGesture _, _ ) ->
            -- Wait for every finger to lift after pinching. Lifting one finger
            -- must not turn the remaining finger into a new tap or jump the map.
            model |> setGesture (TouchGesture AwaitingTouchRelease)

        ( MouseGesture _, _ ) ->
            model



----------------------------------------------------------------
-- UPDATE --
----------------------------------------------------------------


{-| Mouse route tracing retains click suppression while keeping the camera fixed.
-}
update : DragMode -> Msg -> Model -> Model
update dragMode msg model =
    case msg of
        MouseMoved point buttons ->
            case model.gesture of
                MouseGesture _ ->
                    if buttons == 0 then
                        finish model

                    else
                        drag dragMode point model

                TouchGesture _ ->
                    model

        MouseReleased point ->
            case model.gesture of
                MouseGesture _ ->
                    model
                        |> drag dragMode point
                        |> finish

                TouchGesture _ ->
                    model

        WindowVisibilityChanged _ ->
            case model.gesture of
                TouchGesture _ ->
                    model |> setGesture (MouseGesture PointerGesture.cancel)

                MouseGesture _ ->
                    finish model



----------------------------------------------------------------
-- SUBSCRIPTIONS --
----------------------------------------------------------------


subscriptions : Model -> Sub Msg
subscriptions model =
    case model.gesture of
        TouchGesture _ ->
            Browser.Events.onVisibilityChange WindowVisibilityChanged

        MouseGesture gesture ->
            if PointerGesture.active gesture then
                Sub.batch
                    [ Browser.Events.onMouseMove
                        (Decode.map2
                            MouseMoved
                            Point.decoder
                            (Decode.field "buttons" Decode.int)
                        )
                    , Browser.Events.onMouseUp (Decode.map MouseReleased Point.decoder)
                    , Browser.Events.onVisibilityChange WindowVisibilityChanged
                    ]

            else
                Sub.none

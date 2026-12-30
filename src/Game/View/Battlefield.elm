module Game.View.Battlefield exposing
    ( Args
    , DestinationArgs
    , DestinationPurpose(..)
    , DirectionArgs
    , DirectionPurpose(..)
    , FactoryDeployment
    , FreightUnload
    , IndirectTargetArgs
    , Interaction(..)
    , Msg(..)
    , OrdersView
    , PlaybackView
    , Presentation(..)
    , SavedOverlays
    , UnloadRoute
    , buildingHtmlId
    , camera
    , htmlId
    , inspection
    , interaction
    , navigationControls
    , pointerPressedDecoder
    , projection
    , tileHtmlId
    , toSvg
    , touchInputDecoder
    , unitHtmlId
    , viewportAttributes
    , wheelScrolledDecoder
    )

import Api.Enum.BuildingKind as BuildingKind
import Api.Enum.Direction exposing (Direction)
import Api.Enum.PlayerNumber exposing (PlayerNumber)
import Api.Enum.ResourceKind as ResourceKind exposing (ResourceKind)
import Api.Enum.SpriteFacing exposing (SpriteFacing)
import Api.Enum.UnitKind as UnitKind
import Css
import Features
import Game.AnimationFrame as AnimationFrame
import Game.ArmyStyle exposing (ArmyStyle)
import Game.BattlefieldNavigation as Navigation exposing (TouchInput)
import Game.Building as Building exposing (Building)
import Game.Camera as Camera exposing (Camera)
import Game.CombatFacing as CombatFacing exposing (CombatFacing)
import Game.CombatRules exposing (CombatRules)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Direction as Direction
import Game.Map as Map exposing (Map)
import Game.Movement as Movement
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder)
import Game.PlaybackPresentation as PlaybackPresentation
import Game.RecordedOrder exposing (RecordedOrder)
import Game.Supply as Supply
import Game.TurnPlayback as TurnPlayback
import Game.Unit as Unit exposing (Unit)
import Game.UnitId as UnitId exposing (UnitId)
import Game.View.Ambush as Ambush
import Game.View.BattlefieldBadge as BattlefieldBadge
import Game.View.CombatEffects as CombatEffects
import Game.View.CombatFacing as CombatFacingView
import Game.View.DepotStock as DepotStock
import Game.View.MovementRoute as MovementRoute
import Game.View.ReplayOrders as ReplayOrders
import Game.View.RotationChoices as RotationChoices
import Game.View.SupplyCrate as SupplyCrate
import Game.View.TargetSight as TargetSight
import Game.View.TerrainTile as TerrainTile
import Game.View.UnitCargo as UnitCargo
import Game.View.UnitDeath as UnitDeath
import Game.View.UnitFacing as UnitFacing
import Game.View.UnitSprite as UnitSprite
import Game.View.UnitWarnings as UnitWarnings
import Html.Attributes as HA
import Html.Lazy as SvgLazy
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Html.Styled.Events as HtmlEvents
import Json.Decode as Decode
import Point exposing (Point)
import Set exposing (Set)
import Size exposing (Size)
import Style as S
import Svg exposing (Svg)
import Svg.Attributes as SA
import Svg.Events as Ev
import Svg.Keyed as SvgKeyed
import Svg.Styled as StyledSvg
import Util.Html.Event as HtmlEvent
import Util.List as ListUtil
import View.Aria as Aria
import View.Button as Button



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type TerrainAppearance
    = ClearTerrain
    | FoggedTerrain
    | DimmedTerrain
    | FoggedDimmedTerrain


type alias TerrainGroups =
    { clear : List Coordinate
    , fogged : List Coordinate
    }


type alias UnloadRoute =
    { unitId : UnitId
    , origin : Coordinate
    , direction : Direction
    }


type alias FreightUnload =
    { kind : ResourceKind
    , origin : Coordinate
    , destination : Coordinate
    }


type FreightUnloadStage
    = AvailableExit
    | PlannedExit Coordinate


type Msg
    = PanLeftClicked
    | PanRightClicked
    | PanUpClicked
    | PanDownClicked
    | ZoomInClicked
    | ZoomOutClicked
    | ResetViewClicked
    | RotationChoicesMsg RotationChoices.Msg
    | ClickedUnit UnitId { detail : Int }
    | PressedEnterOnUnit UnitId
    | PressedSpaceOnUnit UnitId
    | MouseOverUnit UnitId
    | ClickedDepot Coordinate { detail : Int }
    | PressedEnterOnDepot Coordinate
    | PressedSpaceOnDepot Coordinate
    | MouseOverDepot Coordinate
    | ClickedDepotStock Coordinate { detail : Int }
    | PressedEnterOnDepotStock Coordinate
    | PressedSpaceOnDepotStock Coordinate
    | ClickedTile Coordinate { detail : Int }
    | PressedEnterOnTile Coordinate
    | PressedSpaceOnTile Coordinate
    | FocusedBoardUnit UnitId
    | FocusedBoardTile Coordinate
    | TargetPreviewLeft
    | MouseOverTile Coordinate
    | PointerPressed Point
    | TouchInputReceived TouchInput
    | WheelScrolled Point Float
    | HomePressed



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


inspection : OrdersView
inspection =
    { saved = emptySavedOverlays
    , readyFactories = []
    , discoveryFactories = []
    , interaction = Inspecting
    }


interaction : Presentation -> Interaction
interaction presentation =
    case presentation of
        Viewing view ->
            view.interaction

        Playing _ ->
            Inspecting

        Reviewing _ ->
            Inspecting



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


htmlId : String
htmlId =
    "battlefield-navigation"


emptySavedOverlays : SavedOverlays
emptySavedOverlays =
    { orders = []
    , unloadRoutes = []
    , freightUnloads = []
    , factoryDeployments = []
    }


savedOverlays : Presentation -> SavedOverlays
savedOverlays presentation =
    case presentation of
        Viewing view ->
            view.saved

        Playing _ ->
            emptySavedOverlays

        Reviewing _ ->
            emptySavedOverlays


playback : Presentation -> Maybe TurnPlayback.Playback
playback presentation =
    case presentation of
        Viewing _ ->
            Nothing

        Playing view ->
            Just view.animation

        Reviewing review ->
            review.playback |> Maybe.map .animation


rotationSelection : Interaction -> Maybe DirectionArgs
rotationSelection boardInteraction =
    case boardInteraction of
        ChoosingDirection direction ->
            Just direction

        _ ->
            Nothing


isChoosingDestination : Interaction -> Bool
isChoosingDestination boardInteraction =
    case boardInteraction of
        ChoosingDestination _ ->
            True

        ChoosingIndirectTarget _ ->
            True

        _ ->
            False


reachableTiles : Map -> Interaction -> List Coordinate
reachableTiles map boardInteraction =
    case boardInteraction of
        ChoosingDestination destination ->
            List.map .destination destination.options

        ChoosingIndirectTarget target ->
            indirectTargets map target.origin target.range

        _ ->
            []


pointerPressedDecoder : Decode.Decoder Msg
pointerPressedDecoder =
    let
        fromPointerType : String -> Decode.Decoder Msg
        fromPointerType pointerType =
            -- A compatibility mousedown after touch must never restart the gesture
            -- and clear the click suppression established by the swipe or pinch.
            if pointerType == "touch" then
                Decode.fail "touch contacts use touch navigation"

            else
                Decode.field "button" Decode.int
                    |> Decode.andThen primaryPointerPressed
    in
    Decode.field "pointerType" Decode.string
        |> Decode.andThen fromPointerType


primaryPointerPressed : Int -> Decode.Decoder Msg
primaryPointerPressed button =
    if button == 0 then
        Decode.map PointerPressed Point.decoder

    else
        Decode.fail "only the primary button pans"


{-| Compact panels can resize the battlefield between measurements. Use
the navigation surface's current dimensions with its measured page origin.
-}
surfaceCenterDecoder : Point -> Decode.Decoder Point
surfaceCenterDecoder origin =
    let
        center : Float -> Float -> Point
        center width height =
            { x = origin.x + width / 2
            , y = origin.y + height / 2
            }
    in
    Decode.map2 center
        (Decode.at [ "currentTarget", "clientWidth" ] Decode.float)
        (Decode.at [ "currentTarget", "clientHeight" ] Decode.float)


{-| Use page coordinates to match Browser.Dom even on a scrolled page.
-}
battlefieldPointDecoder : Point -> Decode.Decoder Point
battlefieldPointDecoder center =
    let
        relative : Float -> Float -> Point
        relative x y =
            { x = x - center.x, y = y - center.y }
    in
    Decode.map2 relative
        (Decode.field "pageX" Decode.float)
        (Decode.field "pageY" Decode.float)


touchInputDecoder : Point -> Decode.Decoder TouchInput
touchInputDecoder origin =
    let
        contacts : String -> Decode.Decoder (List Point)
        contacts field =
            surfaceCenterDecoder origin
                |> Decode.andThen
                    (\center -> Decode.field field (touchListDecoder center))

        fromType : String -> Decode.Decoder TouchInput
        fromType eventType =
            case eventType of
                "touchstart" ->
                    Decode.map Navigation.TouchStarted (contacts "touches")

                "touchmove" ->
                    Decode.map Navigation.TouchMoved (contacts "touches")

                "touchend" ->
                    Decode.map2 ended
                        (contacts "touches")
                        (contacts "changedTouches")

                "touchcancel" ->
                    Decode.succeed Navigation.TouchCancelled

                _ ->
                    Decode.fail "not a battlefield touch event"

        ended : List Point -> List Point -> TouchInput
        ended remaining released =
            Navigation.TouchEnded { remaining = remaining, released = released }
    in
    Decode.field "type" Decode.string |> Decode.andThen fromType


touchListDecoder : Point -> Decode.Decoder (List Point)
touchListDecoder center =
    let
        contacts : Int -> Decode.Decoder (List Point)
        contacts length =
            List.range 0 (length - 1)
                |> List.map contact
                |> List.foldr (Decode.map2 (::)) (Decode.succeed [])
                |> Decode.map (List.filterMap identity)

        contact : Int -> Decode.Decoder (Maybe Point)
        contact index =
            Decode.field (String.fromInt index)
                (Decode.map2 battlefieldContact
                    (Decode.field "target" battlefieldTargetDecoder)
                    (battlefieldPointDecoder center)
                )

        battlefieldContact : Bool -> Point -> Maybe Point
        battlefieldContact onBattlefield point =
            if onBattlefield then
                Just point

            else
                Nothing
    in
    Decode.field "length" Decode.int
        |> Decode.andThen contacts


{-| Touch targets stay on the original tile or unit as fingers move. Collect
contacts across those descendants, excluding fingers on controls outside the map.
-}
battlefieldTargetDecoder : Decode.Decoder Bool
battlefieldTargetDecoder =
    let
        fromHtmlId : String -> Decode.Decoder Bool
        fromHtmlId targetHtmlId =
            if targetHtmlId == htmlId then
                Decode.succeed True

            else
                Decode.field "parentElement"
                    (Decode.nullable (Decode.lazy (\_ -> battlefieldTargetDecoder)))
                    |> Decode.map (Maybe.withDefault False)
    in
    Decode.field "id" Decode.string
        |> Decode.andThen fromHtmlId


wheelScrolledDecoder : Point -> Decode.Decoder Msg
wheelScrolledDecoder origin =
    let
        anchor : Decode.Decoder Point
        anchor =
            surfaceCenterDecoder origin
                |> Decode.andThen battlefieldPointDecoder
    in
    Decode.map2 WheelScrolled anchor wheelDeltaDecoder


wheelDeltaDecoder : Decode.Decoder Float
wheelDeltaDecoder =
    Decode.map2 normalizeWheelDelta
        (Decode.field "deltaMode" Decode.int)
        (Decode.field "deltaY" Decode.float)


normalizeWheelDelta : Int -> Float -> Float
normalizeWheelDelta mode delta =
    case mode of
        1 ->
            delta * 16

        2 ->
            delta * 800

        _ ->
            delta


navigationKeyDecoder : Decode.Decoder Msg
navigationKeyDecoder =
    Decode.field "key" Decode.string
        |> Decode.andThen navigationKeyPressed


navigationKeyPressed : String -> Decode.Decoder Msg
navigationKeyPressed key =
    if key == "Home" then
        Decode.succeed HomePressed

    else
        Decode.fail "not a navigation key"


preventDefault : msg -> ( msg, Bool )
preventDefault msg =
    ( msg, True )


{-| Reuse the board's facing and coverage markers for a deployment
without a travel segment. The factory plan owns the submitted order.
-}
stationaryFactoryAttack : FactoryDeployment -> Maybe PlannedOrder
stationaryFactoryAttack deployment =
    case ( deployment.path, deployment.attackDirection ) of
        ( [ position ], Just direction ) ->
            Just
                { unitId = deployment.unit.id
                , action =
                    PlannedOrder.AttackMove
                        { move = Movement.start position
                        , direction = direction
                        }
                }

        _ ->
            Nothing


plannedStationaryFacing : List PlannedOrder -> Unit -> Maybe PlannedOrder.Rotation
plannedStationaryFacing orders unit =
    case ListUtil.find (\order -> order.unitId == unit.id) orders of
        Just order ->
            case order.action of
                PlannedOrder.Ambush facing ->
                    Just facing

                PlannedOrder.StandGround facing ->
                    Just facing

                PlannedOrder.AttackMove attack ->
                    if PlannedOrder.isMoving order then
                        Nothing

                    else
                        Just
                            { position = attack.move.destination
                            , direction = attack.direction
                            }

                _ ->
                    Nothing

        Nothing ->
            Nothing


isIndirectTargeting : Interaction -> Bool
isIndirectTargeting boardInteraction =
    case boardInteraction of
        ChoosingIndirectTarget _ ->
            True

        _ ->
            False



----------------------------------------------------------------
-- VIEW --
----------------------------------------------------------------


{-| Attributes for the page-owned navigation surface. Map these attributes to
page messages where the viewport is assembled.
-}
viewportAttributes :
    { dragging : Bool
    , interaction : Interaction
    , pageOrigin : Maybe Point
    }
    -> List (H.Attribute Msg)
viewportAttributes view =
    let
        cursorStyle : Css.Style
        cursorStyle =
            if view.dragging then
                S.grabbingCursor

            else if isIndirectTargeting view.interaction then
                S.crosshairCursor

            else
                S.grabCursor

        touch : Decode.Decoder Msg
        touch =
            case view.pageOrigin of
                Just origin ->
                    Decode.map TouchInputReceived
                        (touchInputDecoder origin)

                Nothing ->
                    -- End an active gesture, but leave fresh taps to the browser.
                    if view.dragging then
                        Decode.succeed (TouchInputReceived Navigation.TouchCancelled)

                    else
                        Decode.fail "waiting for battlefield measurement"

        wheel : Decode.Decoder ( Msg, Bool )
        wheel =
            case view.pageOrigin of
                Just origin ->
                    Decode.map preventDefault
                        (wheelScrolledDecoder origin)

                Nothing ->
                    Decode.fail "waiting for battlefield measurement"
    in
    [ A.id htmlId
    , A.attribute "tabindex" "0"
    , Aria.label "battlefield navigation"
    , A.css
        [ S.relative
        , S.flex1
        , S.minW0
        , S.minH0
        , S.hFull
        , S.row
        , S.itemsCenter
        , S.justifyCenter
        , S.overflowHidden
        , S.userSelectNone
        , S.touchActionNone
        , S.containerSize
        , cursorStyle
        , crtScreen
        ]
    , HtmlEvents.on "touchstart" touch
    , HtmlEvents.on "touchmove" touch
    , HtmlEvents.on "touchend" touch
    , HtmlEvents.on "touchcancel" touch
    , HtmlEvents.on "pointerdown" pointerPressedDecoder
    , HtmlEvents.preventDefaultOn "wheel" wheel
    , HtmlEvents.preventDefaultOn "keydown"
        (Decode.map preventDefault navigationKeyDecoder)
    ]


{-| Keep the CRT overlays fixed to the screen as the camera moves and let
pointer events reach the SVG beneath them.
-}
crtScreen : Css.Style
crtScreen =
    let
        overlay : Css.Style
        overlay =
            Css.batch
                [ S.contentEmpty
                , S.absolute
                , S.inset0
                , S.z1
                , S.pointerEventsNone
                ]

        cornerMask : String
        cornerMask =
            "radial-gradient(ellipse, transparent 74%, black 100%)"

        vignette : String
        vignette =
            "radial-gradient(ellipse, transparent 45%, "
                ++ S.blackStr
                ++ "52 82%, "
                ++ S.blackStr
                ++ "b3 100%)"

        glassGlow : String
        glassGlow =
            "radial-gradient(ellipse at 48% 23%, "
                ++ S.gray5Str
                ++ "16, transparent 60%)"

        scanlines : String
        scanlines =
            "repeating-linear-gradient(0deg, "
                ++ S.blackStr
                ++ "40 0 1px, transparent 1px 4px)"

        phosphorStripes : String
        phosphorStripes =
            "repeating-linear-gradient(90deg, "
                ++ S.red1Str
                ++ "16 0 1px, "
                ++ S.green1Str
                ++ "16 1px 2px, "
                ++ S.blue1Str
                ++ "16 2px 3px)"
    in
    Css.batch
        [ S.isolate
        , Css.before
            [ overlay
            , Css.property "-webkit-backdrop-filter" "blur(1.5px)"
            , Css.property "backdrop-filter" "blur(1.5px)"
            , Css.property "-webkit-mask-image" cornerMask
            , Css.property "mask-image" cornerMask
            ]
        , Css.after
            [ overlay
            , Css.property "background-image"
                (String.join ", " [ vignette, glassGlow, scanlines, phosphorStripes ])
            ]
        ]


{-| Size the board at the camera's zoom so WebKit paints the SVG at its
displayed size. The viewport centers the board before applying the pan offset.
-}
camera :
    { camera : Camera
    , map : Map
    , reducedMotionCamera : Maybe Camera
    , transitioning : Bool
    }
    -> List (Html Msg)
    -> Html Msg
camera view children =
    let
        durationMs : Float
        durationMs =
            if view.transitioning then
                PlaybackPresentation.cameraPanDurationMs

            else
                0

        reducedMotionCamera : Camera
        reducedMotionCamera =
            Maybe.withDefault view.camera view.reducedMotionCamera

        cameraStyle : String -> Camera -> String
        cameraStyle prefix positioned =
            String.concat
                [ prefix
                , "-width:"
                , Camera.boardWidth projection view.map positioned
                , ";"
                , prefix
                , "-left:"
                , String.fromFloat positioned.offset.x
                , "px;"
                , prefix
                , "-top:"
                , String.fromFloat positioned.offset.y
                , "px;"
                ]

        boardTransform : String
        boardTransform =
            Camera.boardTransform projection view.map
    in
    H.div
        [ A.attribute "style"
            (cameraStyle "--camera" view.camera
                ++ cameraStyle "--reduced-motion-camera" reducedMotionCamera
            )
        , A.css
            [ S.relative
            , S.widthValue "var(--camera-width)"
            , S.shrink0
            , S.leftValue "var(--camera-left)"
            , S.topValue "var(--camera-top)"
            , S.containerInlineSize
            , Css.property "transition-property" "left, top, width"
            , Css.property "transition-timing-function" "ease-in-out"
            , Css.property "transition-duration" (String.fromFloat durationMs ++ "ms")
            , S.reducedMotion
                [ Css.property "transition-duration" "0ms"
                , S.widthValue "var(--reduced-motion-camera-width)"
                , S.leftValue "var(--reduced-motion-camera-left)"
                , S.topValue "var(--reduced-motion-camera-top)"
                ]
            ]
        ]
        [ H.div
            [ A.css
                [ S.transform boardTransform ]
            ]
            children
        ]


projection : Camera.Projection
projection =
    Camera.Tilted


navigationControls : Int -> Html Msg
navigationControls zoomPercent =
    let
        zoomLabel : String
        zoomLabel =
            String.fromInt zoomPercent ++ "%"
    in
    H.section
        [ Aria.label "view controls"
        , A.css
            [ S.row
            , S.shrink0
            , S.minW0
            , S.maxWFull
            , S.flexWrap
            , S.itemsCenter
            , S.g1
            , S.compactViewport
                [ S.g1
                , S.wFull
                ]
            ]
        ]
        [ H.div
            [ Aria.role Aria.Group
            , Aria.label "pan map"
            , A.css
                [ S.row
                , S.g0p5
                , S.compactViewport [ S.displayNone ]
                ]
            ]
            [ navigationIconButton "←" "pan left" PanLeftClicked
            , navigationIconButton "↑" "pan up" PanUpClicked
            , navigationIconButton "↓" "pan down" PanDownClicked
            , navigationIconButton "→" "pan right" PanRightClicked
            ]
        , H.div
            [ Aria.role Aria.Group
            , Aria.label "zoom map"
            , A.css
                [ S.grid
                , S.gridColumns "auto minmax(4ch, auto) auto"
                , S.itemsCenter
                , S.g0p5
                , S.compactViewport
                    [ S.gridColumns "2.75rem minmax(0, 1fr) 2.75rem"
                    , S.wFull
                    ]
                ]
            ]
            [ navigationIconButton "−" "zoom out" ZoomOutClicked
            , H.span
                [ A.css
                    [ S.textAlignCenter
                    , S.compactViewport [ S.displayNone ]
                    ]
                ]
                [ H.text zoomLabel ]
            , H.div
                [ A.css
                    [ S.displayNone
                    , S.compactViewport [ S.block ]
                    ]
                ]
                [ Button.secondary zoomLabel ResetViewClicked
                    |> Button.accessibleLabel
                        ("reset view (" ++ zoomLabel ++ ")")
                    |> Button.fullWidth
                    |> Button.toHtml
                ]
            , navigationIconButton "+" "zoom in" ZoomInClicked
            ]
        , H.div
            [ A.css
                [ S.compactViewport [ S.displayNone ] ]
            ]
            [ Button.secondary "reset view" ResetViewClicked
                |> Button.toHtml
            ]
        ]


navigationIconButton : String -> String -> Msg -> Html Msg
navigationIconButton glyph label msg =
    Button.secondary glyph msg
        |> Button.large
        |> Button.iconOnly label
        |> Button.toHtml


at : Coordinate -> List (Svg msg) -> Svg msg
at position children =
    Svg.g [ tileTransform position ] children


tileTransform : Coordinate -> Svg.Attribute msg
tileTransform position =
    SA.transform
        ("translate("
            ++ String.fromInt (position.x * 16)
            ++ " "
            ++ String.fromInt (position.y * 16)
            ++ ")"
        )


freightFrameInset : Float
freightFrameInset =
    0.4


freightFrameFarEdge : Float
freightFrameFarEdge =
    16 - freightFrameInset


freightUnloadMarker :
    Set Coordinate.Key
    -> FreightUnloadStage
    -> ResourceKind
    -> Coordinate
    -> Svg Msg
freightUnloadMarker raisedGlyphKeys stage kind destination =
    let
        markerAttribute : String
        markerAttribute =
            case stage of
                AvailableExit ->
                    "data-freight-unload-preview"

                PlannedExit _ ->
                    "data-freight-unload"

        connector : List (Svg Msg)
        connector =
            case stage of
                AvailableExit ->
                    []

                PlannedExit origin ->
                    [ freightUnloadConnector origin destination ]

        borderDashes : String
        borderDashes =
            case stage of
                AvailableExit ->
                    "none"

                PlannedExit _ ->
                    "1 1"

        frame : Svg Msg
        frame =
            let
                inset : String
                inset =
                    String.fromFloat freightFrameInset

                side : String
                side =
                    String.fromFloat (freightFrameFarEdge - freightFrameInset)
            in
            Svg.rect
                [ SA.x inset
                , SA.y inset
                , SA.width side
                , SA.height side
                , SA.fill "none"
                , SA.stroke S.yellow5Str
                , SA.strokeWidth "0.75"
                , SA.strokeDasharray borderDashes
                ]
                []

        glyphTransform : String
        glyphTransform =
            if Set.member (Coordinate.key destination) raisedGlyphKeys then
                "translate(8 2.4) scale(0.9)"

            else
                "translate(8 8) scale(1.25)"

        glyph : Svg Msg
        glyph =
            Svg.g
                [ SA.transform glyphTransform ]
                [ UnitCargo.freightExitGlyph kind |> StyledSvg.toUnstyled ]

        children : List (Svg Msg)
        children =
            connector ++ [ glyph, frame ]
    in
    Svg.g
        [ tileTransform destination
        , HA.attribute markerAttribute
            (String.toLower (ResourceKind.toString kind))
        , SA.pointerEvents "none"
        , Aria.svgHidden True
        ]
        children


freightUnloadConnector : Coordinate -> Coordinate -> Svg Msg
freightUnloadConnector origin destination =
    let
        source : Point
        source =
            { x = toFloat ((origin.x - destination.x) * 16 + 8)
            , y = toFloat ((origin.y - destination.y) * 16 + 8)
            }

        frameEdge : Float -> String
        frameEdge value =
            clamp freightFrameInset freightFrameFarEdge value
                |> String.fromFloat
    in
    Svg.line
        [ SA.x1 (String.fromFloat source.x)
        , SA.y1 (String.fromFloat source.y)
        , SA.x2 (frameEdge source.x)
        , SA.y2 (frameEdge source.y)
        , SA.stroke S.yellow5Str
        , SA.strokeWidth "0.8"
        , SA.strokeDasharray "1 1"
        ]
        []


plannedFreightUnloadMarker :
    Set Coordinate.Key
    -> FreightUnload
    -> Svg Msg
plannedFreightUnloadMarker raisedGlyphKeys unload =
    freightUnloadMarker raisedGlyphKeys
        (PlannedExit unload.origin)
        unload.kind
        unload.destination


previewFreightUnloads :
    Set Coordinate.Key
    -> Interaction
    -> List (Svg Msg)
previewFreightUnloads raisedGlyphKeys boardInteraction =
    case boardInteraction of
        ChoosingDestination { purpose, options } ->
            case purpose of
                FreightExit kind ->
                    let
                        preview : Movement.Option -> Svg Msg
                        preview option =
                            freightUnloadMarker raisedGlyphKeys
                                AvailableExit
                                kind
                                option.destination
                    in
                    List.map preview options

                _ ->
                    []

        _ ->
            []


unloadRouteDestination : UnloadRoute -> Coordinate
unloadRouteDestination route =
    Direction.step route.origin route.direction


savedCoverage : Size -> List Unit -> List PlannedOrder -> List (Svg Msg)
savedCoverage dimensions units orders =
    let
        saved : PlannedOrder -> Maybe (Svg Msg)
        saved order =
            case order.action of
                PlannedOrder.Ambush facing ->
                    ListUtil.find (\unit -> unit.id == order.unitId) units
                        |> Maybe.map (\unit -> Ambush.coverage dimensions facing.position facing.direction unit.combatRules)

                PlannedOrder.AttackMove attack ->
                    Just (RotationChoices.facingHighlight attack.move.destination attack.direction)

                PlannedOrder.StandGround facing ->
                    Just (RotationChoices.facingHighlight facing.position facing.direction)

                _ ->
                    Nothing
    in
    List.filterMap saved orders


{-| Resolved display inputs. This view cannot edit orders or issue requests.
-}
type alias Args =
    { map : Map
    , units : List Unit
    , buildings : List Building
    , supplyCrates : List Supply.GroundCrate
    , visibleTiles : List Coordinate
    , frame : AnimationFrame.Frame
    , armyStyle : Maybe { style : ArmyStyle, player : PlayerNumber }
    , selected : Maybe Coordinate
    , selectedUnitId : Maybe UnitId
    , facingUnits : List UnitId
    , combatFacingStyle : Features.CombatFacingStyle
    , presentation : Presentation
    }


type Presentation
    = Viewing OrdersView
    | Playing PlaybackView
    | Reviewing ReviewView


type alias ReviewView =
    { playback : Maybe PlaybackView
    , orders : List RecordedOrder
    }


type alias OrdersView =
    { saved : SavedOverlays
    , readyFactories : List Coordinate
    , discoveryFactories : List Coordinate
    , interaction : Interaction
    }


type alias SavedOverlays =
    { orders : List PlannedOrder
    , unloadRoutes : List UnloadRoute
    , freightUnloads : List FreightUnload
    , factoryDeployments : List FactoryDeployment
    }


type alias FactoryDeployment =
    { unit : Unit
    , path : List Coordinate
    , attackDirection : Maybe Direction
    }


type alias PlaybackView =
    { animation : TurnPlayback.Playback
    , loss : Maybe TurnPlayback.Loss
    }


type Interaction
    = Inspecting
    | ChoosingDestination DestinationArgs
    | ChoosingIndirectTarget IndirectTargetArgs
    | ChoosingDirection DirectionArgs


type alias DestinationArgs =
    { options : List Movement.Option
    , purpose : DestinationPurpose
    , path : List Coordinate
    }


type DestinationPurpose
    = MoveDestination
    | AttackMoveDestination
    | UnloadExit
    | FreightExit ResourceKind
    | FactoryDeploymentSquare


type alias IndirectTargetArgs =
    { origin : Coordinate
    , range : Int
    , preview : Maybe Coordinate
    }


type alias DirectionArgs =
    { unitId : UnitId
    , position : Coordinate
    , direction : Direction
    , purpose : DirectionPurpose
    }


type DirectionPurpose
    = AmbushFacing CombatRules
    | StandGroundFacing
    | AttackMoveFacing (List Coordinate)


toSvg : Args -> Svg Msg
toSvg args =
    let
        boardInteraction : Interaction
        boardInteraction =
            interaction args.presentation

        saved : SavedOverlays
        saved =
            savedOverlays args.presentation

        animation : Maybe TurnPlayback.Playback
        animation =
            playback args.presentation

        rotationPreview : Maybe DirectionArgs
        rotationPreview =
            rotationSelection boardInteraction

        visiblePositions : Set Coordinate.Key
        visiblePositions =
            Set.fromList (List.map Coordinate.key args.visibleTiles)

        reachablePositions : Set Coordinate.Key
        reachablePositions =
            Set.fromList (List.map Coordinate.key (reachableTiles args.map boardInteraction))

        paths : List PlannedOrder
        paths =
            saved.orders

        facingOrders : List PlannedOrder
        facingOrders =
            paths ++ List.filterMap stationaryFactoryAttack saved.factoryDeployments

        deployedUnits : List Unit
        deployedUnits =
            List.map .unit saved.factoryDeployments

        orderedUnits : List UnitId
        orderedUnits =
            List.map .unitId paths
                ++ List.map .id deployedUnits

        unloads : List UnloadRoute
        unloads =
            saved.unloadRoutes

        -- A passenger diamond or refinery counter needs room below the glyph.
        raisedGlyphKeys : Set Coordinate.Key
        raisedGlyphKeys =
            unloads
                |> List.map (unloadRouteDestination >> Coordinate.key)
                |> Set.fromList
                |> Set.union refineryBadgeKeys

        plannedFreightExitKeys : Set Coordinate.Key
        plannedFreightExitKeys =
            saved.freightUnloads
                |> List.map (.destination >> Coordinate.key)
                |> Set.fromList

        movingPositions : List { unitId : UnitId, position : Point }
        movingPositions =
            TurnPlayback.movingPositions animation

        selected : Maybe Coordinate
        selected =
            args.selected

        terrain : Svg Msg
        terrain =
            interactionTerrain args.map args.visibleTiles selected boardInteraction

        terrainFilter : Coordinate -> String
        terrainFilter =
            boardTileFilter visiblePositions (isChoosingDestination boardInteraction) reachablePositions selected

        crateView : Supply.GroundCrate -> Svg Msg
        crateView crate =
            SvgLazy.lazy3 boardCrate
                (terrainFilter crate.position)
                (Set.member (Coordinate.key crate.position) visiblePositions)
                crate

        readyFactories : List Coordinate
        readyFactories =
            case args.presentation of
                Viewing view ->
                    view.readyFactories

                _ ->
                    []

        factoryBadge : Coordinate -> Svg Msg
        factoryBadge position =
            at position
                [ StyledSvg.toUnstyled BattlefieldBadge.factoryReady
                ]

        factoryHighlights : List (Svg Msg)
        factoryHighlights =
            case args.presentation of
                Viewing view ->
                    factoryDiscoveryHighlights view.discoveryFactories

                _ ->
                    []

        deploymentAvailable : Coordinate -> Bool
        deploymentAvailable position =
            List.member position readyFactories

        refineryBadgeKey : Building -> Maybe Coordinate.Key
        refineryBadgeKey building =
            case ( building.kind, building.stock ) of
                ( BuildingKind.Refinery, Just _ ) ->
                    Just (Coordinate.key building.position)

                _ ->
                    Nothing

        refineryBadgeKeys : Set Coordinate.Key
        refineryBadgeKeys =
            Set.fromList (List.filterMap refineryBadgeKey args.buildings)

        badgeLayout : Coordinate -> BattlefieldBadge.Layout
        badgeLayout position =
            if deploymentAvailable position then
                BattlefieldBadge.BesideFactoryBadge

            else if Set.member (Coordinate.key position) refineryBadgeKeys then
                BattlefieldBadge.BesideRefineryBadge

            else
                BattlefieldBadge.NoBuildingBadge

        depotView : Building -> Svg Msg
        depotView depot =
            SvgLazy.lazy3 boardDepot
                (terrainFilter depot.position)
                (deploymentAvailable depot.position)
                depot

        -- Direction choices cover the map beneath the stock graphics.
        stockInteraction : Coordinate -> List (Svg.Attribute Msg)
        stockInteraction position =
            case rotationPreview of
                Just _ ->
                    [ SA.pointerEvents "none"
                    , Aria.svgRole Aria.Image
                    ]

                Nothing ->
                    [ SA.class "fightlines-depot-stock-target"
                    , HA.attribute "tabindex" "0"
                    , Aria.svgRole Aria.Button
                    , Ev.onMouseOver (MouseOverDepot position)
                    , Ev.on "focus"
                        (Decode.succeed (FocusedBoardTile position))
                    , Ev.on "blur" (Decode.succeed TargetPreviewLeft)
                    , onClickWithDetail (ClickedDepotStock position)
                    , onMapActivationKeyDown
                        { pressedEnter = PressedEnterOnDepotStock position
                        , pressedSpace = PressedSpaceOnDepotStock position
                        }
                    ]

        depotStockView : Building -> Maybe (Svg Msg)
        depotStockView depot =
            let
                stockView : Supply.Stock -> Svg Msg
                stockView stock =
                    let
                        target : DepotStock.Bounds
                        target =
                            DepotStock.bounds depot.kind

                        label : String
                        label =
                            DepotStock.label depot stock

                        stockAttributes : List (Svg.Attribute Msg)
                        stockAttributes =
                            [ SA.x target.x
                            , SA.y target.y
                            , SA.width target.width
                            , SA.height target.height
                            , SA.fill "transparent"
                            , Aria.svgLabel label
                            ]

                        interactionAttributes : List (Svg.Attribute Msg)
                        interactionAttributes =
                            stockInteraction depot.position
                    in
                    at depot.position
                        [ DepotStock.toSvg depot.kind stock
                            |> StyledSvg.toUnstyled
                        , Svg.rect
                            (stockAttributes ++ interactionAttributes)
                            [ Svg.title [] [ Svg.text label ]
                            ]
                        ]
            in
            Maybe.map stockView depot.stock

        previewedUnit : Unit -> Unit
        previewedUnit unit =
            let
                savedFacing : Unit
                savedFacing =
                    plannedStationaryFacing facingOrders unit
                        |> Maybe.map (\facing -> Unit.faceDirection (Just facing.direction) unit)
                        |> Maybe.withDefault unit
            in
            case rotationPreview of
                Just rotation ->
                    if rotation.unitId == unit.id then
                        Unit.faceDirection (Just rotation.direction) unit

                    else
                        savedFacing

                Nothing ->
                    savedFacing

        unitTransform : Unit -> Coordinate -> String
        unitTransform unit position =
            case
                ListUtil.find
                    (\moving -> moving.unitId == unit.id)
                    movingPositions
            of
                Just moving ->
                    "translate("
                        ++ String.fromFloat (moving.position.x * 16)
                        ++ " "
                        ++ String.fromFloat (moving.position.y * 16)
                        ++ ")"

                Nothing ->
                    "translate("
                        ++ String.fromInt (position.x * 16)
                        ++ " "
                        ++ String.fromInt (position.y * 16)
                        ++ ")"

        facingCue :
            CombatFacingView.Timing
            -> Unit
            -> CombatFacing
            -> Coordinate
            -> CombatFacingView.Cue
        facingCue timing unit facing position =
            let
                opacity : Float
                opacity =
                    case timing of
                        CombatFacingView.PreviousTurn ->
                            0.65

                        CombatFacingView.Planned ->
                            1

                        CombatFacingView.Resolving ->
                            TurnPlayback.unitOpacity animation unit.id
            in
            { unitId = unit.id
            , player = unit.playerNumber
            , facing = facing
            , timing = timing
            , transform = unitTransform unit position
            , opacity = opacity
            }

        recordedFacingCue :
            CombatFacingView.Timing
            -> Maybe CombatFacing
            -> Unit
            -> Maybe CombatFacingView.Cue
        recordedFacingCue timing facing unit =
            Maybe.map2 (facingCue timing unit)
                facing
                (Unit.mapPosition unit)

        plannedFacingCue :
            Unit
            -> PlannedOrder.Action
            -> Maybe CombatFacingView.Cue
        plannedFacingCue unit action =
            let
                cue : CombatFacing -> Coordinate -> CombatFacingView.Cue
                cue =
                    facingCue CombatFacingView.Planned unit
            in
            case action of
                PlannedOrder.AttackMove attack ->
                    let
                        directions : List Direction
                        directions =
                            CombatFacing.openingDirections
                                attack.move.path
                                attack.direction
                    in
                    List.head attack.move.path
                        |> Maybe.map
                            (cue { attackMove = True, directions = directions })

                PlannedOrder.StandGround facing ->
                    if List.member unit.kind [ UnitKind.Infantry, UnitKind.Tank ] then
                        Just
                            (cue
                                { attackMove = False, directions = [ facing.direction ] }
                                facing.position
                            )

                    else
                        Nothing

                _ ->
                    Nothing

        combatFacingCue : Unit -> Maybe CombatFacingView.Cue
        combatFacingCue unit =
            let
                choosingFacing : Bool
                choosingFacing =
                    Maybe.map .unitId rotationPreview == Just unit.id

                hideFacing : Bool
                hideFacing =
                    Unit.isDying unit || choosingFacing
            in
            if hideFacing then
                Nothing

            else
                case animation of
                    Just playing ->
                        recordedFacingCue
                            CombatFacingView.Resolving
                            (TurnPlayback.combatFacing playing unit)
                            unit

                    Nothing ->
                        case ListUtil.find (\order -> order.unitId == unit.id) facingOrders of
                            Just order ->
                                plannedFacingCue unit order.action

                            Nothing ->
                                recordedFacingCue
                                    CombatFacingView.PreviousTurn
                                    unit.combatFacing
                                    unit

        units : List Unit
        units =
            args.units ++ deployedUnits

        unitsWithFacing : List ( Unit, Maybe CombatFacingView.Cue )
        unitsWithFacing =
            List.map (\unit -> ( unit, combatFacingCue unit )) units

        combatFacingLayers : { wash : Svg Msg, edges : Svg Msg }
        combatFacingLayers =
            List.filterMap Tuple.second unitsWithFacing
                |> CombatFacingView.layers args.combatFacingStyle

        facingView : ( Unit, Maybe CombatFacingView.Cue ) -> Maybe (Svg Msg)
        facingView ( unit, cue ) =
            let
                savedPosition : Maybe Coordinate
                savedPosition =
                    case plannedStationaryFacing facingOrders unit of
                        Just facing ->
                            Just facing.position

                        Nothing ->
                            Unit.mapPosition unit

                markerPosition : Maybe Coordinate
                markerPosition =
                    case rotationPreview of
                        Just rotation ->
                            if rotation.unitId == unit.id then
                                Just rotation.position

                            else
                                savedPosition

                        Nothing ->
                            savedPosition

                facingClass : String
                facingClass =
                    if Maybe.map .unitId rotationPreview == Just unit.id then
                        "fightlines-rotation-preview"

                    else
                        ""

                markerAt : Coordinate -> Svg Msg
                markerAt position =
                    Svg.g
                        [ SA.transform (unitTransform unit position)
                        , SA.opacity (String.fromFloat (TurnPlayback.unitOpacity animation unit.id))
                        , SA.class facingClass
                        , SA.pointerEvents "none"
                        ]
                        [ UnitFacing.toSvg (selected == Just position) (previewedUnit unit)
                            |> StyledSvg.toUnstyled
                        ]

                showFacing : Bool
                showFacing =
                    List.member unit.id args.facingUnits
                        && not (Unit.isDying unit)
                        && (cue == Nothing)
            in
            if showFacing then
                markerPosition |> Maybe.map markerAt

            else
                Nothing

        facingOverlay : List (Svg Msg)
        facingOverlay =
            List.filterMap facingView unitsWithFacing

        spotlightOverlay : List (Svg Msg)
        spotlightOverlay =
            animation
                |> Maybe.andThen TurnPlayback.spotlight
                |> Maybe.map (spotlightView >> List.singleton)
                |> Maybe.withDefault []

        spotlightView : List Coordinate -> Svg Msg
        spotlightView positions =
            if
                (animation
                    |> Maybe.andThen TurnPlayback.panels
                    |> Maybe.map .mapView
                )
                    == Just TurnPlayback.SeeingMap
            then
                CombatEffects.mapPeek args.map positions

            else
                CombatEffects.spotlight args.map positions

        lossSpotlight : TurnPlayback.Loss -> List (Svg Msg)
        lossSpotlight loss =
            [ UnitDeath.spotlight args.map args.units loss
                |> StyledSvg.toUnstyled
            ]

        lossOverlay : List (Svg Msg)
        lossOverlay =
            case args.presentation of
                Playing view ->
                    view.loss
                        |> Maybe.map lossSpotlight
                        |> Maybe.withDefault []

                Viewing _ ->
                    []

                Reviewing review ->
                    review.playback
                        |> Maybe.andThen .loss
                        |> Maybe.map lossSpotlight
                        |> Maybe.withDefault []

        unitView : ( Unit, Maybe CombatFacingView.Cue ) -> Maybe (Svg Msg)
        unitView ( unit, cue ) =
            let
                aboardThisTruck : Unit -> Bool
                aboardThisTruck passenger =
                    Unit.carrierId passenger == Just unit.id

                passengerCount : Int
                passengerCount =
                    if unit.kind == UnitKind.Truck then
                        List.length (List.filter aboardThisTruck units)

                    else
                        0

                armyStyle : Maybe ArmyStyle
                armyStyle =
                    case args.armyStyle of
                        Just army ->
                            if unit.playerNumber == army.player then
                                Just army.style

                            else
                                Nothing

                        Nothing ->
                            Nothing

                atPosition : Coordinate -> Svg Msg
                atPosition position =
                    let
                        facingLabel : String
                        facingLabel =
                            cue
                                |> Maybe.map CombatFacingView.label
                                |> Maybe.withDefault ""
                    in
                    Svg.g
                        [ SA.opacity (String.fromFloat (TurnPlayback.unitOpacity animation unit.id))
                        , SA.transform (unitTransform unit position)
                        ]
                        [ SvgLazy.lazy8 boardUnit
                            unit
                            (previewedUnit unit).spriteFacing
                            facingLabel
                            (List.member unit.id orderedUnits)
                            passengerCount
                            (AnimationFrame.unitColumn args.frame unit.id)
                            armyStyle
                            (badgeLayout position)
                        ]
            in
            Maybe.map atPosition (Unit.mapPosition unit)

        pathPoint : Coordinate -> String
        pathPoint position =
            String.fromInt (position.x * 16 + 8)
                ++ ","
                ++ String.fromInt (position.y * 16 + 8)

        pathPoints : List Coordinate -> String
        pathPoints path =
            path
                |> List.map pathPoint
                |> String.join " "

        unloadRoute : UnloadRoute -> Svg Msg
        unloadRoute route =
            let
                destination : Coordinate
                destination =
                    unloadRouteDestination route

                isSelected : Bool
                isSelected =
                    args.selectedUnitId == Just route.unitId

                emphasizeWithLargerDiamond : Bool
                emphasizeWithLargerDiamond =
                    isSelected
                        && not (Set.member (Coordinate.key destination) plannedFreightExitKeys)

                markerPoints : String
                markerPoints =
                    if Set.member (Coordinate.key destination) refineryBadgeKeys then
                        "11.5,5 14.5,8 11.5,11 8.5,8"

                    else if emphasizeWithLargerDiamond then
                        "8,3 13,8 8,13 3,8"

                    else
                        "8,5 11,8 8,11 5,8"

                markerFill : String
                markerFill =
                    if isSelected then
                        S.yellow5Str

                    else
                        S.nightwood2Str

                markerStroke : String
                markerStroke =
                    if isSelected then
                        S.gray5Str

                    else
                        S.yellow5Str

                selectionOutline : List (Svg Msg)
                selectionOutline =
                    if isSelected then
                        [ Svg.rect
                            [ SA.x "1.5"
                            , SA.y "1.5"
                            , SA.width "13"
                            , SA.height "13"
                            , SA.fill "none"
                            , SA.stroke S.gray5Str
                            , SA.strokeWidth "1"
                            ]
                            []
                        ]

                    else
                        []

                marker : Svg Msg
                marker =
                    Svg.polygon
                        [ SA.points markerPoints
                        , SA.fill markerFill
                        , SA.stroke markerStroke
                        , SA.strokeWidth "1.25"
                        ]
                        []

                markerChildren : List (Svg Msg)
                markerChildren =
                    selectionOutline ++ [ marker ]
            in
            Svg.g
                []
                [ Svg.polyline
                    [ SA.points (pathPoints [ route.origin, destination ])
                    , SA.fill "none"
                    , SA.stroke S.yellow5Str
                    , SA.strokeWidth "1.25"
                    ]
                    []
                , at destination markerChildren
                ]

        unloadOverlay : Svg Msg
        unloadOverlay =
            Svg.g
                [ SA.pointerEvents "none"
                , Aria.svgHidden True
                , HA.attribute "data-planned-unloads" (String.fromInt (List.length unloads))
                ]
                (List.map unloadRoute unloads)

        dimensions : Size
        dimensions =
            Map.toSize args.map

        facingCoverage : List (Svg Msg)
        facingCoverage =
            savedCoverage dimensions args.units facingOrders
                ++ directionCoverage dimensions boardInteraction

        targetPreview : List (Svg Msg)
        targetPreview =
            case boardInteraction of
                ChoosingIndirectTarget target ->
                    target.preview
                        |> Maybe.map (\position -> [ at position [ TargetSight.toSvg TargetSight.Preview ] ])
                        |> Maybe.withDefault []

                _ ->
                    []

        indirectFireOverlay : Svg Msg
        indirectFireOverlay =
            let
                targetMarker : PlannedOrder -> Maybe ( String, Svg Msg )
                targetMarker order =
                    case order.action of
                        PlannedOrder.IndirectFire fire ->
                            let
                                sightState : TargetSight.State
                                sightState =
                                    if args.selectedUnitId == Just order.unitId then
                                        TargetSight.Saved

                                    else
                                        TargetSight.SavedInactive
                            in
                            Just
                                ( UnitId.toString order.unitId ++ ":" ++ String.fromInt fire.target.x ++ "," ++ String.fromInt fire.target.y
                                , at fire.target [ TargetSight.toSvg sightState ]
                                )

                        _ ->
                            Nothing
            in
            SvgKeyed.node "g"
                [ Aria.svgHidden True
                , SA.pointerEvents "none"
                ]
                (List.filterMap targetMarker paths)

        playbackImpacts : TurnPlayback.Playback -> Svg Msg
        playbackImpacts playing =
            CombatEffects.impacts (TurnPlayback.visibleIndirectImpacts playing ++ playing.current.sabotages) args.units (TurnPlayback.visibleShots playing)

        shotOverlay : Svg Msg
        shotOverlay =
            animation
                |> Maybe.map playbackImpacts
                |> Maybe.withDefault (Svg.text "")

        collisionOverlay : Svg Msg
        collisionOverlay =
            animation
                |> Maybe.map (TurnPlayback.visibleCollisions >> CombatEffects.collisions)
                |> Maybe.withDefault (Svg.text "")

        rotationOverlay : List (Svg Msg)
        rotationOverlay =
            case rotationPreview of
                Just rotation ->
                    [ directionChoices rotation.purpose args.map rotation.position rotation.direction
                        |> Svg.map RotationChoicesMsg
                    ]

                Nothing ->
                    []

        directionChoices : DirectionPurpose -> Map -> Coordinate -> Direction -> Svg RotationChoices.Msg
        directionChoices purpose =
            case purpose of
                AttackMoveFacing path ->
                    RotationChoices.attackToSvg path

                _ ->
                    RotationChoices.ambushToSvg

        selection : List (Svg Msg)
        selection =
            selected
                |> Maybe.map selectionMarker
                |> Maybe.map List.singleton
                |> Maybe.withDefault []

        recordedOrders : Svg Msg
        recordedOrders =
            case args.presentation of
                Reviewing review ->
                    ReplayOrders.toSvg args.selectedUnitId review.orders

                _ ->
                    Svg.text ""
    in
    Svg.svg
        [ SA.viewBox
            ("0 0 "
                ++ String.fromInt (args.map.width * 16)
                ++ " "
                ++ String.fromInt (args.map.height * 16)
            )
        , SA.width "100%"
        , HA.style "display" "block"
        , SA.class BattlefieldBadge.clockClass
        , Aria.svgRole Aria.Group
        , Aria.svgLabel "battlefield"
        , Ev.on "mouseleave" (Decode.succeed TargetPreviewLeft)
        ]
        (List.concat
            [ [ orderedUnitFilter, terrain, combatFacingLayers.wash ]
            , [ interactionTileTargets args.map boardInteraction ]
            , List.map depotView args.buildings
            , List.map crateView args.supplyCrates
            , [ SvgLazy.lazy2 fogShading args.map args.visibleTiles
              , interactionMovement args.map paths boardInteraction
              ]
            , [ combatFacingLayers.edges ]
            , List.filterMap unitView unitsWithFacing
            , facingCoverage
            , [ unloadOverlay ]
            , List.map (plannedFreightUnloadMarker raisedGlyphKeys) saved.freightUnloads
            , List.map factoryDeploymentOverlay saved.factoryDeployments
            , previewFreightUnloads raisedGlyphKeys boardInteraction
            , [ shotOverlay ]
            , [ recordedOrders ]
            , selection
            , rotationOverlay
            , facingOverlay
            , List.filterMap depotStockView args.buildings
            , factoryHighlights
            , List.map factoryBadge readyFactories
            , [ indirectFireOverlay ]
            , targetPreview
            , [ collisionOverlay ]
            , spotlightOverlay
            , lossOverlay
            ]
        )


factoryDiscoveryHighlights : List Coordinate -> List (Svg msg)
factoryDiscoveryHighlights positions =
    let
        outline : Coordinate -> Svg msg
        outline position =
            at position
                [ Svg.rect
                    [ HA.attribute "data-factory-discovery" ""
                    , SA.x "0.7"
                    , SA.y "0.7"
                    , SA.width "14.6"
                    , SA.height "14.6"
                    , SA.fill "none"
                    , SA.stroke S.yellow5Str
                    , SA.strokeWidth "1.1"
                    ]
                    []
                ]
    in
    if List.isEmpty positions then
        []

    else
        [ Svg.g
            [ SA.class BattlefieldBadge.factoryDiscoveryClass
            , SA.pointerEvents "none"
            , Aria.svgHidden True
            ]
            (List.map outline positions)
        ]


{-| Map.positions allocates coordinates each view; compare their components at lazy boundaries.
-}
boardTileTarget : String -> Bool -> Int -> Int -> Svg Msg
boardTileTarget destinationAction reachable x y =
    let
        position : Coordinate
        position =
            { x = x, y = y }

        baseAttributes : List (Svg.Attribute Msg)
        baseAttributes =
            [ SA.width "16"
            , SA.height "16"
            , SA.fill "transparent"
            , SA.stroke S.nightwood2Str
            , SA.strokeOpacity "0.22"
            , SA.strokeWidth "0.25"
            , Ev.onMouseOver (MouseOverTile position)
            , Ev.on "focus" (Decode.succeed (FocusedBoardTile position))
            , Ev.on "blur" (Decode.succeed TargetPreviewLeft)
            , onClickWithDetail (ClickedTile position)
            ]

        movementAttributes : List (Svg.Attribute Msg)
        movementAttributes =
            if reachable then
                [ SA.id (tileHtmlId position)
                , HA.attribute "tabindex" "0"
                , Aria.svgRole Aria.Button
                , Aria.svgLabel
                    (destinationAction
                        ++ " ("
                        ++ String.fromInt position.x
                        ++ ", "
                        ++ String.fromInt position.y
                        ++ ")"
                    )
                , onMapActivationKeyDown
                    { pressedEnter = PressedEnterOnTile position
                    , pressedSpace = PressedSpaceOnTile position
                    }
                ]

            else
                []
    in
    at position
        [ Svg.rect
            (baseAttributes ++ movementAttributes)
            []
        ]


boardCrate : String -> Bool -> Supply.GroundCrate -> Svg Msg
boardCrate filter visible crate =
    let
        label : String
        label =
            if visible then
                Supply.cargoLabel crate.stock.kind

            else
                Supply.cargoLabel crate.stock.kind ++ " · last seen"
    in
    at crate.position
        [ Svg.g
            [ HA.style "filter" filter ]
            [ SupplyCrate.toSvg crate.stock.kind ]
        , Svg.rect
            [ SA.width "16"
            , SA.height "16"
            , SA.fill "transparent"
            , HA.attribute "tabindex" "0"
            , Aria.svgRole Aria.Button
            , Aria.svgLabel label
            , Ev.onMouseOver (MouseOverTile crate.position)
            , Ev.on "focus" (Decode.succeed (FocusedBoardTile crate.position))
            , Ev.on "blur" (Decode.succeed TargetPreviewLeft)
            , onClickWithDetail (ClickedTile crate.position)
            , onMapActivationKeyDown
                { pressedEnter = PressedEnterOnTile crate.position
                , pressedSpace = PressedSpaceOnTile crate.position
                }
            ]
            []
        ]


tileHtmlId : Coordinate -> String
tileHtmlId position =
    "battlefield-tile-" ++ String.fromInt position.x ++ "-" ++ String.fromInt position.y


buildingHtmlId : Coordinate -> String
buildingHtmlId position =
    "building-" ++ tileHtmlId position


unitHtmlId : UnitId -> String
unitHtmlId id =
    "battlefield-unit-" ++ UnitId.toString id


boardDepot : String -> Bool -> Building -> Svg Msg
boardDepot filter deploymentAvailable depot =
    let
        label : String
        label =
            if deploymentAvailable then
                Building.label depot ++ ", deployment available"

            else
                Building.label depot
    in
    at depot.position
        [ Svg.image
            [ SA.width "16"
            , SA.height "16"
            , SA.xlinkHref (Building.image depot)
            , HA.style "filter" filter
            , SA.pointerEvents "none"
            , Aria.svgHidden True
            ]
            []
        , Svg.rect
            [ SA.id (buildingHtmlId depot.position)
            , SA.width "16"
            , SA.height "16"
            , SA.fill "transparent"
            , HA.attribute "tabindex" "0"
            , Aria.svgRole Aria.Button
            , Aria.svgLabel label
            , Ev.onMouseOver (MouseOverDepot depot.position)
            , Ev.on "focus" (Decode.succeed (FocusedBoardTile depot.position))
            , Ev.on "blur" (Decode.succeed TargetPreviewLeft)
            , onClickWithDetail (ClickedDepot depot.position)
            , onMapActivationKeyDown
                { pressedEnter = PressedEnterOnDepot depot.position
                , pressedSpace = PressedSpaceOnDepot depot.position
                }
            ]
            [ Svg.title
                []
                [ Svg.text label
                ]
            ]
        ]


orderedUnitFilterId : String
orderedUnitFilterId =
    "battlefield-ordered-unit"


{-| WebKit can ignore CSS brightness on SVG groups. Scale RGB in sRGB
and preserve alpha to darken the sprite without changing its silhouette.
-}
orderedUnitFilter : Svg Msg
orderedUnitFilter =
    Svg.defs []
        [ Svg.filter
            [ SA.id orderedUnitFilterId
            , SA.colorInterpolationFilters "sRGB"
            ]
            [ Svg.feColorMatrix
                [ SA.type_ "matrix"
                , SA.values "0.6 0 0 0 0  0 0.6 0 0 0  0 0 0.6 0 0  0 0 0 1 0"
                ]
                []
            ]
        ]


boardUnit :
    Unit
    -> SpriteFacing
    -> String
    -> Bool
    -> Int
    -> Int
    -> Maybe ArmyStyle
    -> BattlefieldBadge.Layout
    -> Svg Msg
boardUnit unit facing combatFacingLabel ordered passengerCount column armyStyle layout =
    let
        freightCount : Int
        freightCount =
            if unit.kind == UnitKind.Truck then
                Unit.freightCount unit

            else
                0

        cargoCount : Int
        cargoCount =
            passengerCount + freightCount

        freight : List Supply.CargoStock
        freight =
            unit.resources
                |> Maybe.map .supplyCargo
                |> Maybe.withDefault []

        cargoLabel : String
        cargoLabel =
            if cargoCount > 0 then
                Unit.label unit
                    ++ ", cargo: "
                    ++ String.fromInt cargoCount
                    ++ " / "
                    ++ String.fromInt unit.cargoCapacity
                    ++ ", passengers: "
                    ++ String.fromInt passengerCount
                    ++ ", freight: "
                    ++ String.fromInt freightCount

            else
                Unit.label unit

        warningLabel : String
        warningLabel =
            UnitWarnings.label unit

        accessibleLabel : String
        accessibleLabel =
            [ cargoLabel, warningLabel, combatFacingLabel ]
                |> List.filter (not << String.isEmpty)
                |> String.join ", "

        spriteFilter : List (Svg.Attribute Msg)
        spriteFilter =
            if ordered then
                [ SA.filter ("url(#" ++ orderedUnitFilterId ++ ")") ]

            else
                []

        artwork : List (Svg Msg)
        artwork =
            if Unit.isDying unit then
                [ UnitDeath.toSvg armyStyle column unit
                    |> StyledSvg.toUnstyled
                ]

            else
                [ Svg.g
                    spriteFilter
                    [ unit
                        |> Unit.setSpriteFacing facing
                        |> UnitSprite.battlefieldToSvg armyStyle column
                        |> StyledSvg.toUnstyled
                    ]
                , UnitCargo.toSvg passengerCount
                    |> StyledSvg.toUnstyled
                , UnitCargo.freightToSvg layout passengerCount freight
                    |> StyledSvg.toUnstyled
                , UnitWarnings.toSvg layout unit
                    |> StyledSvg.toUnstyled
                ]

        hitTarget : Svg Msg
        hitTarget =
            Svg.rect
                [ SA.id (unitHtmlId unit.id)
                , SA.width "16"
                , SA.height "16"
                , SA.fill "transparent"
                , HA.attribute "tabindex" "0"
                , Aria.svgRole Aria.Button
                , Aria.svgLabel accessibleLabel
                , Ev.onMouseOver (MouseOverUnit unit.id)
                , Ev.on "focus" (Decode.succeed (FocusedBoardUnit unit.id))
                , Ev.on "blur" (Decode.succeed TargetPreviewLeft)
                , onClickWithDetail (ClickedUnit unit.id)
                , onMapActivationKeyDown
                    { pressedEnter = PressedEnterOnUnit unit.id
                    , pressedSpace = PressedSpaceOnUnit unit.id
                    }
                ]
                [ Svg.title
                    []
                    [ Svg.text accessibleLabel
                    ]
                ]

        children : List (Svg Msg)
        children =
            artwork ++ [ hitTarget ]
    in
    Svg.g [] children


boardTerrainTile : Map -> Bool -> Int -> Int -> Svg Msg
boardTerrainTile map visible x y =
    let
        position : Coordinate
        position =
            { x = x, y = y }

        fogAttributes : List (Svg.Attribute Msg)
        fogAttributes =
            if visible then
                []

            else
                [ HA.attribute "data-fog" "unseen"
                ]
    in
    Svg.g
        (SA.pointerEvents "none" :: fogAttributes)
        [ at position
            [ SvgLazy.lazy2 terrainArtwork map position
            ]
        ]


indirectTargets : Map -> Coordinate -> Int -> List Coordinate
indirectTargets map origin range =
    Map.positions map |> List.filter (Coordinate.inRange origin range)


boardTileFilter : Set Coordinate.Key -> Bool -> Set Coordinate.Key -> Maybe Coordinate -> Coordinate -> String
boardTileFilter visiblePositions choosingDestination reachablePositions selected position =
    boardTileAppearance visiblePositions choosingDestination reachablePositions selected position
        |> terrainAppearanceFilter


boardTileAppearance :
    Set Coordinate.Key
    -> Bool
    -> Set Coordinate.Key
    -> Maybe Coordinate
    -> Coordinate
    -> TerrainAppearance
boardTileAppearance visiblePositions choosingDestination reachablePositions selected position =
    let
        unavailable : Bool
        unavailable =
            choosingDestination
                && not (Set.member (Coordinate.key position) reachablePositions)
                && (selected /= Just position)
    in
    case ( Set.member (Coordinate.key position) visiblePositions, unavailable ) of
        ( True, False ) ->
            ClearTerrain

        ( False, False ) ->
            FoggedTerrain

        ( True, True ) ->
            DimmedTerrain

        ( False, True ) ->
            FoggedDimmedTerrain


terrainAppearanceFilter : TerrainAppearance -> String
terrainAppearanceFilter appearance =
    case appearance of
        ClearTerrain ->
            "none"

        FoggedTerrain ->
            "saturate(0.18)"

        DimmedTerrain ->
            "brightness(0.6)"

        FoggedDimmedTerrain ->
            "saturate(0.18) brightness(0.6)"


{-| Unwrap interaction and selection before lazy boundaries. The input records
may be freshly assembled by a page; their lists and coordinates remain persistent.
-}
interactionTerrain : Map -> List Coordinate -> Maybe Coordinate -> Interaction -> Svg Msg
interactionTerrain map visibleTiles selected boardInteraction =
    case boardInteraction of
        ChoosingDestination destination ->
            case selected of
                Just position ->
                    SvgLazy.lazy4 selectedMovementTerrain map visibleTiles destination.options position

                Nothing ->
                    SvgLazy.lazy3 unselectedMovementTerrain map visibleTiles destination.options

        ChoosingIndirectTarget target ->
            case selected of
                Just position ->
                    SvgLazy.lazy5 selectedIndirectTerrain map visibleTiles target.origin target.range position

                Nothing ->
                    SvgLazy.lazy4 unselectedIndirectTerrain map visibleTiles target.origin target.range

        _ ->
            SvgLazy.lazy2 inspectionTerrain map visibleTiles


inspectionTerrain : Map -> List Coordinate -> Svg Msg
inspectionTerrain map visibleTiles =
    terrainLayer map visibleTiles [] False Nothing


selectedMovementTerrain : Map -> List Coordinate -> List Movement.Option -> Coordinate -> Svg Msg
selectedMovementTerrain map visibleTiles options selected =
    terrainLayer map visibleTiles (List.map .destination options) True (Just selected)


unselectedMovementTerrain : Map -> List Coordinate -> List Movement.Option -> Svg Msg
unselectedMovementTerrain map visibleTiles options =
    terrainLayer map visibleTiles (List.map .destination options) True Nothing


selectedIndirectTerrain : Map -> List Coordinate -> Coordinate -> Int -> Coordinate -> Svg Msg
selectedIndirectTerrain map visibleTiles origin range selected =
    terrainLayer map visibleTiles (indirectTargets map origin range) True (Just selected)


unselectedIndirectTerrain : Map -> List Coordinate -> Coordinate -> Int -> Svg Msg
unselectedIndirectTerrain map visibleTiles origin range =
    terrainLayer map visibleTiles (indirectTargets map origin range) True Nothing


{-| Destination shading changes independently of terrain artwork. Keep the
artwork's lazy boundary and parent groups stable across movement, unload dialogs,
and exit selection so these transitions never recreate terrain tiles.
-}
terrainLayer : Map -> List Coordinate -> List Coordinate -> Bool -> Maybe Coordinate -> Svg Msg
terrainLayer map visibleTiles reachable choosingDestination selected =
    Svg.g
        []
        [ SvgLazy.lazy2 terrainArtworkLayer map visibleTiles
        , destinationDimming map reachable choosingDestination selected
        ]


terrainArtworkLayer : Map -> List Coordinate -> Svg Msg
terrainArtworkLayer map visibleTiles =
    let
        visiblePositions : Set Coordinate.Key
        visiblePositions =
            Set.fromList (List.map Coordinate.key visibleTiles)

        groupTile : Coordinate -> TerrainGroups -> TerrainGroups
        groupTile position accumulated =
            if Set.member (Coordinate.key position) visiblePositions then
                { accumulated | clear = position :: accumulated.clear }

            else
                { accumulated | fogged = position :: accumulated.fogged }

        groups : TerrainGroups
        groups =
            List.foldl groupTile
                { clear = []
                , fogged = []
                }
                (Map.positions map)

        terrainGroup : TerrainAppearance -> List Coordinate -> Svg Msg
        terrainGroup appearance positions =
            let
                terrainTile : Coordinate -> ( String, Svg Msg )
                terrainTile position =
                    ( String.fromInt position.x ++ "," ++ String.fromInt position.y
                    , SvgLazy.lazy4 boardTerrainTile map (Set.member (Coordinate.key position) visiblePositions) position.x position.y
                    )
            in
            SvgKeyed.node "g"
                [ HA.style "filter" (terrainAppearanceFilter appearance) ]
                (List.map terrainTile (List.reverse positions))
    in
    Svg.g
        []
        [ terrainGroup ClearTerrain groups.clear
        , terrainGroup FoggedTerrain groups.fogged
        ]


{-| Draw fog darkness directly so visibility does not depend on CSS filters.
Keep it above terrain and static objects, below units, routes, and highlights.
Cut visible tiles out of one board rectangle instead of building every unseen
tile. The server supplies unique, in-bounds visibility coordinates.
-}
fogShading : Map -> List Coordinate -> Svg Msg
fogShading map visibleTiles =
    let
        shadingPath : String
        shadingPath =
            if List.length visibleTiles == (map.width * map.height) then
                ""

            else
                mapOutlinePath map
                    ++ (visibleTiles |> List.map (Coordinate.key >> tileSquarePath) |> String.concat)
    in
    Svg.path
        [ SA.d shadingPath
        , SA.fill S.blackStr
        , SA.fillOpacity "0.42"
        , SA.fillRule "evenodd"
        , SA.pointerEvents "none"
        , Aria.svgHidden True
        ]
        []


mapOutlinePath : Map -> String
mapOutlinePath map =
    "M0 0h"
        ++ String.fromInt (map.width * 16)
        ++ "v"
        ++ String.fromInt (map.height * 16)
        ++ "H0z"


tileSquarePath : Coordinate.Key -> String
tileSquarePath ( x, y ) =
    "M"
        ++ String.fromInt (x * 16)
        ++ " "
        ++ String.fromInt (y * 16)
        ++ "h16v16h-16z"


{-| A black overlay at 40% opacity matches brightness(0.6). The even-odd path
cuts out reachable squares and the selected origin, including when the origin
is also a legal target. Keep this below routes, objects, and click targets.
-}
destinationDimming : Map -> List Coordinate -> Bool -> Maybe Coordinate -> Svg Msg
destinationDimming map reachable choosingDestination selected =
    let
        clearPositions : Set Coordinate.Key
        clearPositions =
            reachable
                |> List.map Coordinate.key
                |> Set.fromList
                |> Set.union (selected |> Maybe.map (Coordinate.key >> Set.singleton) |> Maybe.withDefault Set.empty)

        shadingPath : String
        shadingPath =
            if choosingDestination then
                mapOutlinePath map
                    ++ (clearPositions |> Set.toList |> List.map tileSquarePath |> String.concat)

            else
                ""
    in
    Svg.path
        [ SA.d shadingPath
        , SA.fill S.blackStr
        , SA.fillOpacity "0.4"
        , SA.fillRule "evenodd"
        , SA.pointerEvents "none"
        , Aria.svgHidden True
        ]
        []


{-| Keep neighboring-terrain artwork separate from fog and destination treatment.
The map contains public terrain only; shoreline rendering does not reveal units.
-}
terrainArtwork : Map -> Coordinate -> Svg Msg
terrainArtwork map position =
    TerrainTile.onMap map position
        |> StyledSvg.toUnstyled


interactionTileTargets : Map -> Interaction -> Svg Msg
interactionTileTargets map boardInteraction =
    case boardInteraction of
        ChoosingDestination destination ->
            SvgLazy.lazy3 movementTileTargets
                map
                destination.options
                (destinationActionLabel destination.purpose)

        ChoosingIndirectTarget target ->
            SvgLazy.lazy3 indirectTileTargets map target.origin target.range

        _ ->
            SvgLazy.lazy inspectionTileTargets map


inspectionTileTargets : Map -> Svg Msg
inspectionTileTargets map =
    tileTargets map [] "inspect"


destinationActionLabel : DestinationPurpose -> String
destinationActionLabel purpose =
    case purpose of
        MoveDestination ->
            "move to"

        AttackMoveDestination ->
            "attack move to"

        UnloadExit ->
            "unload at"

        FreightExit kind ->
            "unload " ++ Supply.cargoLabel kind ++ " at"

        FactoryDeploymentSquare ->
            "deploy at"


movementTileTargets : Map -> List Movement.Option -> String -> Svg Msg
movementTileTargets map options action =
    tileTargets map (List.map .destination options) action


indirectTileTargets : Map -> Coordinate -> Int -> Svg Msg
indirectTileTargets map origin range =
    tileTargets map (indirectTargets map origin range) "fire indirectly at"


tileTargets : Map -> List Coordinate -> String -> Svg Msg
tileTargets map reachable destinationAction =
    let
        reachablePositions : Set Coordinate.Key
        reachablePositions =
            Set.fromList (List.map Coordinate.key reachable)

        tileTarget : Coordinate -> Svg Msg
        tileTarget position =
            SvgLazy.lazy4 boardTileTarget destinationAction (Set.member (Coordinate.key position) reachablePositions) position.x position.y
    in
    Svg.g
        []
        (List.map tileTarget (Map.positions map))


interactionMovement : Map -> List PlannedOrder -> Interaction -> Svg Msg
interactionMovement map orders boardInteraction =
    case boardInteraction of
        ChoosingDestination destination ->
            let
                routePurpose : MovementRoute.Purpose
                routePurpose =
                    case destination.purpose of
                        AttackMoveDestination ->
                            MovementRoute.Attack

                        _ ->
                            MovementRoute.Travel
            in
            SvgLazy.lazy4 destinationMovement
                destination.options
                orders
                routePurpose
                destination.path

        ChoosingIndirectTarget target ->
            SvgLazy.lazy4 indirectMovement map target.origin target.range orders

        ChoosingDirection direction ->
            case direction.purpose of
                AttackMoveFacing path ->
                    SvgLazy.lazy3 attackDirectionMovement orders direction.direction path

                _ ->
                    SvgLazy.lazy savedMovement orders

        Inspecting ->
            SvgLazy.lazy savedMovement orders


factoryDeploymentOverlay : FactoryDeployment -> Svg Msg
factoryDeploymentOverlay deployment =
    let
        purpose : MovementRoute.Purpose
        purpose =
            deployment.attackDirection
                |> Maybe.map MovementRoute.DirectedAttack
                |> Maybe.withDefault MovementRoute.Travel

        route : List (Svg Msg)
        route =
            MovementRoute.planned purpose deployment.path

        outline : Coordinate -> Svg Msg
        outline position =
            at position
                [ Svg.rect
                    [ SA.x "0.8"
                    , SA.y "0.8"
                    , SA.width "14.4"
                    , SA.height "14.4"
                    , SA.fill "none"
                    , SA.stroke S.yellow5Str
                    , SA.strokeWidth "0.6"
                    , SA.strokeDasharray "1.5 1"
                    ]
                    []
                ]

        children : List (Svg Msg)
        children =
            case Unit.mapPosition deployment.unit of
                Just position ->
                    outline position :: route

                Nothing ->
                    route
    in
    Svg.g [ SA.pointerEvents "none", Aria.svgHidden True ] children


destinationMovement : List Movement.Option -> List PlannedOrder -> MovementRoute.Purpose -> List Coordinate -> Svg Msg
destinationMovement options orders purpose path =
    movementLayer (List.map .destination options) orders (MovementRoute.preview purpose path)


indirectMovement : Map -> Coordinate -> Int -> List PlannedOrder -> Svg Msg
indirectMovement map origin range orders =
    movementLayer (indirectTargets map origin range) orders []


attackDirectionMovement : List PlannedOrder -> Direction -> List Coordinate -> Svg Msg
attackDirectionMovement orders direction path =
    movementLayer [] orders (MovementRoute.preview (MovementRoute.DirectedAttack direction) path)


savedMovement : List PlannedOrder -> Svg Msg
savedMovement orders =
    movementLayer [] orders []


directionCoverage : Size -> Interaction -> List (Svg Msg)
directionCoverage dimensions boardInteraction =
    case boardInteraction of
        ChoosingDirection direction ->
            case direction.purpose of
                AmbushFacing rules ->
                    [ Ambush.coverage dimensions direction.position direction.direction rules ]

                StandGroundFacing ->
                    [ RotationChoices.facingHighlight direction.position direction.direction ]

                AttackMoveFacing _ ->
                    []

        _ ->
            []


movementLayer : List Coordinate -> List PlannedOrder -> List (Svg Msg) -> Svg Msg
movementLayer reachable paths preview =
    let
        reachableTile : Coordinate -> Svg Msg
        reachableTile position =
            at position
                [ Svg.rect
                    [ SA.x "1"
                    , SA.y "1"
                    , SA.width "14"
                    , SA.height "14"
                    , SA.fill S.yellow5Str
                    , SA.fillOpacity "0.12"
                    , SA.stroke S.yellow5Str
                    , SA.strokeOpacity "0.65"
                    , SA.strokeWidth "0.5"
                    ]
                    []
                ]

        plannedPath : PlannedOrder -> List (Svg Msg)
        plannedPath order =
            let
                purpose : MovementRoute.Purpose
                purpose =
                    case order.action of
                        PlannedOrder.AttackMove attack ->
                            MovementRoute.DirectedAttack attack.direction

                        _ ->
                            MovementRoute.Travel
            in
            MovementRoute.planned purpose (PlannedOrder.path order)

        overlay : Svg Msg
        overlay =
            let
                reachableSquares : List (Svg Msg)
                reachableSquares =
                    List.map reachableTile reachable

                plannedPaths : List (Svg Msg)
                plannedPaths =
                    List.concatMap plannedPath paths
            in
            Svg.g
                [ SA.pointerEvents "none"
                , Aria.svgHidden True
                ]
                (reachableSquares ++ plannedPaths ++ preview)
    in
    overlay


{-| Enter and Space activate a focused board object. Reserve Meta/Ctrl chords
for shortcuts on every platform, including the window's submit command.
-}
onMapActivationKeyDown : { pressedEnter : msg, pressedSpace : msg } -> Svg.Attribute msg
onMapActivationKeyDown messages =
    let
        shortcutModifier : Decode.Decoder Bool
        shortcutModifier =
            Decode.map2 (||)
                (Decode.field "metaKey" Decode.bool)
                (Decode.field "ctrlKey" Decode.bool)

        activateWithoutShortcut : Bool -> Decode.Decoder ( msg, Bool )
        activateWithoutShortcut shortcutModifierPressed =
            if shortcutModifierPressed then
                Decode.fail "shortcut chords do not activate board objects"

            else
                Decode.oneOf
                    [ HtmlEvent.enter ( messages.pressedEnter, True )
                    , HtmlEvent.key " " ( messages.pressedSpace, True )
                    ]
    in
    Ev.preventDefaultOn "keydown"
        (shortcutModifier |> Decode.andThen activateWithoutShortcut)


onClickWithDetail : ({ detail : Int } -> msg) -> Svg.Attribute msg
onClickWithDetail toMsg =
    Ev.on "click"
        (Decode.field "detail" Decode.int
            |> Decode.map (\detail -> toMsg { detail = detail })
        )


selectionMarker : Coordinate -> Svg Msg
selectionMarker position =
    at position
        [ Svg.rect
            [ SA.x "0.75"
            , SA.y "0.75"
            , SA.width "14.5"
            , SA.height "14.5"
            , SA.fill "none"
            , SA.stroke S.yellow5Str
            , SA.strokeOpacity "0.8"
            , SA.strokeWidth "0.5"
            , SA.pointerEvents "none"
            , Aria.svgHidden True
            ]
            []
        ]

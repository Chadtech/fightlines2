module View.Dialog exposing
    ( Dialog
    , announcement
    , article
    , atBottom
    , compactForm
    , footer
    , form
    , fullscreen
    , htmlId
    , make
    , map
    , onCancel
    , onOpened
    , openOnChange
    , priorityOverlay
    , reference
    , toHtml
    , wideWorkspace
    , withCaption
    , withCloseButton
    , withOverlay
    , workspace
    )

import Css
import Effect as E exposing (Eff)
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Html.Styled.Events as Ev
import Html.Styled.Keyed as Keyed
import Json.Decode as Decode
import OperatingSystem exposing (OperatingSystem)
import Ports.Js.To as ToJs
import ScreenSize
import Style as S
import Util.Html.Event as HtmlEvent
import View.Aria as Aria
import View.Button as Button
import View.CardHeader as CardHeader exposing (CardHeader)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type Dialog msg
    = Dialog
        { htmlId : String
        , title : String
        , caption : Maybe String
        , onClose : msg
        , onCancel : Maybe msg
        , onOpened : Maybe msg
        , body : List (Html msg)
        , placement : Placement
        , size : Size
        , priorityOverlay : Bool
        , showCloseButton : Bool
        , overlay : List (Html msg)
        }


type Placement
    = Centered
    | Bottom
    | Announcement
    | Reference
    | Article { widthRem : Float }
    | Workspace
    | WideWorkspace
    | Form FormDensity


type Size
    = Windowed
    | Fullscreen


type FormDensity
    = Regular
    | Compact



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


setPlacement : Placement -> Dialog msg -> Dialog msg
setPlacement placement (Dialog model) =
    Dialog { model | placement = placement }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


htmlId : Dialog msg -> String
htmlId (Dialog model) =
    model.htmlId


{-| Open the visible dialog when its identity changes across an update.
-}
openOnChange :
    (page -> Maybe (Dialog msg))
    -> page
    -> ( page, Eff msg )
    -> ( page, Eff msg )
openOnChange visibleDialog previous (( page, _ ) as result) =
    case visibleDialog page of
        Just activeDialog ->
            let
                activeHtmlId : String
                activeHtmlId =
                    htmlId activeDialog

                previousHtmlId : Maybe String
                previousHtmlId =
                    visibleDialog previous |> Maybe.map htmlId
            in
            if previousHtmlId == Just activeHtmlId then
                result

            else
                result
                    |> E.and
                        (E.toJs (ToJs.OpenDialog { htmlId = activeHtmlId }))

        Nothing ->
            result


footer : List (Html msg) -> Html msg
footer actions =
    H.div
        [ A.css
            [ S.row
            , S.justifyStart
            , S.flexWrap
            , S.g2
            , S.shrink0
            ]
        ]
        actions


make : String -> String -> msg -> List (Html msg) -> Dialog msg
make dialogHtmlId title closed body =
    Dialog
        { htmlId = dialogHtmlId
        , title = title
        , caption = Nothing
        , onClose = closed
        , onCancel = Nothing
        , onOpened = Nothing
        , body = body
        , placement = Centered
        , size = Windowed
        , priorityOverlay = False
        , showCloseButton = False
        , overlay = []
        }


{-| Keep viewport controls in the native top layer while the page is inert.
-}
withOverlay : List (Html msg) -> Dialog msg -> Dialog msg
withOverlay overlay (Dialog model) =
    Dialog { model | overlay = model.overlay ++ overlay }


{-| Give an overlay its own native modal so the browser runs autofocus when
switching between it and a page dialog.
-}
priorityOverlay : Dialog msg -> Dialog msg
priorityOverlay (Dialog model) =
    Dialog { model | priorityOverlay = True }


withCaption : String -> Dialog msg -> Dialog msg
withCaption caption (Dialog model) =
    Dialog { model | caption = Just caption }


withCloseButton : Dialog msg -> Dialog msg
withCloseButton (Dialog model) =
    Dialog { model | showCloseButton = True }


{-| Override the close action when Escape or a native cancel should
back out of an interaction within the dialog.
-}
onCancel : msg -> Dialog msg -> Dialog msg
onCancel canceled (Dialog model) =
    Dialog { model | onCancel = Just canceled }


{-| Notify the page after the native dialog becomes visible.
-}
onOpened : msg -> Dialog msg -> Dialog msg
onOpened opened (Dialog model) =
    Dialog { model | onOpened = Just opened }


announcement : Dialog msg -> Dialog msg
announcement =
    setPlacement Announcement


reference : Dialog msg -> Dialog msg
reference =
    setPlacement Reference


{-| A reading surface bounded below its title. The caller sets the
desktop width and lays out the scrolling pane and fixed actions.
-}
article : { widthRem : Float } -> Dialog msg -> Dialog msg
article layout =
    setPlacement (Article layout)


{-| A dialog with room for navigation beside a working pane.
-}
workspace : Dialog msg -> Dialog msg
workspace =
    setPlacement Workspace


{-| A bounded desktop workspace whose body owns its scrolling areas.
-}
wideWorkspace : Dialog msg -> Dialog msg
wideWorkspace =
    setPlacement WideWorkspace


{-| Fill the viewport while retaining the dialog's content and focus policy.
Long bodies scroll beneath the title.
-}
fullscreen : Dialog msg -> Dialog msg
fullscreen (Dialog model) =
    Dialog { model | size = Fullscreen }


atBottom : Dialog msg -> Dialog msg
atBottom =
    setPlacement Bottom


form : Dialog msg -> Dialog msg
form =
    setPlacement (Form Regular)


compactForm : Dialog msg -> Dialog msg
compactForm =
    setPlacement (Form Compact)


map : (a -> msg) -> Dialog a -> Dialog msg
map toMsg (Dialog model) =
    Dialog
        { htmlId = model.htmlId
        , title = model.title
        , caption = model.caption
        , onClose = toMsg model.onClose
        , onCancel = Maybe.map toMsg model.onCancel
        , onOpened = Maybe.map toMsg model.onOpened
        , body = List.map (H.map toMsg) model.body
        , placement = model.placement
        , size = model.size
        , priorityOverlay = model.priorityOverlay
        , showCloseButton = model.showCloseButton
        , overlay = List.map (H.map toMsg) model.overlay
        }


{-| Native modal dialogs trap keyboard focus and make the page inert.
Open after Elm renders through the OpenDialog port effect.
Windowed dialogs fill the viewport in the mobile layout.
-}
toHtml : OperatingSystem -> Dialog msg -> Html msg
toHtml operatingSystem (Dialog model) =
    let
        openedAttributes : List (H.Attribute msg)
        openedAttributes =
            case model.onOpened of
                Just opened ->
                    let
                        whenOpen : String -> Decode.Decoder msg
                        whenOpen state =
                            if state == "open" then
                                Decode.succeed opened

                            else
                                Decode.fail "dialog closed"
                    in
                    [ Ev.on "toggle" (Decode.field "newState" Decode.string |> Decode.andThen whenOpen) ]

                Nothing ->
                    []

        placementStyles : List Css.Style
        placementStyles =
            case model.placement of
                Form _ ->
                    [ S.w170
                    , S.maxHViewportInset8
                    , S.overflowAuto
                    , S.backdrop [ S.bgTransparent ]
                    ]

                Centered ->
                    []

                Reference ->
                    [ S.w152
                    , S.maxHViewportInset8
                    , S.overflowAuto
                    ]

                Article layout ->
                    [ Css.width (Css.rem layout.widthRem)
                    , S.maxHViewportInset8
                    , Css.property "max-height" "calc(100dvh - 2rem)"
                    , S.overflowHidden
                    , Css.pseudoClass "is([open])"
                        [ S.grid
                        , S.gridRows "auto minmax(0, 1fr)"
                        ]
                    ]

                Workspace ->
                    [ S.w196
                    , S.maxHViewportInset8
                    , S.overflowAuto
                    ]

                WideWorkspace ->
                    [ S.widthValue "56rem"
                    , Css.property "max-height" "calc(100dvh - 1.5rem)"
                    , S.overflowHidden
                    , S.backdrop [ S.bgBlack70 ]
                    , Css.pseudoClass "is([open])"
                        [ S.grid
                        , S.gridRows "auto minmax(0, 1fr)"
                        ]
                    ]

                Announcement ->
                    [ S.w152
                    , Css.property "max-height" "calc(100dvh - 2rem)"
                    , S.overflowAuto
                    , S.backdrop
                        [ S.bgBlack70
                        ]
                    ]

                Bottom ->
                    [ S.fixed
                    , S.topAuto
                    , S.bottom18
                    , S.maxHViewportInset24
                    , S.overflowAuto
                    , S.w104
                    , S.backdrop
                        [ S.bgTransparent
                        ]
                    ]

        baseStyles : List Css.Style
        baseStyles =
            [ S.mAuto
            , S.maxWViewportInsetRem 2
            , S.w96
            , S.p0
            , S.bgGray1
            , S.textGray4
            , S.outdent
            , S.maxHViewportInset8
            , S.overflowAuto
            ]

        header : CardHeader msg
        header =
            let
                title : CardHeader msg
                title =
                    CardHeader.simple model.title
                        |> CardHeader.withHtmlId (model.htmlId ++ "-title")
            in
            case model.caption of
                Just caption ->
                    title |> CardHeader.withCaption caption

                Nothing ->
                    title

        focusedHeader : CardHeader msg
        focusedHeader =
            case model.placement of
                Reference ->
                    header
                        |> CardHeader.focusOnOpen

                Article _ ->
                    header
                        |> CardHeader.focusOnOpen

                Workspace ->
                    header
                        |> CardHeader.focusOnOpen

                WideWorkspace ->
                    header
                        |> CardHeader.focusOnOpen

                _ ->
                    header

        headerContent : Html msg
        headerContent =
            if model.showCloseButton then
                focusedHeader
                    |> CardHeader.withActions
                        [ Button.secondary "×" model.onClose
                            |> Button.iconOnly ("close " ++ model.title)
                            |> Button.toHtml
                        ]
                    |> CardHeader.toHtml

            else
                focusedHeader
                    |> CardHeader.toHtml

        fullscreenStyle : List Css.Style -> Css.Style
        fullscreenStyle =
            case model.size of
                Windowed ->
                    ScreenSize.mobileStyles operatingSystem

                Fullscreen ->
                    S.batch

        fullscreenFrame : Css.Style
        fullscreenFrame =
            fullscreenStyle
                [ S.fixed
                , S.top0
                , S.bottom0
                , S.left0
                , S.right0
                , S.w100vw
                , S.h100dvh
                , S.maxWFull
                , S.maxH100vh
                , S.maxH100dvh
                , S.m0
                , S.overflowHidden
                , Css.pseudoClass "is([open])"
                    [ S.col ]
                ]

        dialogStyles : List Css.Style
        dialogStyles =
            baseStyles ++ placementStyles ++ List.singleton fullscreenFrame

        placementBodyStyles : List Css.Style
        placementBodyStyles =
            case model.placement of
                Article _ ->
                    [ S.minH0
                    , S.overflowHidden
                    ]

                WideWorkspace ->
                    [ S.minH0
                    , S.overflowHidden
                    ]

                _ ->
                    []

        bodySpacing : List Css.Style
        bodySpacing =
            case model.placement of
                Article _ ->
                    []

                WideWorkspace ->
                    [ S.g3
                    , S.p3
                    , S.belowWidth 767
                        [ S.g2
                        , S.p2
                        , S.belowHeight 359
                            [ S.g1
                            , S.py1
                            ]
                        ]
                    ]

                Form Compact ->
                    [ S.g2
                    , S.px3
                    , S.py2
                    ]

                _ ->
                    [ S.g3
                    , S.p3
                    ]

        fullscreenBody : Css.Style
        fullscreenBody =
            fullscreenStyle
                [ S.flex1
                , S.minH0
                , if model.placement == WideWorkspace then
                    S.overflowHidden

                  else
                    S.overflowAuto
                ]

        bodyStyles : List Css.Style
        bodyStyles =
            S.col
                :: bodySpacing
                ++ placementBodyStyles
                ++ List.singleton fullscreenBody

        content : List (Html msg)
        content =
            [ H.div
                [ A.css
                    [ S.p2px
                    , fullscreenStyle [ S.shrink0 ]
                    ]
                ]
                [ headerContent ]
            , H.div
                [ A.css bodyStyles
                ]
                model.body
            ]
                ++ model.overlay

        -- Repeated native cancel events can be non-cancelable.
        -- Consume Escape here so the underlying page cannot act on it too.
        cancelAttributes : List (H.Attribute msg)
        cancelAttributes =
            let
                nativeCancel : msg -> H.Attribute msg
                nativeCancel msg =
                    Ev.preventDefaultOn "cancel"
                        (Decode.succeed ( msg, True ))
            in
            case model.onCancel of
                Just canceled ->
                    [ nativeCancel canceled
                    , Ev.custom "keydown"
                        (HtmlEvent.key "Escape"
                            { message = canceled
                            , stopPropagation = True
                            , preventDefault = True
                            }
                        )
                    ]

                Nothing ->
                    [ nativeCancel model.onClose ]

        attributes : List (H.Attribute msg)
        attributes =
            [ A.id model.htmlId
            , Aria.labelledBy (model.htmlId ++ "-title")
            , A.css dialogStyles
            ]
                ++ openedAttributes
                ++ cancelAttributes

        nativeDialog : Html msg
        nativeDialog =
            H.node "dialog"
                attributes
                content
    in
    if model.priorityOverlay then
        Keyed.node "div"
            [ A.css [ Css.property "display" "contents" ] ]
            [ ( model.htmlId
              , nativeDialog
              )
            ]

    else
        nativeDialog

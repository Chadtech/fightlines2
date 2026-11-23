module View.Button exposing
    ( Button
    , accessibleLabel
    , actionRow
    , attention
    , choice
    , danger
    , disabled
    , disclosure
    , fullWidth
    , iconOnly
    , large
    , onClick
    , opensDialog
    , primary
    , secondary
    , small
    , styles
    , submit
    , toHtml
    , waiting
    , withFeedback
    , withHtmlId
    , withIcon
    , withoutFormSubmit
    )

import Css
import Html.Styled as H
    exposing
        ( Attribute
        , Html
        )
import Html.Styled.Attributes as A
import Html.Styled.Events as Ev
import Style as S
import View.Aria as Aria
import View.LoadingBar as LoadingBar



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias Button msg =
    { accessibleLabel : Maybe String
    , htmlId : Maybe String
    , onClick : Maybe msg
    , label : String
    , variant : Variant
    , size : Size
    , shape : Shape
    , icon : Maybe (Html msg)
    , feedback : Maybe String
    , fullWidth : Bool
    , emphasis : Emphasis
    , popup : Popup
    , disclosure : Maybe Disclosure
    , preventsFormSubmit : Bool
    }


type Popup
    = NoPopup
    | OpensDialog


type alias Disclosure =
    { expanded : Bool
    , controlsHtmlId : String
    }


type Variant
    = Variant__Primary
    | Variant__Secondary
    | Variant__Danger
    | Disabled
    | Choice Bool


type Size
    = Small
    | Regular
    | Large


type Shape
    = Text
    | ActionRow ActionDetails
    | IconOnly


type alias ActionDetails =
    { description : String
    , descriptionHtmlId : String
    }


type Emphasis
    = Normal
    | Waiting
    | Attention



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


setSize : Size -> Button msg -> Button msg
setSize size model =
    { model | size = size }


disclosure : Disclosure -> Button msg -> Button msg
disclosure state button =
    { button | disclosure = Just state }


setEmphasis : Emphasis -> Button msg -> Button msg
setEmphasis emphasis model =
    { model | emphasis = emphasis }


fromLabelAndVariant : String -> Variant -> Button msg
fromLabelAndVariant label variant =
    { accessibleLabel = Nothing
    , popup = NoPopup
    , disclosure = Nothing
    , htmlId = Nothing
    , onClick = Nothing
    , label = label
    , variant = variant
    , size = Regular
    , shape = Text
    , icon = Nothing
    , feedback = Nothing
    , fullWidth = False
    , emphasis = Normal
    , preventsFormSubmit = False
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


secondary : String -> msg -> Button msg
secondary label msg =
    fromLabelAndVariant label Variant__Secondary
        |> onClick msg


opensDialog : Button msg -> Button msg
opensDialog button =
    { button | popup = OpensDialog }


primary : String -> msg -> Button msg
primary label msg =
    fromLabelAndVariant label Variant__Primary
        |> onClick msg


{-| A primary button handled by the enclosing form's submit event.
-}
submit : String -> Button msg
submit label =
    fromLabelAndVariant label Variant__Primary


withoutFormSubmit : Button msg -> Button msg
withoutFormSubmit button =
    { button | preventsFormSubmit = True }


danger : String -> msg -> Button msg
danger label msg =
    fromLabelAndVariant label Variant__Danger
        |> onClick msg


choice : String -> Bool -> msg -> Button msg
choice label selected msg =
    fromLabelAndVariant label (Choice selected)
        |> onClick msg


withIcon : Html msg -> Button msg -> Button msg
withIcon icon button =
    { button | icon = Just icon }


withHtmlId : String -> Button msg -> Button msg
withHtmlId htmlId button =
    { button
        | htmlId = Just htmlId
    }


{-| Replace the label with feedback while reserving the space for both labels.
-}
withFeedback : Maybe String -> Button msg -> Button msg
withFeedback feedback button =
    { button | feedback = feedback }


onClick : msg -> Button msg -> Button msg
onClick msg button =
    { button
        | onClick = Just msg
    }


accessibleLabel : String -> Button msg -> Button msg
accessibleLabel label button =
    { button | accessibleLabel = Just label }


disabled : String -> Button msg
disabled label =
    fromLabelAndVariant label Disabled


small : Button msg -> Button msg
small button =
    button
        |> setSize Small


{-| Use a compact icon footprint with an accessible name. Height remains automatic
so the containing layout can stretch the button.
-}
iconOnly : String -> Button msg -> Button msg
iconOnly label button =
    { button
        | shape = IconOnly
        , accessibleLabel = Just label
    }


waiting : String -> Button msg
waiting label =
    disabled label
        |> setEmphasis Waiting


attention : Button msg -> Button msg
attention button =
    button
        |> setEmphasis Attention


large : Button msg -> Button msg
large button =
    button
        |> setSize Large


fullWidth : Button msg -> Button msg
fullWidth button =
    { button | fullWidth = True }


{-| A tall, full-width action with a left-aligned label and description.
-}
actionRow : ActionDetails -> Button msg -> Button msg
actionRow details button =
    { button | shape = ActionRow details }
        |> large
        |> fullWidth


toHtml : Button msg -> Html msg
toHtml button =
    let
        actionDetails : Maybe ActionDetails
        actionDetails =
            case button.shape of
                ActionRow details ->
                    Just details

                _ ->
                    Nothing

        labelAttr : Maybe (Attribute msg)
        labelAttr =
            case button.accessibleLabel of
                Just label ->
                    Just (Aria.label label)

                Nothing ->
                    if actionDetails /= Nothing then
                        Just (Aria.label (Maybe.withDefault button.label button.feedback))

                    else
                        Nothing

        disclosureAttributes : List (Attribute msg)
        disclosureAttributes =
            case button.disclosure of
                Just state ->
                    let
                        expanded : String
                        expanded =
                            if state.expanded then
                                "true"

                            else
                                "false"
                    in
                    [ A.attribute "aria-expanded" expanded
                    , A.attribute "aria-controls" state.controlsHtmlId
                    ]

                Nothing ->
                    []

        popupAttr : Maybe (Attribute msg)
        popupAttr =
            case button.popup of
                OpensDialog ->
                    Just (A.attribute "aria-haspopup" "dialog")

                NoPopup ->
                    Nothing

        formType : Maybe (Attribute msg)
        formType =
            if button.preventsFormSubmit then
                Just (A.type_ "button")

            else
                Nothing

        conditionalAttrs : List (Attribute msg)
        conditionalAttrs =
            [ Maybe.map Ev.onClick button.onClick
            , Maybe.map A.id button.htmlId
            , labelAttr
            , Maybe.map A.title button.accessibleLabel
            , Maybe.map (.descriptionHtmlId >> A.attribute "aria-describedby") actionDetails
            , popupAttr
            , formType
            ]
                |> List.filterMap identity

        selectionAttrs : List (Attribute msg)
        selectionAttrs =
            case button.variant of
                Choice selected ->
                    let
                        pressed : String
                        pressed =
                            if selected then
                                "true"

                            else
                                "false"
                    in
                    [ A.attribute "aria-pressed" pressed
                    ]

                _ ->
                    []

        labelView : Html msg
        labelView =
            H.span
                [ A.css
                    [ Css.property "display" "inline-grid"
                    , S.when (button.emphasis == Waiting) [ S.relative ]
                    ]
                ]
                [ H.span
                    [ A.css
                        [ Css.property "grid-area" "1 / 1"
                        , S.when (button.feedback /= Nothing) [ Css.visibility Css.hidden ]
                        ]
                    ]
                    [ H.text button.label ]
                , H.span
                    [ A.attribute "aria-live" "polite"
                    , A.css [ Css.property "grid-area" "1 / 1" ]
                    ]
                    [ H.text (Maybe.withDefault "" button.feedback) ]
                ]

        textContent : Html msg
        textContent =
            case actionDetails of
                Just details ->
                    H.span
                        [ A.css
                            [ S.col
                            , S.g1
                            , S.when (button.variant == Variant__Secondary) [ S.textGray5 ]
                            ]
                        ]
                        [ labelView
                        , H.span
                            [ A.id details.descriptionHtmlId
                            , A.css
                                [ S.when (button.variant == Variant__Secondary) [ S.textGray4 ]
                                ]
                            ]
                            [ H.text details.description ]
                        ]

                Nothing ->
                    labelView

        content : List (Html msg)
        content =
            List.filterMap identity
                [ button.icon
                , Just textContent
                ]

        iconStyles : List Css.Style
        iconStyles =
            case button.icon of
                Just _ ->
                    [ S.row
                    , S.itemsCenter
                    , S.justifyCenter
                    , S.g2
                    ]

                Nothing ->
                    []

        baseAttrs : List (Attribute msg)
        baseAttrs =
            let
                variantStyles : List Css.Style
                variantStyles =
                    case button.variant of
                        Disabled ->
                            [ S.bgGray1
                            , S.textGray3
                            , S.indent
                            , Css.cursor Css.notAllowed
                            ]

                        Variant__Primary ->
                            [ S.bgYellow2
                            , S.textYellow5
                            , S.importantOutdent
                            , Css.hover
                                [ S.textYellow6
                                ]
                            , Css.active
                                [ S.textYellow6
                                , S.importantIndent
                                ]
                            ]

                        Variant__Danger ->
                            [ S.bgRed0
                            , S.textGray5
                            , S.redOutdent
                            , Css.hover
                                [ S.filter "brightness(1.15)"
                                ]
                            , Css.active
                                [ S.filter "brightness(1.15)"
                                , S.redIndent
                                ]
                            ]

                        Choice selected ->
                            [ S.row
                            , S.itemsCenter
                            , S.justifyCenter
                            , S.g2
                            , S.bgGray1
                            , S.textGray4
                            , S.wFull
                            , S.selfStretch
                            , S.when selected
                                [ S.bgNightwood3
                                , S.textGray5
                                , S.indentStrong
                                ]
                            , S.when (not selected) [ S.outdentStrong ]
                            , Css.hover
                                [ S.textGray5
                                ]
                            ]

                        Variant__Secondary ->
                            [ S.bgGray1
                            , S.textGray4
                            , S.outdentStrong
                            , Css.hover
                                [ S.bgGray2
                                , S.textGray5
                                ]
                            , Css.active
                                [ S.bgGray2
                                , S.textGray5
                                , S.indentStrong
                                ]
                            ]

                sizeStyles : List Css.Style
                sizeStyles =
                    case button.size of
                        Small ->
                            [ S.p1
                            , Css.minHeight (Css.rem 1.625)
                            , S.lineHeight1
                            ]

                        Regular ->
                            case button.variant of
                                Choice _ ->
                                    [ S.p2
                                    ]

                                _ ->
                                    [ S.px4
                                    , S.py3
                                    ]

                        Large ->
                            [ S.px4
                            , S.py4
                            , S.minH14
                            ]

                shapeStyles : List Css.Style
                shapeStyles =
                    case button.shape of
                        Text ->
                            [ Css.alignSelf Css.flexStart
                            , S.batch sizeStyles
                            ]

                        ActionRow _ ->
                            sizeStyles

                        IconOnly ->
                            [ S.w6p5
                            , S.minW6p5
                            , Css.minHeight (Css.rem 1.625)
                            , S.shrink0
                            , S.p0
                            , S.lineHeight1
                            , S.row
                            , S.itemsCenter
                            , S.justifyCenter
                            , S.when (button.size == Large)
                                [ S.w8
                                , Css.minHeight (Css.rem 2)
                                , S.fontSizeRem 1.125
                                ]
                            ]

                touchTargetStyles : List Css.Style
                touchTargetStyles =
                    [ S.when (actionDetails == Nothing) [ S.minH11 ]
                    , S.when (button.shape == IconOnly) [ S.minW11 ]
                    ]

                emphasisStyles : Css.Style
                emphasisStyles =
                    case button.emphasis of
                        Normal ->
                            S.batch []

                        Waiting ->
                            S.batch
                                [ S.relative
                                , S.overflowHidden
                                , S.bgNightwood3
                                , S.textYellow5
                                , S.px1
                                , Css.before
                                    [ S.contentEmpty
                                    , S.bgGray4
                                    , S.opacity 0.22
                                    , S.pointerEventsNone
                                    , LoadingBar.sweep
                                    ]
                                ]

                        Attention ->
                            attentionStyles
            in
            [ A.disabled (button.variant == Disabled)
            , A.css
                [ S.batch shapeStyles
                , S.batch iconStyles
                , S.when button.fullWidth [ S.wFull ]
                , Css.maxWidth (Css.pct 100)
                , S.pointerCursor
                , S.touchActionManipulation
                , S.coarsePointer touchTargetStyles
                , S.belowWidth 767 touchTargetStyles
                , S.batch variantStyles
                , S.when (actionDetails /= Nothing)
                    [ S.minH20
                    , S.textLeft
                    , S.justifyStart
                    ]
                , emphasisStyles
                ]
            ]
    in
    H.button
        (baseAttrs ++ conditionalAttrs ++ selectionAttrs ++ disclosureAttributes)
        content


attentionStyles : Css.Style
attentionStyles =
    S.batch
        [ S.relative
        , S.overflowHidden
        , S.animation "fightlines-button-attention 1.8s ease-in-out infinite"
        , S.after
            [ S.contentEmpty
            , S.absolute
            , S.inset0
            , Css.property "background" "linear-gradient(110deg, transparent 35%, currentColor 50%, transparent 65%)"
            , S.opacity 0.16
            , S.transform "translateX(-150%)"
            , S.animation "fightlines-button-shine 3.6s ease-in-out infinite"
            , S.pointerEventsNone
            ]
        , S.reducedMotion
            [ S.animationNone
            , S.after
                [ S.animationNone
                , S.displayNone
                ]
            ]
        ]


styles : Html msg
styles =
    H.node "style"
        []
        [ H.text """
            @keyframes fightlines-button-attention {
                0%, 100% { filter: brightness(1);
                }
                50% { filter: brightness(1.45);
                }
            }
            @keyframes fightlines-button-shine {
                0%, 35% { transform: translateX(-150%);
                }
                75%, 100% { transform: translateX(150%);
                }
            }
        """
        ]

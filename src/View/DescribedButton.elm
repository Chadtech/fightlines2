module View.DescribedButton exposing
    ( Action(..)
    , Details
    , attributes
    , caption
    , style
    )

import Html.Styled as H exposing (Attribute, Html)
import Html.Styled.Attributes as A
import Html.Styled.Events as Ev
import Style as S
import View.Aria as Aria
import View.Button.Styles as ButtonStyles


type Action msg
    = Click msg
    | OpenDialog msg
    | Disabled


type alias Details msg =
    { label : String
    , description : String
    , descriptionHtmlId : String
    , htmlId : Maybe String
    , action : Action msg
    }


attributes : Details msg -> List (Attribute msg)
attributes details =
    let
        action : List (Attribute msg)
        action =
            case details.action of
                Click msg ->
                    [ Ev.onClick msg ]

                OpenDialog msg ->
                    [ Ev.onClick msg
                    , A.attribute "aria-haspopup" "dialog"
                    ]

                Disabled ->
                    [ A.disabled True ]

        idAttributes : List (Attribute msg)
        idAttributes =
            case details.htmlId of
                Just htmlId ->
                    [ A.id htmlId ]

                Nothing ->
                    []

        labels : List (Attribute msg)
        labels =
            [ A.type_ "button"
            , Aria.label details.label
            , A.attribute "aria-describedby" details.descriptionHtmlId
            ]
    in
    labels ++ idAttributes ++ action


style : Action msg -> S.Style
style action =
    let
        appearance : S.Style
        appearance =
            case action of
                Disabled ->
                    ButtonStyles.disabled

                _ ->
                    ButtonStyles.secondary
    in
    S.batch
        [ ButtonStyles.base
        , appearance
        ]


caption : Details msg -> Html msg
caption details =
    let
        enabled : Bool
        enabled =
            case details.action of
                Disabled ->
                    False

                _ ->
                    True
    in
    H.span
        [ A.css
            [ S.col
            , S.g1
            , S.when enabled [ S.textGray5 ]
            ]
        ]
        [ H.span
            []
            [ H.text details.label ]
        , H.span
            [ A.id details.descriptionHtmlId
            , A.css [ S.when enabled [ S.textGray4 ] ]
            ]
            [ H.text details.description ]
        ]

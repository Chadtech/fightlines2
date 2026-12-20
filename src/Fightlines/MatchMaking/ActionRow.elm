module Fightlines.MatchMaking.ActionRow exposing (toHtml)

import Html.Styled as H exposing (Attribute, Html)
import Html.Styled.Attributes as A
import Style as S
import View.DescribedButton as DescribedButton


toHtml : DescribedButton.Details msg -> Html msg
toHtml details =
    let
        layout : Attribute msg
        layout =
            A.css
                [ S.wFull
                , S.px4
                , S.py4
                , S.minH20
                , S.textLeft
                , S.justifyStart
                , DescribedButton.style details.action
                ]
    in
    H.button
        (layout :: DescribedButton.attributes details)
        [ DescribedButton.caption details ]

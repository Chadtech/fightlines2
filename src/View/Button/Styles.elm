module View.Button.Styles exposing
    ( base
    , disabled
    , secondary
    )

import Style as S


base : S.Style
base =
    S.batch
        [ S.maxWFull
        , S.pointerCursor
        , S.touchActionManipulation
        ]


secondary : S.Style
secondary =
    S.batch
        [ S.bgGray1
        , S.textGray4
        , S.outdentStrong
        , S.hover
            [ S.bgGray2
            , S.textGray5
            ]
        , S.active
            [ S.bgGray2
            , S.textGray5
            , S.indentStrong
            ]
        ]


disabled : S.Style
disabled =
    S.batch
        [ S.bgGray1
        , S.textGray3
        , S.indent
        , S.notAllowedCursor
        ]

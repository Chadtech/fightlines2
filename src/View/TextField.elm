module View.TextField exposing
    ( TextField
    , accessibleLabel
    , disabled
    , password
    , phone
    , simple
    , toHtml
    , verificationCode
    , withAutofocus
    , withHtmlId
    , withPlaceholder
    , withoutAutocomplete
    )

import Css
import Html.Styled as Html
    exposing
        ( Html
        )
import Html.Styled.Attributes as Attr
import Html.Styled.Events as Ev
import Style as S



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias TextField msg =
    { value : String
    , onChange : String -> msg
    , htmlId : Maybe String
    , accessibleLabel : Maybe String
    , isDisabled : Bool
    , autofocus : Bool
    , autocomplete : Bool
    , kind : Kind
    , placeholder : Maybe String
    }


type Kind
    = Text
    | Password
    | Phone
    | VerificationCode



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


simple : String -> (String -> msg) -> TextField msg
simple initialValue onChange =
    { value = initialValue
    , onChange = onChange
    , htmlId = Nothing
    , accessibleLabel = Nothing
    , isDisabled = False
    , autofocus = False
    , autocomplete = True
    , kind = Text
    , placeholder = Nothing
    }


password : String -> (String -> msg) -> TextField msg
password value onChange =
    let
        field : TextField msg
        field =
            simple value onChange
    in
    { field | kind = Password }


phone : String -> (String -> msg) -> TextField msg
phone value onChange =
    let
        field : TextField msg
        field =
            simple value onChange
    in
    { field | kind = Phone }


verificationCode : String -> (String -> msg) -> TextField msg
verificationCode value onChange =
    let
        field : TextField msg
        field =
            simple value onChange
    in
    { field | kind = VerificationCode }


withPlaceholder : String -> TextField msg -> TextField msg
withPlaceholder placeholder textField =
    { textField | placeholder = Just placeholder }


withHtmlId : String -> TextField msg -> TextField msg
withHtmlId htmlId textField =
    { textField | htmlId = Just htmlId }


accessibleLabel : String -> TextField msg -> TextField msg
accessibleLabel label textField =
    { textField | accessibleLabel = Just label }


disabled : Bool -> TextField msg -> TextField msg
disabled isDisabled textField =
    { textField | isDisabled = isDisabled }


withAutofocus : TextField msg -> TextField msg
withAutofocus textField =
    { textField | autofocus = True }


withoutAutocomplete : TextField msg -> TextField msg
withoutAutocomplete textField =
    { textField | autocomplete = False }


toHtml : TextField msg -> Html msg
toHtml textField =
    let
        idAttributes : List (Html.Attribute msg)
        idAttributes =
            case textField.htmlId of
                Nothing ->
                    []

                Just htmlId ->
                    [ Attr.id htmlId
                    ]

        fieldAttributes : List (Html.Attribute msg)
        fieldAttributes =
            [ Attr.css
                [ S.indentStrong
                , S.bgNightwood3
                , S.textGray5
                , S.caretRed1
                , Css.focus
                    [ S.textGray5
                    ]
                , S.outlineNone
                , S.p2
                , S.wFull
                ]
            , Attr.type_ kind
            , Attr.disabled textField.isDisabled
            , Attr.autofocus textField.autofocus
            , Attr.value textField.value
            , Ev.onInput textField.onChange
            ]

        accessibleLabelAttributes : List (Html.Attribute msg)
        accessibleLabelAttributes =
            case textField.accessibleLabel of
                Just label ->
                    [ Attr.attribute "aria-label" label
                    ]

                Nothing ->
                    []

        autocompleteAttributes : List (Html.Attribute msg)
        autocompleteAttributes =
            if textField.autocomplete then
                []

            else
                [ Attr.autocomplete False
                ]

        kind : String
        kind =
            case textField.kind of
                Text ->
                    "text"

                Password ->
                    "password"

                Phone ->
                    "tel"

                VerificationCode ->
                    "text"

        kindAttributes : List (Html.Attribute msg)
        kindAttributes =
            case textField.kind of
                Text ->
                    []

                Password ->
                    [ Attr.attribute "autocomplete" "current-password"
                    , Attr.spellcheck False
                    ]

                Phone ->
                    [ Attr.attribute "autocomplete" "tel" ]

                VerificationCode ->
                    [ Attr.attribute "autocomplete" "one-time-code"
                    , Attr.attribute "inputmode" "numeric"
                    , Attr.maxlength 6
                    ]

        placeholderAttributes : List (Html.Attribute msg)
        placeholderAttributes =
            textField.placeholder
                |> Maybe.map (Attr.placeholder >> List.singleton)
                |> Maybe.withDefault []
    in
    Html.input
        (fieldAttributes ++ idAttributes ++ accessibleLabelAttributes ++ autocompleteAttributes ++ kindAttributes ++ placeholderAttributes)
        []

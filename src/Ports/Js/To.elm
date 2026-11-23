port module Ports.Js.To exposing
    ( Msg(..)
    , toCmd
    )

import Audio
import Json.Encode as Je
import Ports.Js.Encode as Encode


type Msg
    = CopyLink { url : String }
    | GenerateMapThumbnail { htmlId : String, requestId : Int }
    | OpenDialog { htmlId : String }
    | ReadMatchmakingVisibility { visitId : Int }
    | Audio Audio.Event
    | PreloadImages (List String)
    | SetLocalStorage { key : String, value : Je.Value }
    | ReplaceDocument { url : String }


toCmd : Msg -> Cmd msg
toCmd msg =
    toJs (encode msg)


encode : Msg -> Je.Value
encode msg =
    case msg of
        ReplaceDocument { url } ->
            Encode.message "replaceDocument"
                [ ( "url", Je.string url )
                ]

        SetLocalStorage entry ->
            Encode.setLocalStorage entry

        OpenDialog dialog ->
            Encode.openDialog dialog

        ReadMatchmakingVisibility { visitId } ->
            Encode.message "readMatchmakingVisibility"
                [ ( "visitId", Je.int visitId )
                ]

        Audio audio ->
            Encode.message "audio"
                [ ( "event", Audio.encodeEvent audio )
                ]

        PreloadImages paths ->
            Encode.message "preloadImages"
                [ ( "paths", Je.list Je.string paths )
                ]

        GenerateMapThumbnail { htmlId, requestId } ->
            Encode.message "generateMapThumbnail"
                [ ( "htmlId", Je.string htmlId )
                , ( "requestId", Je.int requestId )
                ]

        CopyLink { url } ->
            Encode.message "copyLink"
                [ ( "url", Je.string url )
                ]


port toJs : Je.Value -> Cmd msg

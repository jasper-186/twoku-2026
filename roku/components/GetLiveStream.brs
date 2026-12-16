function init()
    m.top.functionName = "onStreamerChange"
end function

function onStreamerChange()

    stream_link = getStreamLink()
    m.top.streamUrl = stream_link

end function

function getAccessToken() as Object
    waitForAppToken()
    waitForUserToken()

    userToken = m.global.userToken
    if userToken <> ""
        return userToken
    else
        return m.global.appBearerToken
    end if
end function


function getStreamLink() as Object
    requestedStreamer = m.top.streamerRequested
    if requestedStreamer = invalid or requestedStreamer = ""
        ? "No streamer requested"
        return ""
    end if
    waitForAppToken()

    if m.top.streamerUserId = invalid or strtoi(m.top.streamerUserId) = 0
        ? "Filling streamer user id..."
        m.top.streamerUserId = getUserIdFromLogin(requestedStreamer)
    end if

    token = getAccessToken()
    stream_link_url = getBackendBaseUrl() + "/getlivestream"
    '? "Requesting stream link for " + requestedStreamer
    url = newUrlTransfer()
    url.SetUrl(stream_link_url)

    port = CreateObject("roMessagePort")
    url.SetMessagePort(port)
    
    'TODO Reference the Options file instead of re-hardcoding it here
    videoQualities = ["1080p60","1080p","720p60","720p","480p","360p","160p"]
    videoQualityText = videoQualities[m.global.videoQuality]
    
    request = {
        "twitch_channel": requestedStreamer,
        "access_token": token.EncodeUri(),
        "resolution": videoQualityText
    }
    
    url.AsyncPostFromString(FormatJson(request))
    msg = port.WaitMessage(0)
    if msg = invalid
        ? "GetLiveStream > getStreamLink > no response from the backend"
        m.top.errorMessage = "Could not reach the server"
        return ""
    end if
    response_string = msg.GetString()

    '? "getStreamLink response: " + response_string
    response = ParseJson(response_string)
    '? response

    ' A channel that is offline comes back as an error rather than as a
    ' stream, so there is no stream_data to read. Reading it anyway would
    ' be a runtime error, and the user would be left with a black screen
    ' and no explanation.
    if response = invalid
        ? "GetLiveStream > getStreamLink > invalid response"
        m.top.errorMessage = "Could not reach the server"
        return ""
    end if

    if response.error <> invalid and response.error <> ""
        ? "GetLiveStream > getStreamLink > error: " + response.error
        if response.error = "channel is offline"
            m.top.errorMessage = "This channel is offline"
        else
            m.top.errorMessage = "Could not start this stream"
        end if
        return ""
    end if

    stream_data = response.stream_data
    if stream_data = invalid
        ? "GetLiveStream > getStreamLink > no stream data"
        m.top.errorMessage = "Could not start this stream"
        return ""
    end if

    streams = stream_data.streams
    if streams = invalid
        ? "GetLiveStream > getStreamLink > no streams"
        m.top.errorMessage = "Could not start this stream"
        return ""
    end if

    stream_quality = streams[videoQualityText]
    if stream_quality = invalid
        ? "GetLiveStream > getStreamLink > no " + videoQualityText + " stream"
        m.top.errorMessage = "Could not start this stream"
        return ""
    end if

    ? "Stream Quality Text"
    ? videoQualityText
    ? "Stream Quality Url"
    ? redactUrl(stream_quality.master)
    m.top.errorMessage = ""
    return stream_quality.master
end function


function getUserIdFromLogin(login as String, depth = 1) as Integer
    user = lookupUserByLogin(login)
    if user = invalid
        return 0
    end if
    if user.status <> invalid and user.status = 401
        ? "401 - GetUserId"
        refreshToken(true)
        if depth < 3
            return getUserIdFromLogin(login, depth + 1)
        end if
        return 0
    end if
    ? "Found user id " + user.id + " with login " + user.login + " for login " + login
    return strtoi(user.id)
end function
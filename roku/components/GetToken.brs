function init()
    m.top.functionName = "onStreamerChange"
end function

function onStreamerChange()
    appCredentials = getAppCredentials()
    if appCredentials = invalid
        ? "GetToken response: no app token"
        return invalid
    end if
    ' The app token is good for months, so remembering when it expires saves
    ' asking Twitch whether it is still good before every browse. It is
    ' recorded here, where the token arrives, rather than by the observer in
    ' MainScene - the observer watches the token, and it can run before the
    ' expiry has been written.
    setAppTokenExpiry(expiryFromNow(appCredentials.expires_in))
    m.top.appClientId = appCredentials.client_id
    m.top.appBearerToken = appCredentials.access_token
    return appCredentials
end function

function getAppCredentials() as Object
    access_token_url = getBackendBaseUrl() + "/apptoken"

    url = newUrlTransfer()
    url.SetUrl(access_token_url)
    
    response_string = url.GetToString()

    response = ParseJson(response_string)
    if response <> invalid and response.access_token <> invalid
        ? "GetToken response: " + redactToken(response.access_token)
    else
        ? "GetToken response: no access token"
    end if
    return response
end function

function createUrl()
    ? "Creating URL object"
    url = newUrlTransfer()

    waitForAppToken()
    waitForUserToken()

    ' Wait until we have an app token, as it also sets the client id which is required for all requests
    url.AddHeader("Client-ID", m.global.appClientId)
    ? "AuthHeader: Client-ID " + m.global.appClientId
    userToken = m.global.userToken
    if userToken <> ""
        ? "Found UserToken:"
        ? "UserToken: " + redactToken(userToken)
        ? "AuthHeader: Authorization Bearer " + redactToken(userToken)
        url.AddHeader("Authorization", "Bearer " + userToken)
    else
        ? "No UserToken found, using app token"
        ? "AuthHeader: Authorization Bearer " + redactToken(m.global.appBearerToken)
        url.AddHeader("Authorization", "Bearer " + m.global.appBearerToken)
    end if
    return url
end function

function createUserUrl()

    waitForUserToken()

    userToken = m.global.userToken
    if userToken = ""
        return invalid
    end if

    ? "Creating User URL object"
    url = newUrlTransfer()

    waitForAppToken()

    ' Wait until we have an app token, as it also sets the client id which is required for all requests
    url.AddHeader("Client-ID", m.global.appClientId)
    ? "AuthHeader: Client-ID " + m.global.appClientId
    ? "AuthHeader: Authorization Bearer " + redactToken(userToken)
    url.AddHeader("Authorization", "Bearer " + userToken)
    return url
end function

' A one-shot GET with no credentials attached. Third party APIs have no
' business seeing the Twitch token, so they get this instead of GETJSON.
function GETJSONPublic(link as String) as Object
    url = newUrlTransfer()
    url.SetUrl(link.EncodeUri())

    response_string = url.GetToString()

    if response_string = invalid or response_string = ""
        ? "GETJSONPublic return empty object for: " + link
        return {}
    end if

    parsed = ParseJson(response_string)
    if parsed = invalid
        ? "GETJSONPublic could not parse the response for: " + link
        return {}
    end if
    return parsed
end function

function GETJSON(link as String) as Object
    url = createUrl()
    url.SetUrl(link.EncodeUri())

    response_string = url.GetToString()

    if response_string = invalid or response_string = ""
        ? "GETJSON return empty object for: " + link
        return {}
    end if
    return ParseJson(response_string)
end function

function validateToken(token as string) as Object
    ? "Validating token: " + redactToken(token)
    url = newUrlTransfer()
    url.SetUrl("https://id.twitch.tv/oauth2/validate")
    url.AddHeader("Authorization", "Bearer " + token)
    response_string = url.GetToString()
    ? "Validating token Response: " + response_string
    response = ParseJson(response_string)
    if response = invalid
        ? "Token is invalid"
        return invalid
    end if
    if response.status <> invalid and response.status = 401
        ? "Token is invalid"
        return invalid
    else
        ? "Token is valid"
        return response
    end if
end function


' The token in use, on the global node.
'
' The field has to exist before it is set, and it cannot be created in
' MainScene.init: HomeScene.init starts GetStreams, whose task comes
' through here, and the tasks run before MainScene.init has run. So the
' field is created on demand, the first time somebody writes it.
'
' addFields creates a field but does not replace one that is already
' there, and setField replaces one but only warns about one that is not
' there - so the field is added first, and then set.
sub setGlobalUserToken(value as String)
    if NOT m.global.hasField("userToken")
        m.global.addFields({ "userToken": value })
    end if
    m.global.setField("userToken", value)
end sub

' When the user token runs out, as a number of seconds since the epoch, or
' "" when that is not known.
'
' It is kept in two places. The global node is what the running app reads,
' and the registry is what the next run reads - so the expiry survives a
' restart and the first browse of a session costs nothing.
sub rememberUserTokenExpiry(expiresAt as String)
    setUserTokenExpiry(expiresAt)
    if expiresAt = ""
        return
    end if
    sec = createObject("roRegistrySection", "LoggedInUserData")
    stored = ""
    if sec.Exists("UserTokenExpiresAt")
        stored = sec.Read("UserTokenExpiresAt").Trim()
    end if
    if stored <> expiresAt
        sec.Write("UserTokenExpiresAt", expiresAt)
        sec.Flush()
    end if
end sub

' The flag that keeps two tasks from refreshing the token at the same
' time. The global node does not have the field until it is added, and
' setField on a field that is not there only warns - the write is dropped
' and the flag is never set - so it is added with the value it should
' hold. That gives the field its type as well: addFields takes the type
' from the value, so it cannot create a field from an invalid one.
'
' A Boolean is the one type that can be left alone: a field that holds
' false is not the same as a field that is not there, and the wait below
' has to tell those apart.
sub setTokenRefreshInProgress(value as Boolean)
    if NOT m.global.hasField("tokenRefreshInProgress")
        m.global.addFields({ "tokenRefreshInProgress": value })
    end if
    m.global.setField("tokenRefreshInProgress", value)
end sub

function refreshToken(force = false) as void
    ? "Refreshing user token..."
    refreshUserToken(force)
    ? "Refreshing app token..."
    refreshAppToken()
end function

function refreshAppToken() as void
    ' The app token is fetched by GetToken on its own thread. Wait for it
    ' rather than validating a token that has not arrived yet - passing an
    ' unset token to validateToken is a type error, and it takes the app down
    ' before it has even started.
    waitForAppToken()

    ' The app token is good for months and is fetched again at every start,
    ' so once its expiry is known there is nothing to check. The expiry is
    ' read after the wait, because that is when GetToken has delivered the
    ' token and recorded how long it lasts.
    if tokenIsFresh(m.global.appTokenExpiresAt)
        ? "App token is still fresh, skipping refresh"
        return
    end if

    ? "Validating app token..."
    appResponse = validateToken(m.global.appBearerToken)
    if appResponse <> invalid
        ? "App token is still valid, skipping refresh"
        setAppTokenExpiry(expiryFromNow(appResponse.expires_in))
        return
    end if

    ? "Refreshing app token..."
    access_token_url = getBackendBaseUrl() + "/apptoken"
    url = newUrlTransfer()
    url.SetUrl(access_token_url)
    response_string = url.GetToString()

    response = ParseJson(response_string)
    if response <> invalid and response.access_token <> invalid
        ? "GetToken[refresh] response: " + redactToken(response.access_token)
    else
        ? "GetToken[refresh] response: no access token"
    end if

    ' m.top is the task this runs in, not the scene, so writing the token
    ' there dropped it on the floor. The app reads it from the global field.
    m.global.setField("appBearerToken", response.access_token)
    setAppTokenExpiry(expiryFromNow(response.expires_in))
end function

function refreshUserToken(force = false) as void
    ' Only one refresh at a time. Several tasks can find the token expired
    ' at once, and every refresh rotates the refresh token - so a second
    ' one spends a token the first one has already replaced.
    ' A field that is not there reads as invalid, and invalid is not true,
    ' so the first caller does not wait for anybody.
    waited = 0
    while m.global.tokenRefreshInProgress = true and waited < 15000
        sleep(200)
        waited = waited + 200
    end while
    setTokenRefreshInProgress(true)

    sec = createObject("roRegistrySection", "LoggedInUserData")
    if NOT sec.Exists("UserToken") or sec.Read("UserToken") = ""
        setTokenRefreshInProgress(false)
         ? "No user token found, skipping refresh"
         return
    end if

    ' The expiry is remembered next to the token in the registry, so it
    ' survives a restart and the first browse of a session costs nothing.
    ' It is read here rather than in MainScene.init because the tasks start
    ' before MainScene.init runs - by the time it got there the token might
    ' already have been replaced by a refresh, and then the expiry that goes
    ' with it would be missed.
    if sec.Exists("UserTokenExpiresAt")
        setUserTokenExpiry(sec.Read("UserTokenExpiresAt").Trim())
    end if

    ' The expiry is known from the last time the token was checked, so a
    ' browse does not have to ask Twitch about it again every time.
    '
    ' A caller that has just been given a 401 does not trust it. The token
    ' could have been revoked while the expiry still said it was good, so
    ' force skips the short cut and validates the token for real.
    if NOT force and tokenIsFresh(m.global.userTokenExpiresAt)
        setTokenRefreshInProgress(false)
        ? "User token is still fresh, skipping refresh"
        ' The token in use can be an older one that a refresh elsewhere has
        ' already replaced, so take the stored one.
        setGlobalUserToken(sec.Read("UserToken"))
        return
    end if

    storedToken = sec.Read("UserToken")
    ? "Validating user token..."
    tokenResponse = validateToken(storedToken)
    if tokenResponse <> invalid
        setTokenRefreshInProgress(false)
        ? "User token is still valid, skipping refresh"
        ' The token in use can be an older one that a refresh elsewhere has
        ' already replaced, so take the stored one.
        setGlobalUserToken(storedToken)
        ' The expiry is written back to the registry as well as the global
        ' node, so the next run does not have to validate the token again.
        rememberUserTokenExpiry(expiryFromNow(tokenResponse.expires_in))
        return
    end if

    url = newUrlTransfer()
    url.SetUrl(getBackendBaseUrl() + "/refresh")
    port = CreateObject("roMessagePort")
    url.SetMessagePort(port)
    token = getUserRefreshToken()
    if token = ""
        setTokenRefreshInProgress(false)
        ? "No refresh token found, cannot refresh"
        clearLogin()
        return
    end if
    url.AsyncPostFromString("code=" + token)
    msg = port.WaitMessage(0)
    if msg = invalid
        setTokenRefreshInProgress(false)
        ? "No response from the backend - keeping the stored login"
        return
    end if
    response_text = msg.GetString()
    oauth_token = ParseJson(response_text)
    if oauth_token = invalid
        setTokenRefreshInProgress(false)
        ? "Could not read the refresh response - keeping the stored login"
        return
    end if
    if oauth_token.access_token = invalid or oauth_token.refresh_token = invalid
        setTokenRefreshInProgress(false)
        ? "Invalid tokens received during refresh"
        clearLogin()
        return
    end if
    url = newUrlTransfer()
    url.SetUrl("https://id.twitch.tv/oauth2/validate")
    url.AddHeader("Authorization", "Bearer " + oauth_token.access_token)
    res = url.GetToString()
    ? "Response: " + res
    response = ParseJson(res)

    saveLogin(oauth_token.access_token, oauth_token.refresh_token, response.login, expiryFromNow(oauth_token.expires_in))
    ' The flag is held until the new token is stored, so that a task waiting
    ' for it finds the new token rather than the one that just expired.
    setTokenRefreshInProgress(false)
end function

function getUserRefreshToken()
    sec = createObject("roRegistrySection", "LoggedInUserData")
    if sec.Exists("RefreshToken")
        return sec.Read("RefreshToken")
    end if
    return ""
end function

function saveLogin(access_token, refresh_token, login, expires_at = "") as void
    sec = createObject("roRegistrySection", "LoggedInUserData")
    sec.Write("UserToken", access_token)
    sec.Write("RefreshToken", refresh_token)
    sec.Write("LoggedInUserName", login)
    ' The expiry goes in the registry with the token, so that the next run
    ' does not have to ask Twitch about it either.
    if expires_at <> ""
        sec.Write("UserTokenExpiresAt", expires_at)
    else
        if sec.Exists("UserTokenExpiresAt")
            sec.Delete("UserTokenExpiresAt")
        end if
    end if
    ? "Setting user token: " + redactToken(access_token)
    setGlobalUserToken(access_token)
    setUserTokenExpiry(expires_at)
    sec.Flush()
end function

function clearLogin() as void
    ? "Clearing user login data..."
    sec = createObject("roRegistrySection", "LoggedInUserData")
    if sec.Exists("UserToken")
        sec.Delete("UserToken")
    end if
    if sec.Exists("RefreshToken")
        sec.Delete("RefreshToken")
    end if
    if sec.Exists("LoggedInUserName")
        sec.Delete("LoggedInUserName")
    end if
    if sec.Exists("UserTokenExpiresAt")
        sec.Delete("UserTokenExpiresAt")
    end if
    if sec.Exists("Reset")
        sec.Delete("Reset")
    end if
    sec.Flush()

    ' The empty string is the anonymous state. "invalid" is the state that
    ' means the token has not been set yet, and waitForUserToken() spins on
    ' it - leaving it there would wedge every request that follows.
    setGlobalUserToken("")
    setUserTokenExpiry("")

    ' These nodes live on MainScene. The tasks that call this do not have
    ' them, so only touch the ones that are actually there.
    if m.login <> invalid
        m.login = ""
    end if
    if m.getUser <> invalid
        m.getUser.loggedInUserName = ""
    end if
    if m.homeScene <> invalid
        m.homeScene.loggedInUserName = ""
        m.homeScene.loggedInUserProfileImage = ""
    end if
    if m.chat <> invalid
        m.chat.loggedInUserName = ""
    end if
end function


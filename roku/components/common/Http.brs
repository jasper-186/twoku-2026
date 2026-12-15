function newUrlTransfer() as Object
    url = CreateObject("roUrlTransfer")
    url.EnableEncodings(true)
    url.RetainBodyOnError(true)
    url.SetCertificatesFile("common:/certs/ca-bundle.crt")
    url.InitClientCertificates()
    return url
end function

sub waitForAppToken()
    ' These are busy waits, so say it once rather than on every pass - the
    ' console cannot keep up and the spin burns a core.
    if m.global.appClientId = invalid
        ? "Waiting for app client id to be set..."
    end if
    while m.global.appClientId = invalid
        sleep(1)
    end while
    if m.global.appBearerToken = invalid
        ? "Waiting for app bearer token to be set..."
    end if
    while m.global.appBearerToken = invalid
        sleep(1)
    end while
end sub

sub waitForUserToken()
    if m.global.userToken = invalid
        ? "Waiting for user token to be set..."
    end if
    while m.global.userToken = invalid
        sleep(1)
    end while
end sub

' A short, non-reversible hint for a credential, so the device log can be
' correlated without holding the secret itself.
function redactToken(token) as String
    if token = invalid or token = ""
        return ""
    end if
    if Len(token) <= 8
        mask = ""
        for i = 1 to Len(token)
            mask = mask + "*"
        end for
        return mask
    end if
    return Left(token, 4) + "...(" + Str(Len(token)) + " chars)"
end function

' A URL without its query string. The signed parameters in a playback URL
' are credentials of their own - anyone holding one can play the stream.
function redactUrl(url) as String
    if url = invalid or url = ""
        return ""
    end if
    questionMark = InStr(url, "?")
    if questionMark = 0
        return url
    end if
    return Left(url, questionMark - 1)
end function

' Twitch says how long a token is good for, in the same response that
' validates it, so there is no need to ask it again before every request.
' The expiry is kept as a string: addFields takes the field's type from the
' value, and a number that is not known reads as invalid, which is not the
' same as a number that is known.
'
' The global node has to be given the field before it is written.
' addFields creates a field but does not replace one that is already
' there, and setField replaces one but only warns about one that is not
' there - so the field is added first, and then set.
sub setUserTokenExpiry(value as String)
    if NOT m.global.hasField("userTokenExpiresAt")
        m.global.addFields({ "userTokenExpiresAt": value })
    end if
    m.global.setField("userTokenExpiresAt", value)
end sub

sub setAppTokenExpiry(value as String)
    if NOT m.global.hasField("appTokenExpiresAt")
        m.global.addFields({ "appTokenExpiresAt": value })
    end if
    m.global.setField("appTokenExpiresAt", value)
end sub

' The time now, in seconds since the epoch.
'
' roTimespan is not the clock to reach for: it counts from its Mark point,
' which is the moment it was created, so TotalSeconds() on a fresh one is
' the time since it was made rather than the time of day. roDateTime is
' the one that answers with the wall clock - AsSeconds() is the number of
' seconds since the epoch.
function nowInSeconds() as Integer
    return Int(CreateObject("roDateTime").AsSeconds())
end function

' When a token that lasts expiresIn seconds from now runs out, as a
' number of seconds since the epoch.
'
' StrI is the one to use, not Str: Str turns a number this large into
' scientific notation - 1.797341e+09 - which does not survive a trip
' through the registry as a number.
'
' StrI puts a space in front of a positive number, so it is trimmed off
' before the value is stored anywhere.
function expiryFromNow(expiresIn) as String
    if expiresIn = invalid
        return ""
    end if
    if expiresIn <= 0
        return ""
    end if
    return StrI(nowInSeconds() + Int(expiresIn)).Trim()
end function

' True while the token is known to be good for a while yet. The expiry is
' an absolute time, so a device whose clock is wrong is wrong in both
' places at once and still agrees with itself.
'
' StrToI is used to read the number back rather than Val: Val gives a
' Float, which cannot hold an epoch time exactly - it is out by a second
' or two - while StrToI gives the whole number back.
function tokenIsFresh(expiresAt) as Boolean
    if expiresAt = invalid
        return false
    end if
    if expiresAt = ""
        return false
    end if
    ' A number that came back from the registry can have a space in front
    ' of it, and a number that cannot be read is not an expiry.
    expiry = StrToI(expiresAt.Trim())
    if expiry = 0
        return false
    end if
    return (expiry - nowInSeconds()) > 60
end function

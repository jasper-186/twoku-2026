
function init()
    m.gameNames = CreateObject("roAssociativeArray")
    m.loginNames = CreateObject("roAssociativeArray")
    m.top.functionName = "onSearchTextChange"
end function

function onSearchTextChange()

    m.top.searchResults = getStreamSearchResults()

end function

function getLoginFromId(user_ids_url)
    url = createUrl()
    url.SetUrl(user_ids_url.EncodeUri())
    response_string = url.GetToString()
    search = ParseJson(response_string)
    if search.data <> invalid
        for each user in search.data
            m.loginNames[user.id] = user.login
        end for
    end if
end function

function getGameNameFromId(game_ids_url)
    url = createUrl()
    url.SetUrl(game_ids_url.EncodeUri())
    response_string = url.GetToString()
    search = ParseJson(response_string)
    if search.data <> invalid
        for each game in search.data
            m.gameNames[game.id] = game.name
        end for
    end if
end function

function getStreamSearchResults(depth = 1) as Object
    search_results_url = "https://api.twitch.tv/helix/streams?first=21"

    if m.top.gameRequested <> ""
        search_results_url = search_results_url + "&game_id=" + m.top.gameRequested
    end if
    refreshToken()
    url = createUrl()
    
    if m.top.pagination <> ""
        search_results_url = search_results_url + m.top.pagination
    end if

    encoded_uri=search_results_url.EncodeUri()
    url.SetUrl(encoded_uri)

    response_string = url.GetToString()
    search = ParseJson(response_string)

    if search.status <> invalid and search.status = 401
        ? "401 - GetStreams"
        ? "401 - Response: " + response_string
        refreshToken(true)
        if depth < 3
            return getStreamSearchResults(depth + 1)
        else
            ? "Failed to refresh token after 3 attempts"
            return []
        end if
    end if

    game_ids_url = "https://api.twitch.tv/helix/games?id="
    user_ids_url = "https://api.twitch.tv/helix/users?id="
    first = true
    result = []
    if search <> invalid and search.data <> invalid
        for each stream in search.data
            item = {}
            item.id = stream.user_id
            item.display_name = stream.user_name
            item.game_id = stream.game_id
            if first = false
                game_ids_url += "&id=" + stream.game_id
                user_ids_url += "&id=" + stream.user_id
            else
                game_ids_url += stream.game_id
                user_ids_url += stream.user_id
            end if
            item.title = stream.title
            item.viewers = stream.viewer_count
            item.thumbnail = Left(stream.thumbnail_url, Len(stream.thumbnail_url) - 20) + "320x180.jpg"
            result.push(item)
            first = false
        end for
        getGameNameFromId(game_ids_url)
        getLoginFromId(user_ids_url)
        for each stream in result
            ' A stream can have no category, and the games lookup is a
            ' batch - so the name is missing for a stream that was not in
            ' it. An invalid value here ends up in a node field, which is
            ' a runtime error, so it is normalized the way GetUser does it.
            stream.game = m.gameNames[stream.game_id]
            if stream.game = invalid
                stream.game = ""
            end if
            '? "login > "; m.loginNames[stream.id]
            stream.name = m.loginNames[stream.id]
            if stream.name = invalid
                stream.name = ""
            end if
        end for
    end if

    if search.pagination.cursor <> invalid
        m.top.pagination = "&after=" + search.pagination.cursor
    end if

    return result
end function
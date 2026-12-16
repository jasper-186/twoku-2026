sub init()
    m.avatar = m.top.findNode("avatar")
    m.username = m.top.findNode("username")
    m.description = m.top.findNode("description")
    m.liveDuration = m.top.findNode("liveDuration")

    m.streamItem = m.top.findNode("streamItem")
    m.pastBroadcastsList = m.top.findNode("pastBroadcastsList")

    'm.liveButton = m.top.findNode("liveButton")
    'm.liveLine = m.top.findNode("liveLine")

    'm.videoButton = m.top.findNode("videoButton")
    'm.videoLine = m.top.findNode("videoLine")

    m.followers = m.top.findNode("followers")

    m.liveStreamLabel = m.top.findNode("liveStreamLabel")
    m.recentVideosLabel = m.top.findNode("recentVideosLabel")
    m.streamError = m.top.findNode("streamError")

    m.getUserChannel = createObject("roSGNode", "GetUserChannel")
    m.getUserChannel.observeField("searchResults", "onGetUserInfo")

    m.getVideos = createObject("roSGNode", "GetVideos")
    m.getVideos.observeField("searchResults", "onGetVideos")

    m.getLiveStream = createObject("roSGNode", "GetLiveStream")
    m.getLiveStream.observeField("streamUrl", "onGetVideoUrl")
    m.getLiveStream.observeField("errorMessage", "onLiveStreamError")

    m.getPreviousLiveStreamVideo = createObject("roSGNode", "GetPreviousLiveStreamVideo")
    m.getPreviousLiveStreamVideo.observeField("streamUrl", "onGetVideoUrl")
    m.getPreviousLiveStreamVideo.observeField("errorMessage", "onVideoError")

    m.streamItem.observeField("itemSelected", "onVideoItemSelect")
    m.pastBroadcastsList.observeField("itemSelected", "onVideoItemSelect")

    m.currentlySelectedTab = true

    m.top.observeField("streamerSelectedName", "onSelectedStreamerChange")

    m.top.observeField("visible", "onGetFocus")

    deviceInfo = CreateObject("roDeviceInfo")
    uiResolutionWidth = deviceInfo.GetUIResolution().width

    if uiResolutionWidth = 1920
        m.top.findNode("profileImageMask").maskSize = [75, 75]
    end if

    m.streamItem.setFocus(true)
    m.top.streamItemFocused = true
end sub

sub onGetFocus()
    if m.top.visible
        if m.top.streamItemFocused
            m.streamItem.setFocus(true)
            ' m.top.streamItemFocused = false
        else
            m.pastBroadcastsList.setFocus(true)
            m.top.streamItemFocused = false
        end if
    end if
end sub

sub onGetVideoUrl()
    ' A failed lookup leaves the URL empty. Passing that on would start the
    ' player on an empty URL, and the user would see a black screen with
    ' no explanation rather than a message saying what went wrong.
    '
    ' This handler serves both the live stream and the past broadcasts, so
    ' the URL that is checked is the one that belongs to the list that has
    ' the focus.
    if m.pastBroadcastsList.hasFocus()
        if m.getPreviousLiveStreamVideo.streamUrl = invalid or m.getPreviousLiveStreamVideo.streamUrl = ""
            return
        end if
        m.top.thumbnailInfo = m.getPreviousLiveStreamVideo.thumbnailInfo
        m.top.videoUrl = m.getPreviousLiveStreamVideo.streamUrl
        ? "ChannelPage > thumbnailInfo > "; m.getPreviousLiveStreamVideo.thumbnailInfo
    else if m.streamItem.hasFocus()
        if m.getLiveStream.streamUrl = invalid or m.getLiveStream.streamUrl = ""
            return
        end if
        m.top.streamUrl = m.getLiveStream.streamUrl
    end if
    ' The stream is playing, so the message from a failed attempt is stale.
    m.streamError.visible = false
end sub

' The stream could not be started - the channel is offline, the broadcast
' is gone, or the backend could not be reached. Say so on the page rather
' than leaving a black screen behind.
'
' The two tasks are watched separately, so a message from one of them is
' never shown for a failure of the other.
sub onLiveStreamError()
    setStreamError(m.getLiveStream.errorMessage)
end sub

sub onVideoError()
    setStreamError(m.getPreviousLiveStreamVideo.errorMessage)
end sub

sub setStreamError(message)
    ? "ChannelPage > stream error > " message
    if message = "" or message = invalid
        m.streamError.visible = false
    else
        m.streamError.text = message
        m.streamError.visible = true
    end if
end sub

sub onVideoItemSelect()
    ' A new selection clears the message from the last one.
    m.streamError.visible = false
    if m.pastBroadcastsList.hasFocus()
        ? "ChannelPage >> video select "
        m.top.videoTitle = m.pastBroadcastsList.content.getChild(m.pastBroadcastsList.rowItemSelected[0]).getChild(m.pastBroadcastsList.rowItemSelected[1]).Title
        m.getPreviousLiveStreamVideo.videoId = m.pastBroadcastsList.content.getChild(m.pastBroadcastsList.rowItemSelected[0]).getChild(m.pastBroadcastsList.rowItemSelected[1]).Rating
        m.getPreviousLiveStreamVideo.control = "RUN"
    else if m.streamItem.hasFocus()
        ? "ChannelPage >> stream select"
        streamItem=m.streamItem.content.getChild(m.streamItem.rowItemSelected[0]).getChild(m.streamItem.rowItemSelected[1])
        
        m.top.videoTitle = streamItem.ShortDescriptionLine2
        m.getLiveStream.streamerRequested = streamItem.ShortDescriptionLine1
        ' Need to get user ID for stream item select, since we need it for the chat websocket connection
        m.getLiveStream.streamerUserId = 0
        m.getLiveStream.control = "RUN"
    end if
end sub

sub onGetVideos()
    newList = false
    if m.pastBroadcastsList.content <> invalid
        content = m.pastBroadcastsList.content
        row = content.getChild(0)
    else
        content = createObject("roSGNode", "ContentNode")
        row = createObject("RoSGNode", "ContentNode")
        newList = true
    end if

    for each video in m.getVideos.searchResults
        rowItem = createObject("RoSGNode", "ContentNode")
        rowItem.Title = video.title
        rowItem.Description = video.display_name
        rowItem.Categories = video.duration
        rowItem.ReleaseDate = video.published_at
        rowItem.Rating = video.id
        '? "thumbnail: "; video.thumbnail_url
        if video.thumbnail_url <> ""
            rowItem.HDPosterUrl = video.thumbnail_url
        else
            rowItem.HDPosterUrl = "https://vod-secure.twitch.tv/_404/404_processing_320x180.png"
        end if
        rowItem.ShortDescriptionLine1 = m.top.streamerSelectedName
        rowItem.ShortDescriptionLine2 = video.viewer_count
        row.appendChild(rowItem)
    end for

    if newList
        content.appendChild(row)
    end if

    m.pastBroadcastsList.content = content
end sub

sub getMoreVideos()
    m.getVideos.userId = m.getUserChannel.searchResults.id
    m.getVideos.control = "RUN"
end sub

sub getVideos()
    m.getVideos.userId = m.getUserChannel.searchResults.id
    m.getVideos.pagination = ""
    m.getVideos.control = "RUN"
end sub

sub onGetUserInfo()
    m.username.text = m.getUserChannel.searchResults.display_name
    m.avatar.uri = m.getUserChannel.searchResults.profile_image_url
    tempDescription = createObject("roSGNode", "SimpleLabel")
    if m.getUserChannel.searchResults.description <> ""
        m.description.text = chr(34) + m.getUserChannel.searchResults.description + chr(34)
        tempDescription.text = chr(34) + m.getUserChannel.searchResults.description + chr(34)
    else
        m.description.text = ""
        tempDescription.text = ""
    end if
    if tempDescription.localBoundingRect().width <= 600
        m.description.translation = [1200 - tempDescription.localBoundingRect().width, 45]
    else
        m.description.translation = [600, 45]
    end if
    if m.getUserChannel.searchResults.is_live
        m.liveDuration.text = "Streaming for " + m.getUserChannel.searchResults.live_duration
        m.top.streamDurationSeconds = m.getUserChannel.streamDurationSeconds
    else
        m.liveDuration.text = ""
    end if
    if m.getUserChannel.searchResults.is_live
        m.streamItem.content.getChild(0).getChild(0).HDPosterUrl = m.getUserChannel.searchResults.thumbnail_url
    else
        m.streamItem.content.getChild(0).getChild(0).HDPosterUrl = m.getUserChannel.searchResults.offline_image_url
    end if
    m.streamItem.content.getChild(0).getChild(0).Description = m.getUserChannel.searchResults.display_name
    m.streamItem.content.getChild(0).getChild(0).ShortDescriptionLine2 = m.getUserChannel.searchResults.title
    m.streamItem.content.getChild(0).getChild(0).Categories = m.getUserChannel.searchResults.game
    m.streamItem.content.getChild(0).getChild(0).Title = m.getUserChannel.searchResults.viewer_count
    m.followers.text = m.getUserChannel.searchResults.followers
    getVideos()
end sub

sub onSelectedStreamerChange()
    content = createObject("roSGNode", "ContentNode")
    row = createObject("RoSGNode", "ContentNode")
    rowItem = createObject("RoSGNode", "ContentNode")
    'rowItem.Title = stream.title
    'rowItem.Description = stream.display_name
    'rowItem.Categories = stream.game
    if m.top.streamerSelectedThumbnail <> ""
        rowItem.HDPosterUrl = m.top.streamerSelectedThumbnail
    end if
    rowItem.ShortDescriptionLine1 = m.top.streamerSelectedName
    'rowItem.ShortDescriptionLine2 = numberToText(stream.viewers)
    row.appendChild(rowItem)
    content.appendChild(row)

    m.streamItem.content = content

    m.streamItem.setFocus(true)
    m.top.streamItemFocused = true

    m.pastBroadcastsList.content = invalid

    m.getUserChannel.loginRequested = m.top.streamerSelectedName
    m.getUserChannel.control = "RUN"
end sub

sub onKeyEvent(key, press) as Boolean
    handled = false

    if press
        if key = "up" and m.pastBroadcastsList.hasFocus()
            m.currentlySelectedTab = true

            'm.liveButton.color = "0xA970FFFF"
            'm.liveLine.visible = true

            'm.videoButton.color = "0xEFEFF1FF"
            'm.videoLine.visible = false

            'm.pastBroadcastsList.visible = false
            'm.streamItem.visible = true
            m.streamItem.setFocus(true)
            m.top.streamItemFocused = true
            m.liveStreamLabel.color = "0xA172F7FF"
            m.recentVideosLabel.color = "0xB9B9B9FF"
            handled = true
        else if key = "down" and m.streamItem.hasFocus()
            m.pastBroadcastsList.setFocus(true)
            m.top.streamItemFocused = false
            m.liveStreamLabel.color = "0xB9B9B9FF"
            m.recentVideosLabel.color = "0xA172F7FF"
            handled = true
        else if key = "right" and m.pastBroadcastsList.hasFocus()
            getMoreVideos()
            handled = true
        else if key = "back"
            ? "ChannelPage back"
            'm.pastBroadcastsList.visible = false
            m.top.streamItemFocused = false
            m.pastBroadcastsList.content = invalid
            'm.streamItem.visible = true

            'm.liveButton.color = "0xA970FFFF"
            'm.liveLine.visible = true

            'm.videoButton.color = "0xEFEFF1FF"
            'm.videoLine.visible = false
            'm.top.visible = false
        end if
    end if

    return handled
end sub

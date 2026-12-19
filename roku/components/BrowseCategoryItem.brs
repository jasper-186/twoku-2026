sub init()
    m.itemThumbnail = m.top.findNode("itemThumbnail")
    m.itemTitle = m.top.findNode("itemTitle")
    'm.itemViewers = m.top.findNode("itemViewers")
end sub

sub showContent()
    itemContent = m.top.itemContent
    if itemContent = invalid
        return
    end if
    ' A category has no box art unless Twitch happens to have one, so the
    ' poster is often missing. Assigning an invalid value to a node's
    ' field is a runtime error, so it is checked first - the same way
    ' ChannelStreamItem does it.
    if itemContent.HDPosterUrl = invalid or itemContent.HDPosterUrl = ""
        ' There is no placeholder image in the package - clear the poster
        ' rather than point it at a file that is not there.
        m.itemThumbnail.uri = ""
    else
        m.itemThumbnail.uri = itemContent.HDPosterUrl
    end if
    if itemContent.Title = invalid
        m.itemTitle.text = ""
    else
        m.itemTitle.text = itemContent.Title
    end if
    'm.itemViewers.text = itemContent.Description
end sub

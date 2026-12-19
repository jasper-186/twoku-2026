sub init()
    m.itemThumbnail = m.top.findNode("itemThumbnail")
    m.itemTitle = m.top.findNode("itemTitle")
    m.itemStreamer = m.top.findNode("itemStreamer")
    m.itemCategory = m.top.findNode("itemCategory")
    m.itemViewers = m.top.findNode("itemViewers")
    m.viewsRect = m.top.findNode("viewsRect")

    m.top.observeField("itemHasFocus", "onItemHasFocus")
end sub

sub onItemHasFocus()
    if m.top.itemHasFocus
        m.itemTitle.repeatCount = -1
    else
        m.itemTitle.repeatCount = 0
    end if
end sub

sub showContent()
    itemContent = m.top.itemContent
    if itemContent = invalid
        return
    end if
    ' A browse item can be missing a poster or a category: a clip whose
    ' media has been taken down has no thumbnail, and a stream can have no
    ' category at all. Assigning an invalid value to a node's field is a
    ' runtime error, so the fields are checked first - the same way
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
    if itemContent.Description = invalid
        m.itemStreamer.text = ""
    else
        m.itemStreamer.text = itemContent.Description
    end if
    if itemContent.Categories = invalid
        m.itemCategory.text = ""
    else
        m.itemCategory.text = itemContent.Categories
    end if
    if itemContent.ShortDescriptionLine2 = invalid
        m.itemViewers.text = ""
    else
        m.itemViewers.text = itemContent.ShortDescriptionLine2
    end if
    m.viewsRect.width = m.itemViewers.localBoundingRect().width + 16
    m.viewsRect.height = m.itemViewers.localBoundingRect().height
end sub

set mediaProbe to "(()=>{const a=[...document.querySelectorAll('video,audio')].filter(x=>!x.ended&&x.readyState>0&&(x.currentTime>0||!x.paused));if(!a.length)return 'none';const m=a.find(x=>!x.paused)||a[0],s=a.some(x=>!x.paused)?'playing':'paused',md=navigator.mediaSession&&navigator.mediaSession.metadata,t=(md&&md.title)||document.title||'Media',h=(location.href+' '+t).toLowerCase(),audio=m.tagName==='AUDIO',d=Number.isFinite(m.duration)?m.duration:0,k=/(podcast|episode|audiobook|spoken word)/.test(h)||(audio&&d>=1200)?'podcast':/(music\\.youtube|open\\.spotify|music\\.apple)/.test(h)||audio?'song':'video';let i='';try{i=(document.querySelector('link[rel*=\"icon\" i]')||{}).href||new URL('/favicon.ico',location.href).href}catch(_){}return [s,k,t.replace(/[\\t\\r\\n]+/g,' '),i].join('\\t')})()"
set fieldSeparator to ASCII character 9
set sessions to {}

on cleanField(valueToClean)
    set cleaned to valueToClean as text
    set AppleScript's text item delimiters to {tab, return, linefeed}
    set pieces to text items of cleaned
    set AppleScript's text item delimiters to " "
    set cleaned to pieces as text
    set AppleScript's text item delimiters to ""
    return cleaned
end cleanField

try
    with timeout of 0.5 seconds
    if application "Spotify" is running then
        tell application "Spotify"
            set playerState to player state as text
            if playerState is not "stopped" then
                set mediaTitle to my cleanField(name of current track)
                set mediaKind to "song"
                try
                    set trackDuration to duration of current track
                    set trackArtist to artist of current track
                    if trackDuration is greater than or equal to 1200000 or trackArtist is "" then set mediaKind to "podcast"
                end try
                set end of sessions to "spotify" & my fieldSeparator & "0" & my fieldSeparator & "0" & my fieldSeparator & playerState & my fieldSeparator & mediaKind & my fieldSeparator & mediaTitle
            end if
        end tell
    end if
    end timeout
end try

try
    with timeout of 0.5 seconds
    if application "Music" is running then
        tell application "Music"
            set playerState to player state as text
            if playerState is not "stopped" then
                set mediaTitle to my cleanField(name of current track)
                set mediaKind to "song"
                try
                    set trackKind to media kind of current track as text
                    set trackDuration to duration of current track
                    if trackKind contains "podcast" or trackDuration is greater than or equal to 1200 then set mediaKind to "podcast"
                end try
                set end of sessions to "music" & my fieldSeparator & "0" & my fieldSeparator & "0" & my fieldSeparator & playerState & my fieldSeparator & mediaKind & my fieldSeparator & mediaTitle
            end if
        end tell
    end if
    end timeout
end try

try
    with timeout of 0.5 seconds
    if application "QuickTime Player" is running then
        tell application "QuickTime Player"
            if (count documents) > 0 then
                if playing of document 1 then
                    set playerState to "playing"
                else
                    set playerState to "paused"
                end if
                set mediaTitle to my cleanField(name of document 1)
                set end of sessions to "quicktime" & my fieldSeparator & "0" & my fieldSeparator & "0" & my fieldSeparator & playerState & my fieldSeparator & "video" & my fieldSeparator & mediaTitle
            end if
        end tell
    end if
    end timeout
end try

try
    with timeout of 0.5 seconds
    if application "VLC" is running then
        tell application "VLC"
            set mediaTitle to name of current item
            if mediaTitle is not "" then
                if playing then
                    set playerState to "playing"
                else
                    set playerState to "paused"
                end if
                set mediaTitle to my cleanField(mediaTitle)
                set end of sessions to "vlc" & my fieldSeparator & "0" & my fieldSeparator & "0" & my fieldSeparator & playerState & my fieldSeparator & "video" & my fieldSeparator & mediaTitle
            end if
        end tell
    end if
    end timeout
end try

try
    with timeout of 2 seconds
    if application "Google Chrome" is running then
        tell application "Google Chrome"
            repeat with windowIndex from 1 to count windows
                repeat with tabIndex from 1 to count tabs of window windowIndex
                    try
                        set probeResult to execute tab tabIndex of window windowIndex javascript mediaProbe
                        if probeResult is not "none" then
                            set AppleScript's text item delimiters to fieldSeparator
                            set probeFields to text items of probeResult
                            set AppleScript's text item delimiters to ""
                            if (count probeFields) is greater than or equal to 3 then
                                set windowIdentifier to id of window windowIndex as text
                                set tabIdentifier to id of tab tabIndex of window windowIndex as text
                                set faviconSource to ""
                                if (count probeFields) is greater than or equal to 4 then set faviconSource to my cleanField(item 4 of probeFields)
                                set end of sessions to "chrome" & my fieldSeparator & windowIdentifier & my fieldSeparator & tabIdentifier & my fieldSeparator & item 1 of probeFields & my fieldSeparator & item 2 of probeFields & my fieldSeparator & my cleanField(item 3 of probeFields) & my fieldSeparator & faviconSource
                            end if
                        end if
                    end try
                end repeat
            end repeat
        end tell
    end if
    end timeout
end try

try
    with timeout of 2 seconds
    if application "Brave Browser" is running then
        tell application "Brave Browser"
            repeat with windowIndex from 1 to count windows
                repeat with tabIndex from 1 to count tabs of window windowIndex
                    try
                        set probeResult to execute tab tabIndex of window windowIndex javascript mediaProbe
                        if probeResult is not "none" then
                            set AppleScript's text item delimiters to fieldSeparator
                            set probeFields to text items of probeResult
                            set AppleScript's text item delimiters to ""
                            if (count probeFields) is greater than or equal to 3 then
                                set windowIdentifier to id of window windowIndex as text
                                set tabIdentifier to id of tab tabIndex of window windowIndex as text
                                set faviconSource to ""
                                if (count probeFields) is greater than or equal to 4 then set faviconSource to my cleanField(item 4 of probeFields)
                                set end of sessions to "brave" & my fieldSeparator & windowIdentifier & my fieldSeparator & tabIdentifier & my fieldSeparator & item 1 of probeFields & my fieldSeparator & item 2 of probeFields & my fieldSeparator & my cleanField(item 3 of probeFields) & my fieldSeparator & faviconSource
                            end if
                        end if
                    end try
                end repeat
            end repeat
        end tell
    end if
    end timeout
end try

try
    with timeout of 2 seconds
    if application "Arc" is running then
        tell application "Arc"
            repeat with windowIndex from 1 to count windows
                repeat with tabIndex from 1 to count tabs of window windowIndex
                    try
                        set probeResult to execute tab tabIndex of window windowIndex javascript mediaProbe
                        if probeResult is not "none" then
                            set AppleScript's text item delimiters to fieldSeparator
                            set probeFields to text items of probeResult
                            set AppleScript's text item delimiters to ""
                            if (count probeFields) is greater than or equal to 3 then
                                set windowIdentifier to id of window windowIndex as text
                                set tabIdentifier to id of tab tabIndex of window windowIndex as text
                                set faviconSource to ""
                                if (count probeFields) is greater than or equal to 4 then set faviconSource to my cleanField(item 4 of probeFields)
                                set end of sessions to "arc" & my fieldSeparator & windowIdentifier & my fieldSeparator & tabIdentifier & my fieldSeparator & item 1 of probeFields & my fieldSeparator & item 2 of probeFields & my fieldSeparator & my cleanField(item 3 of probeFields) & my fieldSeparator & faviconSource
                            end if
                        end if
                    end try
                end repeat
            end repeat
        end tell
    end if
    end timeout
end try

try
    with timeout of 2 seconds
    if application "Safari" is running then
        tell application "Safari"
            repeat with windowIndex from 1 to count windows
                repeat with tabIndex from 1 to count tabs of window windowIndex
                    try
                        set probeResult to do JavaScript mediaProbe in tab tabIndex of window windowIndex
                        if probeResult is not "none" then
                            set AppleScript's text item delimiters to fieldSeparator
                            set probeFields to text items of probeResult
                            set AppleScript's text item delimiters to ""
                            if (count probeFields) is greater than or equal to 3 then
                                set tabIdentifier to pid of tab tabIndex of window windowIndex as text
                                if tabIdentifier is not "0" then
                                    set faviconSource to ""
                                    if (count probeFields) is greater than or equal to 4 then set faviconSource to my cleanField(item 4 of probeFields)
                                    set end of sessions to "safari" & my fieldSeparator & tabIdentifier & my fieldSeparator & "0" & my fieldSeparator & item 1 of probeFields & my fieldSeparator & item 2 of probeFields & my fieldSeparator & my cleanField(item 3 of probeFields) & my fieldSeparator & faviconSource
                                end if
                            end if
                        end if
                    end try
                end repeat
            end repeat
        end tell
    end if
    end timeout
end try

set AppleScript's text item delimiters to linefeed
set resultText to sessions as text
set AppleScript's text item delimiters to ""
return resultText

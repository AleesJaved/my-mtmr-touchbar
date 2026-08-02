#!/bin/bash
set -u

player="${1:-}"
action="${2:-}"
[[ "$action" =~ ^(toggle|back|forward|seek-back|seek-forward)$ ]] || exit 2

/usr/bin/osascript - "$player" "$action" <<'APPLESCRIPT'
on clamped(valueToClamp)
    if valueToClamp < 0 then return 0
    return valueToClamp
end clamped

on run argv
    set playerKey to item 1 of argv
    set requestedAction to item 2 of argv
    if playerKey is "spotify" then
        tell application "Spotify"
            if requestedAction is "toggle" then
                if player state is playing then
                    pause
                else
                    play
                end if
            else if requestedAction is "back" then
                previous track
            else if requestedAction is "forward" then
                next track
            else if requestedAction is "seek-back" then
                set player position to my clamped((player position) - 10)
            else if requestedAction is "seek-forward" then
                set player position to (player position) + 10
            end if
        end tell
    else if playerKey is "music" then
        tell application "Music"
            if requestedAction is "toggle" then
                if player state is playing then
                    pause
                else
                    play
                end if
            else if requestedAction is "back" then
                previous track
            else if requestedAction is "forward" then
                next track
            else if requestedAction is "seek-back" then
                set player position to my clamped((player position) - 10)
            else if requestedAction is "seek-forward" then
                set player position to (player position) + 10
            end if
        end tell
    else if playerKey is "quicktime" then
        tell application "QuickTime Player"
            if (count documents) is 0 then return
            if requestedAction is "toggle" then
                if playing of document 1 then
                    pause document 1
                else
                    play document 1
                end if
            else if requestedAction is "seek-back" or requestedAction is "back" then
                set current time of document 1 to my clamped((current time of document 1) - 10)
            else if requestedAction is "seek-forward" or requestedAction is "forward" then
                set current time of document 1 to (current time of document 1) + 10
            end if
        end tell
    else if playerKey is "vlc" then
        tell application "VLC"
            if requestedAction is "toggle" then
                if playing then
                    pause
                else
                    play
                end if
            else if requestedAction is "seek-back" or requestedAction is "back" then
                set current time to my clamped((current time) - 10)
            else if requestedAction is "seek-forward" or requestedAction is "forward" then
                set current time to (current time) + 10
            end if
        end tell
    end if
end run
APPLESCRIPT

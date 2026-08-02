on run argv
    if (count argv) is not 4 then return
    set browserKey to item 1 of argv
    set windowIndex to item 2 of argv
    set tabIndex to item 3 of argv
    set requestedAction to item 4 of argv
    if requestedAction is not in {"toggle", "back", "forward", "seek-back", "seek-forward"} then return

    set controlScript to "(()=>{const a='" & requestedAction & "',m=[...document.querySelectorAll('video,audio')].filter(x=>x.readyState>0&&(x.currentTime>0||!x.paused||x.currentSrc)),t=m.find(x=>!x.ended&&(x.currentTime>0||!x.paused))||m[0];if(!t)return false;if(a==='back'){const b=document.querySelector('[data-testid=control-button-skip-back],.ytp-prev-button');if(b)b.click();else t.currentTime=Math.max(0,t.currentTime-10);return true}if(a==='forward'){const b=document.querySelector('[data-testid=control-button-skip-forward],.ytp-next-button');if(b)b.click();else t.currentTime=Math.min(t.duration||Infinity,t.currentTime+10);return true}if(a==='seek-back'){t.currentTime=Math.max(0,t.currentTime-10);return true}if(a==='seek-forward'){t.currentTime=Math.min(t.duration||Infinity,t.currentTime+10);return true}if(/(^|\\.)youtube\\.com$/.test(location.hostname)){const b=document.querySelector('.ytp-play-button');if(b){b.click();return true}}if(t.paused||t.ended)t.play().catch(()=>{});else t.pause();return true})()"

    if browserKey is "chrome" then
        if windowIndex is "0" then
            tell application "Google Chrome" to set controlResult to execute active tab of front window javascript controlScript
            if controlResult is false or controlResult is "false" then error "No controllable media element" number 1
        else
            tell application "Google Chrome"
                repeat with browserWindow in windows
                    if (id of browserWindow as text) is windowIndex then
                        repeat with browserTab in tabs of browserWindow
                            if (id of browserTab as text) is tabIndex then
                                set controlResult to execute browserTab javascript controlScript
                                if controlResult is false or controlResult is "false" then error "No controllable media element" number 1
                                return
                            end if
                        end repeat
                    end if
                end repeat
            end tell
            error "Cached Chrome tab is no longer available" number 1
        end if
    else if browserKey is "brave" then
        if windowIndex is "0" then
            tell application "Brave Browser" to set controlResult to execute active tab of front window javascript controlScript
            if controlResult is false or controlResult is "false" then error "No controllable media element" number 1
        else
            tell application "Brave Browser"
                repeat with browserWindow in windows
                    if (id of browserWindow as text) is windowIndex then
                        repeat with browserTab in tabs of browserWindow
                            if (id of browserTab as text) is tabIndex then
                                set controlResult to execute browserTab javascript controlScript
                                if controlResult is false or controlResult is "false" then error "No controllable media element" number 1
                                return
                            end if
                        end repeat
                    end if
                end repeat
            end tell
            error "Cached Brave tab is no longer available" number 1
        end if
    else if browserKey is "arc" then
        if windowIndex is "0" then
            tell application "Arc" to set controlResult to execute active tab of front window javascript controlScript
            if controlResult is false or controlResult is "false" then error "No controllable media element" number 1
        else
            tell application "Arc"
                repeat with browserWindow in windows
                    if (id of browserWindow as text) is windowIndex then
                        repeat with browserTab in tabs of browserWindow
                            if (id of browserTab as text) is tabIndex then
                                set controlResult to execute browserTab javascript controlScript
                                if controlResult is false or controlResult is "false" then error "No controllable media element" number 1
                                return
                            end if
                        end repeat
                    end if
                end repeat
            end tell
            error "Cached Arc tab is no longer available" number 1
        end if
    else if browserKey is "safari" then
        if windowIndex is "0" then
            tell application "Safari" to set controlResult to do JavaScript controlScript in current tab of front window
            if controlResult is false or controlResult is "false" then error "No controllable media element" number 1
        else
            tell application "Safari"
                repeat with browserWindow in windows
                    repeat with browserTab in tabs of browserWindow
                        if (pid of browserTab as text) is windowIndex then
                            set controlResult to do JavaScript controlScript in browserTab
                            if controlResult is false or controlResult is "false" then error "No controllable media element" number 1
                            return
                        end if
                    end repeat
                end repeat
            end tell
            error "Cached Safari tab is no longer available" number 1
        end if
    end if
end run

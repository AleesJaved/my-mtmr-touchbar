"use strict";

const HOST_NAME = "io.local.mtmr_zen_media";
const PROBE_SCRIPT = String.raw`(() => {
  const media = [...document.querySelectorAll("video,audio")].filter(item =>
    !item.ended && item.readyState > 0 && (item.currentTime > 0 || !item.paused)
  );
  if (!media.length) return null;
  const target = media.find(item => !item.paused && !item.ended) || media[0];
  const state = media.some(item => !item.paused && !item.ended) ? "playing" : "paused";
  const metadata = navigator.mediaSession && navigator.mediaSession.metadata;
  const title = (metadata && metadata.title) || document.title || "Media";
  const haystack = (location.href + " " + title).toLowerCase();
  const duration = Number.isFinite(target.duration) ? target.duration : 0;
  const audio = target.tagName === "AUDIO";
  const kind = /(podcast|episode|audiobook|spoken word)/.test(haystack) || (audio && duration >= 1200)
    ? "podcast" : (/(music\.youtube|open\.spotify|music\.apple)/.test(haystack) || audio ? "song" : "video");
  let favicon = "";
  try {
    const icon = document.querySelector('link[rel*="icon" i]');
    favicon = (icon && icon.href) || new URL("/favicon.ico", location.href).href;
  } catch (_) {}
  return {state, kind, title: title.replace(/[\t\r\n]+/g, " ").slice(0, 160), favicon};
})()`;
function actionScript(action) {
  return String.raw`(() => {
  const media = [...document.querySelectorAll("video,audio")].filter(item =>
    item.readyState > 0 && (item.currentTime > 0 || !item.paused || item.currentSrc)
  );
  const target = media.find(item => !item.ended && (item.currentTime > 0 || !item.paused)) || media[0];
  if (!target) return false;
  const action = ${JSON.stringify(action)};
  if (action === "back") {
    const button = document.querySelector('[data-testid="control-button-skip-back"],.ytp-prev-button');
    if (button) button.click(); else target.currentTime = Math.max(0, target.currentTime - 10);
    return true;
  }
  if (action === "forward") {
    const button = document.querySelector('[data-testid="control-button-skip-forward"],.ytp-next-button');
    if (button) button.click(); else target.currentTime = Math.min(target.duration || Infinity, target.currentTime + 10);
    return true;
  }
  if (action === "seek-back") {
    target.currentTime = Math.max(0, target.currentTime - 10);
    return true;
  }
  if (action === "seek-forward") {
    target.currentTime = Math.min(target.duration || Infinity, target.currentTime + 10);
    return true;
  }
  if (location.hostname === "www.youtube.com" || location.hostname === "youtube.com") {
    const button = document.querySelector(".ytp-play-button");
    if (button) {
      button.click();
      return true;
    }
  }
  if (target.paused || target.ended) {
    const result = target.play();
    if (result && result.catch) result.catch(() => {});
  } else {
    target.pause();
  }
  return true;
})()`;
}

let port = null;
let panelActive = false;
let scanRunning = false;
let lastScan = 0;

function connect() {
  if (port) return;
  try {
    port = browser.runtime.connectNative(HOST_NAME);
    port.onMessage.addListener(handleHostMessage);
    port.onDisconnect.addListener(() => {
      port = null;
      panelActive = false;
    });
  } catch (_) {
    port = null;
  }
}

async function controlTab(tabId, action) {
  try {
    await browser.tabs.executeScript(tabId, {code: actionScript(action), allFrames: true});
  } catch (_) {
    // Restricted and closed tabs are deliberately ignored.
  }
}

function handleHostMessage(message) {
  if (!message || message.type !== "status") return;
  panelActive = message.active === true;
  if (Array.isArray(message.commands)) {
    for (const command of message.commands) {
      if (command.active === true) {
        browser.tabs.query({active: true, currentWindow: true}).then(tabs => {
          const tab = tabs[0];
          if (tab && Number.isInteger(tab.id)) {
            controlTab(tab.id, typeof command.action === "string" ? command.action : "toggle");
          }
        }).catch(() => {});
      } else if (Number.isInteger(command.tabId) && command.tabId >= 0) {
        controlTab(command.tabId, typeof command.action === "string" ? command.action : "toggle");
      }
    }
  }
}

async function scanTabs() {
  if (!port || !panelActive || scanRunning) return;
  scanRunning = true;
  try {
    const tabs = await browser.tabs.query({});
    const probes = tabs.map(async tab => {
      if (!Number.isInteger(tab.id) || tab.discarded) return null;
      try {
        const results = await browser.tabs.executeScript(tab.id, {code: PROBE_SCRIPT, allFrames: true});
        const candidates = (Array.isArray(results) ? results : []).filter(result => result && result.state);
        const session = candidates.find(result => result.state === "playing") || candidates[0];
        if (!session) return null;
        // A media element may live inside an embedded frame.  Its favicon is
        // the player provider's icon, not the icon of the browser tab the user
        // touched.  Prefer the browser's stable top-level tab icon.
        let favicon = typeof tab.favIconUrl === "string" ? tab.favIconUrl : "";
        if (!favicon) {
          try {
            const iconResults = await browser.tabs.executeScript(tab.id, {
              code: String.raw`(() => {
                try {
                  const icon = document.querySelector('link[rel*="icon" i]');
                  return (icon && icon.href) || new URL("/favicon.ico", location.href).href;
                } catch (_) { return ""; }
              })()`,
              allFrames: false
            });
            favicon = Array.isArray(iconResults) && typeof iconResults[0] === "string"
              ? iconResults[0] : "";
          } catch (_) {}
        }
        if (!favicon) favicon = session.favicon || "";
        return {
          tabId: tab.id,
          active: tab.active === true,
          state: session.state,
          kind: session.kind,
          title: session.title,
          favicon
        };
      } catch (_) {
        // about: pages and other restricted documents are not media sessions.
        return null;
      }
    });
    const sessions = (await Promise.all(probes)).filter(Boolean);
    if (port) port.postMessage({type: "sessions", sessions});
  } finally {
    scanRunning = false;
    lastScan = Date.now();
  }
}

function tick() {
  connect();
  if (port) {
    try {
      port.postMessage({type: "heartbeat"});
      if (panelActive && Date.now() - lastScan >= 1800) scanTabs();
    } catch (_) {
      port = null;
      panelActive = false;
    }
  }
  setTimeout(tick, 700);
}

tick();

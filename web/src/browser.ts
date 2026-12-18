// Passkeys don't work in every browser. Telegram's Mini App view has no
// passkey store on any phone, and other apps' built-in browsers (Telegram's
// and LinkedIn's own, Discord, Instagram, Facebook, TikTok and similar) may
// lack one too. Here the page notices it's in one and reopens itself, at the
// same address, in the phone's own browser: with Telegram's own "open link"
// call in a Mini App, an intent for Chrome on Android, and Safari's URL scheme
// on iPhone. Some apps block all of these; then the page shows that app's own
// menu steps, with an arrow to the menu, rather than leaving the user stuck.
//
// Imported first by main.ts, so it also restores an address that was passed
// over to Chrome (see below) before the page reads its route.

const ua = navigator.userAgent;
const android = /Android/i.test(ua);
const ios = /iPhone|iPad|iPod/i.test(ua) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const mobile = android || ios;

type Proxy = { postEvent(type: string, data: string): void };
const tgProxy = (window as unknown as { TelegramWebviewProxy?: Proxy }).TelegramWebviewProxy;
/** Telegram's Mini App view: never has passkeys, but can open links in the real browser. */
const inMiniApp = /tgWebApp/.test(location.hash + location.search) || !!tgProxy;

/** Which app's built-in browser this is, by its user agent; '' for none known. */
const APPS: [RegExp, string][] = [
  [/Telegram/i, 'Telegram'],
  [/LinkedInApp/i, 'LinkedIn'],
  [/Instagram/i, 'Instagram'],
  [/FBAN|FBAV|FB_IAB/i, 'Facebook'],
  [/Discord/i, 'Discord'],
  [/musical_ly|BytedanceWebview|TikTok/i, 'TikTok'],
  [/Snapchat/i, 'Snapchat'],
  [/MicroMessenger/i, 'WeChat'],
  [/Line\//i, 'LINE'],
  [/Twitter/i, 'X'],
];
const appName = inMiniApp ? 'Telegram' : (APPS.find(([re]) => re.test(ua))?.[1] ?? '');
const inOtherApp =
  !!appName ||
  /; wv\)/.test(ua) ||
  // On iPhone, an app's built-in WebView says "Mobile/" but not "Safari/".
  (ios && /Mobile\//.test(ua) && !/Safari\//.test(ua));
/** This browser can't do passkeys at all. */
const noPasskeys = !window.PublicKeyCredential;

// ---- Chrome on Android is opened with an intent link, whose own "#…" part
// leaves no room for the page's route (#/connect?r=…). So the route travels
// as ?go=… and is put back here.
const GO = 'go';
{
  const q = new URLSearchParams(location.search);
  const go = q.get(GO);
  if (go !== null) {
    q.delete(GO);
    const rest = q.toString() ? `?${q}` : '';
    history.replaceState(null, '', location.pathname + rest + (/^#\//.test(go) ? go : location.hash));
  }
}

/** This exact page (its query and route), for the phone's own browser. */
function browserUrl() {
  const q = new URLSearchParams(location.search);
  if (location.hash) q.set(GO, location.hash);
  return `${location.origin}${location.pathname}${q.toString() ? `?${q}` : ''}`;
}
const browserName = android ? 'Chrome' : ios ? 'Safari' : 'your browser';

/** Tries to open this page in the phone's own browser. */
function openOutside() {
  const url = browserUrl();
  if (inMiniApp) {
    // Telegram's own call for links: opens them in the system browser.
    const data = JSON.stringify({ url, try_instant_view: false });
    if (tgProxy) tgProxy.postEvent('web_app_open_link', data);
    else window.parent.postMessage(JSON.stringify({ eventType: 'web_app_open_link', eventData: { url, try_instant_view: false } }), '*');
    return;
  }
  if (android) {
    const rest = url.slice(location.origin.length);
    location.href = `intent://${location.host}${rest}#Intent;scheme=https;package=com.android.chrome;S.browser_fallback_url=${encodeURIComponent(url)};end`;
    return;
  }
  if (ios) {
    // Safari's own scheme; apps that allow it hand the link to Safari.
    location.href = `x-safari-${url}`;
    return;
  }
  window.open(url, '_blank', 'noopener');
}

/** The app's own menu steps, for when it blocks opening the browser. */
function steps(): string {
  const dots = android ? '⋮' : '⋯';
  const target = android ? 'Open in Chrome” or “Open in browser' : 'Open in Safari” or “Open in browser';
  const where: Record<string, string> = {
    Telegram: `Tap <b>${dots}</b> at the top right`,
    LinkedIn: `Tap <b>${dots}</b> at the top right`,
    Instagram: `Tap <b>${dots}</b> at the top right`,
    Facebook: `Tap <b>${dots}</b> at the top right`,
    Discord: `Tap <b>${dots}</b> or the share icon at the top`,
    TikTok: `Tap <b>${dots}</b> at the top right`,
    X: `Tap the share icon or <b>${dots}</b>`,
  };
  return `<ol class="ob-steps">
      <li>${where[appName] ?? `Tap the <b>${dots}</b> or share menu, usually at the top right`}.</li>
      <li>Choose “${target}”.</li>
    </ol>`;
}

function show(blocking: boolean, why: string) {
  const box = document.createElement('section');
  box.className = 'card stack open-browser';
  box.setAttribute('role', blocking ? 'alert' : 'status');
  box.innerHTML = `
    <p>${why} Open it in ${browserName} to continue; you'll land on this same page.</p>
    <button class="primary big" id="ob-open" type="button">Open in ${browserName}</button>
    <div id="ob-manual" hidden>
      <p><b>${appName || 'This app'} didn't let us open ${browserName}.</b> Two taps instead:</p>
      ${steps()}
    </div>
    <p class="muted ob-small">Or <button class="linkish" id="ob-copy" type="button">copy the link</button> and paste it into ${browserName}.</p>
    ${blocking ? '' : `<button class="ghost" id="ob-close" type="button">Try here anyway</button>`}`;
  const app = document.getElementById('app');
  app?.parentElement?.insertBefore(box, app);
  if (blocking && app) app.hidden = true;

  const arrow = document.createElement('div');
  arrow.className = 'ob-arrow';
  arrow.setAttribute('aria-hidden', 'true');
  arrow.textContent = '↗';

  const manual = box.querySelector<HTMLElement>('#ob-manual')!;
  const showManual = () => {
    manual.hidden = false;
    if (!arrow.isConnected) document.body.append(arrow);
  };
  box.querySelector<HTMLButtonElement>('#ob-open')!.onclick = () => {
    let left = false;
    const onHide = () => (left = document.visibilityState === 'hidden' || left);
    document.addEventListener('visibilitychange', onHide);
    window.addEventListener('pagehide', onHide);
    openOutside();
    // Still here after a moment: the app blocked it, so show its menu steps.
    setTimeout(() => {
      document.removeEventListener('visibilitychange', onHide);
      if (!left && document.visibilityState === 'visible') showManual();
    }, 1500);
  };
  box.querySelector<HTMLButtonElement>('#ob-copy')!.onclick = (e) => {
    const b = e.currentTarget as HTMLButtonElement;
    navigator.clipboard?.writeText(browserUrl()).then(
      () => (b.textContent = 'link copied'),
      () => (b.textContent = browserUrl()),
    );
  };
  box.querySelector<HTMLButtonElement>('#ob-close')?.addEventListener('click', () => {
    box.remove();
    arrow.remove();
  });
}

if (inMiniApp) show(true, "Passkeys can't be used inside Telegram.");
else if (noPasskeys) show(true, "This browser can't use passkeys.");
else if (inOtherApp) show(false, `Passkeys often don't work in ${appName ? `${appName}'s` : "apps'"} built-in browser.`);
else if (mobile) {
  // A phone browser with no Face ID, fingerprint or screen lock passkey.
  PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable?.()
    .then((ok) => {
      if (!ok) show(false, "This browser can't reach your phone's passkeys (Face ID, fingerprint or screen lock).");
    })
    .catch(() => {});
}

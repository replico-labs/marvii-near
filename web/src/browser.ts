// Passkeys don't work in every browser. Telegram's Mini App view has no
// passkey store on any phone, and other apps' built-in browsers (Discord,
// Instagram, Facebook, TikTok and similar) may lack one too. Here the page
// notices it's in one and offers to reopen itself, at the same address, in
// the phone's own browser.
//
// Imported first by main.ts, so it also restores an address that was passed
// over to Chrome (see below) before the page reads its route.

const ua = navigator.userAgent;
const android = /Android/i.test(ua);
const ios = /iPhone|iPad|iPod/i.test(ua) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const mobile = android || ios;

/** Telegram's Mini App view: never has passkeys. */
const inTelegram = /tgWebApp/.test(location.hash + location.search) || 'TelegramWebviewProxy' in window;
/** Another app's built-in browser, by its user agent. */
const inOtherApp =
  /; wv\)|FBAN|FBAV|Instagram|Line\/|Discord|MicroMessenger|musical_ly|BytedanceWebview|Snapchat|LinkedInApp/i.test(ua) ||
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
function openUrl() {
  const url = browserUrl();
  if (!android) return url;
  const rest = url.slice(location.origin.length);
  return `intent://${location.host}${rest}#Intent;scheme=https;package=com.android.chrome;S.browser_fallback_url=${encodeURIComponent(url)};end`;
}
const browserName = android ? 'Chrome' : ios ? 'Safari' : 'your browser';

function show(blocking: boolean, why: string) {
  const box = document.createElement('section');
  box.className = 'card stack open-browser';
  box.setAttribute('role', blocking ? 'alert' : 'status');
  box.innerHTML = `
    <p>${why} Open this page in ${browserName} to continue. Your link works there too.</p>
    <div class="row">
      <a class="button" id="ob-open" href="" target="_blank" rel="noopener">Open in ${browserName}</a>
      <button class="secondary" id="ob-copy" type="button">Copy link</button>
    </div>
    ${ios ? `<p class="muted">If nothing happens, tap the ⋯ or share menu and choose “Open in Safari”.</p>` : ''}
    ${blocking ? '' : `<button class="ghost" id="ob-close" type="button">Try here anyway</button>`}`;
  const app = document.getElementById('app');
  app?.parentElement?.insertBefore(box, app);
  if (blocking && app) app.hidden = true;

  // The address can change while the page is open (the route is in the hash), so read it on tap.
  const open = box.querySelector<HTMLAnchorElement>('#ob-open')!;
  const refresh = () => (open.href = openUrl());
  refresh();
  window.addEventListener('hashchange', refresh);
  open.addEventListener('click', refresh);
  box.querySelector<HTMLButtonElement>('#ob-copy')!.onclick = (e) => {
    const b = e.currentTarget as HTMLButtonElement;
    navigator.clipboard?.writeText(browserUrl()).then(
      () => (b.textContent = 'Link copied'),
      () => (b.textContent = browserUrl()),
    );
  };
  box.querySelector<HTMLButtonElement>('#ob-close')?.addEventListener('click', () => box.remove());
}

if (inTelegram) show(true, "Passkeys can't be used inside Telegram.");
else if (noPasskeys) show(true, "This browser can't use passkeys.");
else if (inOtherApp) show(false, "Passkeys often don't work in apps' built-in browsers.");
else if (mobile) {
  // A phone browser with no Face ID, fingerprint or screen lock passkey.
  PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable?.()
    .then((ok) => {
      if (!ok) show(false, "This browser can't reach your phone's passkeys (Face ID, fingerprint or screen lock).");
    })
    .catch(() => {});
}

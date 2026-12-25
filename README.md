# HTML Viewer for iOS

A fast viewer, browser and editor for HTML files and whole websites on iPhone and iPad. Written in Swift on top of WebKit, with no third-party dependencies. Requires iOS 16.4 or later.

## Install

1. Get `HTMLViewer.ipa` from the [latest release](../../releases/latest), or open the newest [Build IPA run](../../actions/workflows/build.yml), download **HTMLViewer-ipa** at the bottom, and unzip it.
2. The IPA is **unsigned**. Install it with a tool that signs it with your Apple ID, such as [AltStore](https://altstore.io) or [Sideloadly](https://sideloadly.io). Apps signed with a free Apple ID stop opening after 7 days and need to be refreshed.

To run it from a Mac instead, open `HTMLViewer.xcodeproj` in Xcode 16 or later, choose your team under Signing & Capabilities, and press Run.

### If something goes wrong

- **Open does nothing when picking a website folder:** some sideloading tools sign apps in a way that stops iOS from granting access to folders. Import the folder as a ZIP, or use the Files app to copy it to On My iPhone › HTML Viewer.
- **The app crashes:** open Settings › Crash Reports in the app, tap the newest report to share it, and attach it to an [issue](../../issues). Reports can contain file names, so have a look first.

## Features

**Library**
- Import files, whole website folders and ZIP archives, or download from a web address
- Open files from the Files app and other apps' share sheets
- The library is also visible in the Files app, under On My iPhone
- New, rename, duplicate, move, search, sort, and share folders as ZIP

**Viewing**
- **Top bar mode:** back, forward, address and search, reload, tabs, menu
- **Fullscreen mode:** nothing but the page. Hold the top-right corner (2 seconds, adjustable) for the menu, where you can bring back the bar or quit the file. With VoiceOver, use the two-finger scrub instead
- Each file remembers its mode; long-press a file to pick one when opening
- Tabs with previews, session restore, bookmarks, history, find in page, zoom, desktop sites, PDF, screenshot, print

**DevTools**
- **Console:** logs, errors, filters, and a JavaScript prompt with `await`
- **Elements:** DOM tree, tap to inspect, edit HTML and attributes, matched CSS rules, computed styles
- **Network:** requests with headers, bodies and timing; copy as cURL
- **Storage:** view, add, edit, delete and export localStorage, sessionStorage and cookies; browse and edit IndexedDB
- **Sources** and **Info:** every file a page uses, performance timings, meta tags
- Pages can also be inspected with Safari's Web Inspector on a Mac

**Editor**
- Highlighting for HTML, CSS, JavaScript and JSON, line numbers, find and replace, symbol keys above the keyboard
- Saving reloads the open page. The live HTML of any website can be edited too

**Network access**
- Block the network per tab, or for all files
- Optionally let your files call web APIs that lack CORS headers (off by default)

## Notifications from HTML

The standard API works. Each site has to be allowed once.

```js
if (await Notification.requestPermission() === 'granted') {
  const n = new Notification('Done', { body: 'Your export is ready.' });
  n.onclick = () => showExport();
}
```

iOS pauses pages when the app is in the background, so a `setTimeout` will not fire there. For reminders, use one of two extra options and iOS delivers the notification even if the app is closed:

```js
new Notification('Tea is ready', { delay: 180000 });                    // milliseconds from now
new Notification('Stand-up', { showAt: new Date('2027-01-04T09:00') }); // date or timestamp
```

## How files are served

Library files load from `site://<id>/…` instead of `file://`, so `fetch`, ES modules, absolute paths like `/style.css`, localStorage and IndexedDB work the way they do on a web server. Each top-level folder is its own origin, and sites cannot read each other's data. For a nested site, long-press its folder and choose **Make Site Root**. Loose files in the library's top level can load each other, but not files inside folders.

Known limits:
- Service workers and push from a server do not work for library files; WebKit only allows them on HTTPS
- `document.cookie` works for library files, but those cookies are not sent with requests
- Notification icons, images and action buttons are ignored
- The CORS option covers `fetch()`, not `XMLHttpRequest`
- The Network panel shows only a URL and timing for some cross-origin resources, because the server has to allow more

## Development

| Path | Contents |
| --- | --- |
| `HTMLViewer/Core` | Site ids, file responses, ZIP reader, address parsing, highlighter |
| `HTMLViewer/Browser` | Tabs, web views, fullscreen gesture, page bridge, notifications |
| `HTMLViewer/DevTools`, `Editor`, `Library`, `Settings` | Screens |
| `WebAssets` | `bridge.js` (runs in pages), `devtools.js` (isolated), sample site |

GitHub Actions builds the IPA on every push to `main`. Pushing a tag such as `v1.1.0`, or creating a release with a new tag on the Releases page, also attaches the IPA to that release. The **Tests** workflow runs on pull requests, or by hand from the Actions tab.

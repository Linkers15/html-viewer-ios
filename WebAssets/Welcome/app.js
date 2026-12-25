const $ = id => document.getElementById(id);

// localStorage and cookies
const visits = Number(localStorage.getItem('visits') || 0) + 1;
localStorage.setItem('visits', visits);
document.cookie = `visits=${visits}; max-age=31536000`;
$('visits').textContent = visits;
$('cookie').textContent = document.cookie.match(/visits=(\d+)/)?.[1] ?? 'not available';
console.log('Visit number', visits);

// IndexedDB
const open = indexedDB.open('welcome', 1);
open.onupgradeneeded = () => open.result.createObjectStore('visits', { autoIncrement: true });
open.onsuccess = () => {
  const store = open.result.transaction('visits', 'readwrite').objectStore('visits');
  store.add({ at: new Date().toISOString() });
  store.getAll().onsuccess = event => {
    for (const { at } of event.target.result.slice(-5).reverse()) {
      const item = document.createElement('li');
      item.textContent = new Date(at).toLocaleString();
      $('log').append(item);
    }
  };
};

// Notifications
async function notify(title, options) {
  if ((await Notification.requestPermission()) !== 'granted') {
    $('notify-status').textContent = 'Notifications are turned off for this page.';
    return;
  }
  const notification = new Notification(title, options);
  notification.onshow = () => { $('notify-status').textContent = 'Notification sent.'; };
  notification.onclick = () => { $('notify-status').textContent = 'You tapped the notification.'; };
}
$('now').onclick = () => notify('Hello from HTML', { body: 'Sent with the standard Notification API.' });
// `delay` is an HTML Viewer extension: iOS delivers it even when the app is closed.
$('later').onclick = () => notify('Ten seconds later', { body: 'Scheduled by the page.', delay: 10000 });

// Network
const load = url => async () => {
  $('output').textContent = 'Loading…';
  try {
    const response = await fetch(url);
    $('output').textContent = JSON.stringify(await response.json(), null, 2);
  } catch (error) {
    $('output').textContent = String(error);
  }
};
$('local').onclick = load('data.json');
$('remote').onclick = load('https://api.github.com/rate_limit');
